#!/usr/bin/env bash
# lib.sh — Shared library for all benchmark scripts.
# Sourced by individual tests, run.sh and warmup.sh. Handles curl, timing,
# metrics, and shared configuration discovery.
# Dependencies: bash, curl, gawk, date. No jq required.

set -euo pipefail

# ── Shared configuration discovery (used by run.sh and warmup.sh) ──────────
# Callers invoke resolve_model_target <model> first; it defines PROJECT_DIR
# (plus DIRECT_PORT / CONTAINER_NAME) for the selected model deployment.

# Model selector → deployment directory (relative to the workspace root, the
# parent of this suite). Single point of maintenance: renaming a model
# directory only requires updating this table.
MODEL_QWEN_DIR="vllm-qwen-3.8-27b-nvfp4"
MODEL_MUSE_DIR="vllm-muse-glimmer-30b-nvfp4"
MODEL_SGLANG_DIR="sglang-qwen3.8-27b-nvfp4"
MODEL_NEMOTRON_DIR="vllm-nemotron-3.5-30b-a3b-nvfp4"
MODEL_GEMMA4_DIR="vllm-gemma-4-26b-a4b-nvfp4"
MODEL_STRATA_DIR="strata-qwen4-35b-a3b-nvfp4"
MODEL_BASELT_DIR="basalt-qwen4-35b-a3b-nvfp4"
MODEL_BASELT_MUSE_DIR="basalt-muse-glimmer-1.5-30b-nvfp4"

# Resolve the target model deployment.
#   $1 = model selector (qwen|muse|sglang|nemotron|gemma4|qwen4-strata|qwen4-basalt|muse-basalt), default qwen.
# Exports:
#   PROJECT_DIR    — absolute path to the model deployment directory
#   DIRECT_PORT    — host port published by the model's docker-compose.yml
#   CONTAINER_NAME — container_name from the model's docker-compose.yml
#   MODEL_ENGINE   — inference engine of the deployment (vllm|sglang|strata|basalt)
#   SERVED_MODEL_NAME — name exposed by the deployment via /v1/models. The
#                       default mirrors the entrypoint default; a value
#                       already present in the environment or in the project
#                       .env (parsed later) wins.
resolve_model_target() {
    local selector="${1:-qwen}"
    local model_dir engine served
    case "$selector" in
        qwen)     model_dir="$MODEL_QWEN_DIR";  engine="vllm";   served="vllm/unsloth/qwen3.8-27b-nvfp4" ;;
        muse)     model_dir="$MODEL_MUSE_DIR";  engine="vllm";   served="vllm/redhatai/museglimmer-30b-nvfp4" ;;
        sglang)   model_dir="$MODEL_SGLANG_DIR"; engine="sglang"; served="sglang/gittensor/qwen3.8-27b-nvfp4-rtx5090" ;;
        nemotron) model_dir="$MODEL_NEMOTRON_DIR"; engine="vllm"; served="vllm/nvidia/nemotron3.5-30b-a3b-nvfp4" ;;
        gemma4)   model_dir="$MODEL_GEMMA4_DIR";   engine="vllm"; served="vllm/nvidia/gemma-4-26b-a4b-nvfp4" ;;
        qwen4-strata) model_dir="$MODEL_STRATA_DIR"; engine="strata"; served="qwen4-35b-a3b-ud-q4_k_xl" ;;
        qwen4-basalt) model_dir="$MODEL_BASELT_DIR"; engine="basalt"; served="Qwen4-35B-A3B" ;;
        muse-basalt) model_dir="$MODEL_BASELT_MUSE_DIR"; engine="basalt"; served="Muse-Glimmer-1.5-30B-NVFP4" ;;
        *) echo "ERROR: Unknown model '${selector}'. Valid models: qwen, muse, sglang, nemotron, gemma4, qwen4-strata, qwen4-basalt, muse-basalt." >&2; return 1 ;;
    esac
    local suite_dir
    suite_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
    PROJECT_DIR="$(cd "${suite_dir}/.." && pwd)/${model_dir}"
    [[ -d "$PROJECT_DIR" ]] || { echo "ERROR: Model directory not found: ${PROJECT_DIR}" >&2; return 1; }
    local compose="${PROJECT_DIR}/docker-compose.yml"
    [[ -f "$compose" ]] || { echo "ERROR: Compose file not found: ${compose}" >&2; return 1; }
    # First published port mapping "<host>:<container>" (vLLM listens on 8000,
    # SGLang on 30000, Strata and Basalt on 8080). Each compose file publishes
    # exactly one mapping, in one of two shapes: quoted literals ("1235:8000") or a
    # variable with default ("${PORT_HOST:-1240}:8080"). Extract the host port
    # with sed in three steps: drop a ":-default" suffix, unwrap the ${VAR...}
    # shell, then keep the part before ':'.
    DIRECT_PORT=$(grep -oE '"[$]?[{]?[A-Za-z_0-9${}:-]+:[0-9]+"' "$compose" | head -1 \
        | tr -d '"' \
        | sed -e 's/:-[0-9]*}$//' -e 's/^.*[-]//' -e 's/[:}].*//' || true)
    [[ -n "$DIRECT_PORT" ]] || { echo "ERROR: No published port mapping found in ${compose}" >&2; return 1; }
    CONTAINER_NAME=$(grep -E '^[[:space:]]*container_name:' "$compose" | head -1 \
        | sed 's/.*container_name:[[:space:]]*//' | tr -d '"\r' || true)
    [[ -n "$CONTAINER_NAME" ]] || { echo "ERROR: No container_name found in ${compose}" >&2; return 1; }
    MODEL_ENGINE="$engine"
    # Fresh per-target: a SERVED_MODEL_NAME inherited from a previously
    # resolved target in the same shell must not leak into this one.
    SERVED_MODEL_NAME="$served"
    export PROJECT_DIR DIRECT_PORT CONTAINER_NAME MODEL_ENGINE SERVED_MODEL_NAME
    echo "INFO: Target model '${selector}' → ${PROJECT_DIR} (port ${DIRECT_PORT}, container ${CONTAINER_NAME}, engine ${engine})" >&2
}

# Trim leading/trailing whitespace (pure bash — no xargs, no subshell).
trim() {
    local s="$1"
    s="${s#"${s%%[![:space:]]*}"}"
    s="${s%"${s##*[![:space:]]}"}"
    printf '%s' "$s"
}

# Parse KEY=VALUE pairs from the project's .env and export them.
# Skips comments and empty lines; strips surrounding double quotes from values.
parse_project_env() {
    local env_file="$1" key value
    [[ -f "$env_file" ]] || { echo "ERROR: Project .env not found at ${env_file}" >&2; return 1; }
    while IFS='=' read -r key value; do
        key=$(trim "$key")
        [[ "$key" == \#* ]] && continue
        [[ -z "$key" ]] && continue
        value=$(trim "$value")
        value="${value%$'\r'}"
        value="${value#\"}"
        value="${value%\"}"
        export "$key=$value"
    done < "$env_file"
}

# Resolve BASE_URL: external domain if reachable, otherwise the direct
# HTTP endpoint published by docker-compose.yml (localhost:${DIRECT_PORT}).
resolve_base_url() {
    if [[ -n "${LETSENCRYPT_DOMAIN:-}" ]]; then
        if curl -sS -k --max-time 5 --output /dev/null "https://${LETSENCRYPT_DOMAIN}/health" 2>/dev/null; then
            BASE_URL="https://${LETSENCRYPT_DOMAIN}"
        else
            echo "INFO: ${LETSENCRYPT_DOMAIN} not reachable, falling back to http://localhost:${DIRECT_PORT}"
            BASE_URL="http://localhost:${DIRECT_PORT}"
        fi
    else
        BASE_URL="http://localhost:${DIRECT_PORT}"
    fi
    export BASE_URL
}

# Recover the inference-engine API key (vLLM, SGLang, Strata or Basalt). Resolution order:
#   1. Live from the running container (docker exec → docker compose exec).
#   2. API_KEY / VLLM_API_KEY from the project .env (fixed-key convention;
#      vLLM and SGLang deployments read VLLM_API_KEY, the Strata and Basalt
#      stacks read API_KEY — both deployments use a fixed key from .env).
#   3. No-auth probe: if the server answers /v1/models without credentials,
#      authentication is disabled and an empty key is a valid state.
#   4. Interactive prompt as last resort.
# The key file path and the compose service name are engine-specific:
#   vllm    → /root/.vllm-key/.api_key,   service "vllm"
#   sglang  → /root/.sglang-key/.api_key, service "sglang"
#   strata  → /root/.strata-key/.api_key, service "strata"
#   basalt  → /root/.basalt-key/.api_key, service "basalt"
# (all four follow the same /root/.<engine>-key/.api_key convention; the
# strata stack's entrypoint wrapper mirrors the key to that path, and the
# basalt stack's entrypoint wrapper writes the key file directly)
# NOTE: docker output is captured via a temp file, not command substitution —
# under WSL interop (docker.exe), substitution/pipe capture can come back empty
# while file redirect works reliably.
recover_api_key() {
    # Snapshot the .env-provided keys BEFORE clearing the internal API_KEY:
    # parse_project_env exports the Strata stack's API_KEY variable under the
    # same name, so the fallback must be captured before the reset.
    local env_api_key="${API_KEY:-}"
    API_KEY=""
    local probe_code=""
    local key_file compose_service
    case "${MODEL_ENGINE:-vllm}" in
        sglang) key_file="/root/.sglang-key/.api_key"; compose_service="sglang" ;;
        strata) key_file="/root/.strata-key/.api_key"; compose_service="strata" ;;
        basalt) key_file="/root/.basalt-key/.api_key"; compose_service="basalt" ;;
        *)      key_file="/root/.vllm-key/.api_key";   compose_service="vllm" ;;
    esac
    if command -v docker >/dev/null 2>&1; then
        local keyfile
        keyfile=$(mktemp 2>/dev/null || printf '/tmp/eng_key_%s' "$$")
        docker exec "${CONTAINER_NAME}" cat "$key_file" > "$keyfile" 2>/dev/null \
            && API_KEY=$(<"$keyfile")
        if [[ -z "$API_KEY" ]]; then
            # Fallback: docker compose (engine-specific service name)
            docker compose -f "${PROJECT_DIR}/docker-compose.yml" \
                exec -T "$compose_service" cat "$key_file" > "$keyfile" 2>/dev/null \
                && API_KEY=$(<"$keyfile")
        fi
        rm -f "$keyfile"
    fi
    if [[ -z "$API_KEY" ]] && [[ -n "${VLLM_API_KEY:-}" ]]; then
        API_KEY="$VLLM_API_KEY"
        echo "INFO: Using VLLM_API_KEY from .env (docker recovery unavailable)." >&2
    fi
    if [[ -z "$API_KEY" ]] && [[ -n "$env_api_key" ]]; then
        API_KEY="$env_api_key"
        echo "INFO: Using API_KEY from .env (docker recovery unavailable)." >&2
    fi
    if [[ -z "$API_KEY" ]]; then
        # No-auth probe: a server running with ENABLE_API_KEY=false ignores the
        # Authorization header and answers /v1/models without credentials (200).
        # An authenticated server answers 401. Only treat 200 as "auth off".
        probe_code=$(curl -sS -k --max-time 5 -o /dev/null -w '%{http_code}' \
            "${BASE_URL%/}/v1/models" 2>/dev/null || echo 000)
        if [[ "$probe_code" == "200" ]]; then
            echo "INFO: API key disabled on server (no-auth probe OK) — continuing without a key." >&2
        else
            echo "WARNING: Could not auto-detect API_KEY." >&2
            echo "         Docker may not be running or the container is not available." >&2
            echo "         Set VLLM_API_KEY in the project .env to skip this prompt." >&2
            echo -n "         Enter VLLM_API_KEY: " >&2
            read -r API_KEY || API_KEY=""
        fi
    fi
    if [[ -z "$API_KEY" && "$probe_code" != "200" ]]; then
        echo "ERROR: API_KEY is required." >&2
        return 1
    fi
    export API_KEY
}

# Fetch the inference server's version for report provenance.
# vLLM exposes GET /version (no auth required) on its direct port; the
# reverse-proxy allowlist blocks non-/v1 paths, so probe the direct port
# first and fall back to BASE_URL. Engines without a /version route
# (e.g. SGLang) yield an empty SERVER_VERSION. Never fails the run.
# Exports:
#   SERVER_VERSION — raw version string, or empty when unreportable
#   SERVER_LABEL   — display-ready, e.g. "vllm v0.32.0" or
#                   "sglang (version not reported)"
fetch_server_version() {
    SERVER_VERSION=""
    local url resp
    for url in "http://localhost:${DIRECT_PORT}/version" "${BASE_URL%/}/version"; do
        resp=$(curl -sS -k --max-time 5 "$url" 2>/dev/null || true)
        [[ -n "$resp" ]] || continue
        SERVER_VERSION=$(printf '%s' "$resp" \
            | sed -n 's/.*"version"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' | head -1)
        [[ -n "$SERVER_VERSION" ]] && break
    done
    # Strata and Basalt have no /version route, but their JSON /metrics
    # endpoint reports the engine version as engine.version (requires the
    # API key).
    if [[ -z "$SERVER_VERSION" && ( "$MODEL_ENGINE" == "strata" || "$MODEL_ENGINE" == "basalt" ) ]]; then
        resp=$(curl -sS -k --max-time 5 -H "Authorization: Bearer ${API_KEY}" \
            "http://localhost:${DIRECT_PORT}/metrics" 2>/dev/null || true)
        SERVER_VERSION=$(printf '%s' "$resp" \
            | sed -n 's/.*"version"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' | head -1)
    fi
    if [[ -n "$SERVER_VERSION" ]]; then
        SERVER_LABEL="${MODEL_ENGINE} v${SERVER_VERSION}"
    else
        SERVER_LABEL="${MODEL_ENGINE} (version not reported)"
    fi
    export SERVER_VERSION SERVER_LABEL
    return 0
}

# ── JSON helpers (replaces jq) ──────────────────────────────────────────────

# Escape a string for JSON embedding
json_escape() {
    local s="$1"
    s="${s//\\/\\\\}"
    s="${s//\"/\\\"}"
    s="${s//$'\n'/\\n}"
    s="${s//$'\t'/\\t}"
    printf '%s' "$s"
}

# Extract a simple JSON value by key from a JSON string (flat or 1-level nested)
# Usage: json_get_value "$json" "prompt_tokens"
json_get_value() {
    local json="$1"
    local key="$2"
    echo "$json" | gawk -v key="\"$key\"" '
    {
        # Find "key": value pattern
        n = split($0, parts, key)
        if (n >= 2) {
            rest = parts[2]
            # Skip leading : and whitespace
            gsub(/^[[:space:]]*:[[:space:]]*/, "", rest)
            # Extract value (number or quoted string)
            if (match(rest, /^"[^"]*"/)) {
                val = substr(rest, RSTART+1, RLENGTH-2)
                print val
            } else if (match(rest, /^[0-9.eE+-]+/)) {
                val = substr(rest, RSTART, RLENGTH)
                print val
            }
        }
    }'
}

# Extract delta.content OR delta.reasoning from SSE chunk JSON
# vLLM with reasoning models puts content in "reasoning" field during thinking
json_get_delta_content() {
    local json="$1"
    # Try "content" first, then "reasoning"
    local result
    result=$(echo "$json" | gawk '
    /"content"/ {
        if (match($0, /"content"[[:space:]]*:[[:space:]]*"/)) {
            rest = substr($0, RSTART + RLENGTH)
            content = ""
            i = 1
            while (i <= length(rest)) {
                c = substr(rest, i, 1)
                if (c == "\\") {
                    content = content substr(rest, i, 2)
                    i += 2
                    continue
                }
                if (c == "\"") break
                content = content c
                i++
            }
            if (content != "") {
                gsub(/\\n/, "\n", content)
                gsub(/\\t/, "\t", content)
                print content
                exit
            }
        }
    }
    /"reasoning"/ {
        if (match($0, /"reasoning"[[:space:]]*:[[:space:]]*"/)) {
            rest = substr($0, RSTART + RLENGTH)
            content = ""
            i = 1
            while (i <= length(rest)) {
                c = substr(rest, i, 1)
                if (c == "\\") {
                    content = content substr(rest, i, 2)
                    i += 2
                    continue
                }
                if (c == "\"") break
                content = content c
                i++
            }
            if (content != "") {
                gsub(/\\n/, "\n", content)
                gsub(/\\t/, "\t", content)
                print content
                exit
            }
        }
    }')
    printf '%s' "$result"
}

# ── Helpers ──────────────────────────────────────────────────────────────────

# Nanosecond timestamp
now_ns() {
    date +%s%N
}

# Millisecond timestamp from nanoseconds
ns_to_ms() {
    echo $(( $1 / 1000000 ))
}

# ── Curl wrapper: chat completion (non-streaming for accurate metrics) ──────
# vLLM v0.28.0 no longer sends usage in SSE chunks. Use stream=false for
# authoritative token counts and metrics.time_to_first_token_ms for TTFT.
#
# Returns metrics via global variables:
#   METRIC_TTFT_MS        — Time to first token (from vLLM metrics)
#   METRIC_TOTAL_MS       — Total request duration (wall clock)
#   METRIC_OUTPUT_TOKENS  — Completion tokens (from usage)
#   METRIC_INPUT_TOKENS   — Prompt tokens (from usage)
#   METRIC_PROMPT_TOKENS  — Prompt tokens (from usage)
#   METRIC_GEN_TOKENS     — Completion tokens (from usage)
#   METRIC_TPS            — Tokens per second
#   METRIC_RAW_JSON       — Raw JSON response

declare -g METRIC_TTFT_MS=0
declare -g METRIC_TOTAL_MS=0
declare -g METRIC_OUTPUT_TOKENS=0
declare -g METRIC_INPUT_TOKENS=0
declare -g METRIC_PROMPT_TOKENS=0
declare -g METRIC_GEN_TOKENS=0
declare -g METRIC_TPS="0.0"
declare -g METRIC_RAW_JSON=""

# ── SGLang variant: streaming SSE with include_usage ────────────────────────
# SGLang omits the vLLM `metrics.time_to_first_token_ms` block, so the
# non-streaming TTFT trick used by the vLLM path would degenerate to Total.
# Instead we keep the request streaming and ask for a trailing usage chunk
# (stream_options.include_usage):
#   • TTFT  = first chunk carrying a non-empty content / reasoning_content /
#             reasoning delta (wall clock),
#   • tokens = extracted from the final usage chunk (empty choices, then
#             `data: [DONE]`).
# Sets the same METRIC_* globals as the vLLM path, so tests stay model-agnostic.
run_chat_stream_sglang() {
    local payload="$1"

    # Ensure streaming is on (tests already send "stream":true; flip any
    # "stream":false) and request the trailing usage chunk. The payload is a
    # flat JSON object, so the last `}` is the top-level close: drop it,
    # append the option, close again. Order-independent and payload-safe.
    local sgl_payload
    sgl_payload=$(printf '%s' "$payload" | sed 's/"stream":false/"stream":true/')
    sgl_payload="${sgl_payload%?},"'"stream_options":{"include_usage":true}}'

    local start_ns end_ns first="" usage="" rc=0
    start_ns=$(now_ns)
    local fifo codefile errfile
    fifo=$(mktemp -u)
    codefile=$(mktemp)
    errfile=$(mktemp)
    rm -f "$fifo"
    mkfifo "$fifo" || { echo "ERROR: mkfifo failed for ${fifo}" >&2; return 1; }

    # Stream the SSE body to the FIFO; the reader loop below timestamps the
    # first content-bearing chunk while consuming it. The URL MUST be present:
    # curl with no URL dies before opening the FIFO, and the reader would
    # block forever on the FIFO open (a deadlock, not a curl timeout).
    curl -sS -k --max-time "${CURL_TIMEOUT:-600}" -N \
        -H "Content-Type: application/json" \
        -H "Authorization: Bearer ${API_KEY}" \
        -d "$sgl_payload" \
        -o "$fifo" -w '%{http_code}' > "$codefile" 2> "$errfile" \
        "${BASE_URL}/v1/chat/completions" &
    local curl_pid=$!

    local line d
    while IFS= read -r line; do
        case "$line" in
            "data:"*) d="${line#data:}"; d="${d# }" ;;
            "data"*)  d="${line#data}";  d="${d# }" ;;
            *) continue ;;
        esac
        [[ -z "$d" || "$d" == "[DONE]" ]] && continue
        # The trailing usage chunk is the only one carrying prompt_tokens.
        case "$d" in
            *"prompt_tokens"*) usage="$d" ;;
        esac
        # First non-empty token = TTFT. Thinking models emit reasoning_content
        # before content; plain models emit content. `if` guards keep this
        # safe under `set -e` (a short-circuited `a && b` can trip errexit).
        if [[ -z "$first" ]]; then
            # First generated token = the first chunk carrying a non-empty
            # content field. SGLang thinking models stream reasoning_content
            # before content, so accept either. Patterns are "contains"
            # globs (*...*) — the JSON value follows the key, so an
            # ends-with glob can never match. Negatives exclude the "" and
            # null forms, which carry no token.
            if [[ "$d" == *'"content":"'* ]] \
               && [[ "$d" != *'"content":""'* ]] \
               && [[ "$d" != *'"content":null'* ]]; then
                first=$(now_ns)
            elif [[ "$d" == *'"reasoning_content":"'* ]] \
                 && [[ "$d" != *'"reasoning_content":""'* ]] \
                 && [[ "$d" != *'"reasoning_content":null'* ]]; then
                first=$(now_ns)
            elif [[ "$d" == *'"reasoning":"'* ]] \
                 && [[ "$d" != *'"reasoning":""'* ]] \
                 && [[ "$d" != *'"reasoning":null'* ]]; then
                first=$(now_ns)
            fi
        fi
    done < "$fifo"

    wait "$curl_pid" 2>/dev/null || rc=$?
    rm -f "$fifo"

    end_ns=$(now_ns)
    local status
    status=$(cat "$codefile" 2>/dev/null || echo "")
    rm -f "$codefile"

    if [[ $rc -ne 0 || "${status:-000}" != "200" ]]; then
        local error_msg
        error_msg=$(head -c 300 "$errfile" 2>/dev/null || true)
        echo "ERROR: HTTP ${status:-curl-failed} (rc=$rc): ${error_msg}" >&2
        rm -f "$errfile"
        return 1
    fi
    rm -f "$errfile"

    METRIC_TOTAL_MS=$(( (end_ns - start_ns) / 1000000 ))

    METRIC_TTFT_MS=0
    if [[ -n "$first" ]]; then
        METRIC_TTFT_MS=$(( (first - start_ns) / 1000000 ))
    fi
    # Fallback (matches the vLLM convention): if no content chunk was observed
    # (e.g. an empty generation), report wall-clock total rather than 0.
    if [[ $METRIC_TTFT_MS -eq 0 ]]; then
        METRIC_TTFT_MS=$METRIC_TOTAL_MS
    fi

    if [[ -n "$usage" ]]; then
        local up uc
        up=$(json_get_value "$usage" "prompt_tokens")
        uc=$(json_get_value "$usage" "completion_tokens")
        if [[ -n "$up" ]]; then
            METRIC_PROMPT_TOKENS=$up
            METRIC_INPUT_TOKENS=$up
        fi
        if [[ -n "$uc" ]]; then
            METRIC_GEN_TOKENS=$uc
            METRIC_OUTPUT_TOKENS=$uc
        fi
    fi

    if [[ $METRIC_TOTAL_MS -gt 0 ]]; then
        METRIC_TPS=$(awk "BEGIN { printf \"%.2f\", ${METRIC_OUTPUT_TOKENS} / (${METRIC_TOTAL_MS} / 1000.0) }")
    fi
}

run_chat_stream() {
    local payload="$1"

    METRIC_TTFT_MS=0
    METRIC_TOTAL_MS=0
    METRIC_OUTPUT_TOKENS=0
    METRIC_INPUT_TOKENS=0
    METRIC_PROMPT_TOKENS=0
    METRIC_GEN_TOKENS=0
    METRIC_TPS="0.0"
    METRIC_RAW_JSON=""

    # Engine-aware dispatch: SGLang has no metrics.time_to_first_token_ms, so
    # the vLLM non-streaming trick is not usable there.
    if [[ "${MODEL_ENGINE:-vllm}" == "sglang" ]]; then
        run_chat_stream_sglang "$payload"
        return
    fi

    # Force non-streaming mode for accurate token counts
    # vLLM v0.28.0 does not send usage in SSE chunks
    local nostream_payload
    nostream_payload=$(printf '%s' "$payload" | sed 's/"stream":true/"stream":false/')

    local start_ns
    start_ns=$(now_ns)
    local tmpfile codefile
    tmpfile=$(mktemp)
    codefile=$(mktemp)

    local rc=0
    curl -sS -k --max-time "${CURL_TIMEOUT:-600}" \
        -H "Content-Type: application/json" \
        -H "Authorization: Bearer ${API_KEY}" \
        -d "$nostream_payload" \
        -o "$tmpfile" \
        -w '%{http_code}' > "$codefile" \
        "${BASE_URL}/v1/chat/completions" 2>/dev/null || rc=$?
    local status
    status=$(cat "$codefile" 2>/dev/null || echo "")
    rm -f "$codefile"
    if [[ $rc -ne 0 || "${status:-000}" != "200" ]]; then
        local error_msg
        error_msg=$(head -c 200 "$tmpfile" 2>/dev/null || true)
        rm -f "$tmpfile"
        echo "ERROR: HTTP ${status:-curl-failed} (rc=$rc): ${error_msg}" >&2
        return 1
    fi

    local end_ns
    end_ns=$(now_ns)

    local response
    response=$(cat "$tmpfile")
    rm -f "$tmpfile"

    METRIC_RAW_JSON="$response"

    # Extract token counts from usage
    local usage_prompt usage_completion
    usage_prompt=$(json_get_value "$response" "prompt_tokens")
    usage_completion=$(json_get_value "$response" "completion_tokens")

    if [[ -n "$usage_prompt" ]]; then
        METRIC_PROMPT_TOKENS=$usage_prompt
        METRIC_INPUT_TOKENS=$usage_prompt
    fi
    if [[ -n "$usage_completion" ]]; then
        METRIC_GEN_TOKENS=$usage_completion
        METRIC_OUTPUT_TOKENS=$usage_completion
    fi

    # Extract TTFT from vLLM metrics (more accurate than wall clock)
    local ttft_from_metrics
    ttft_from_metrics=$(json_get_value "$response" "time_to_first_token_ms")
    if [[ -n "$ttft_from_metrics" ]]; then
        # vLLM returns float, truncate to integer
        METRIC_TTFT_MS=$(printf '%.0f' "$ttft_from_metrics" 2>/dev/null || echo "0")
    fi

    # Wall clock total time
    METRIC_TOTAL_MS=$(( (end_ns - start_ns) / 1000000 ))

    # Fallback: if no metrics TTFT, use wall clock
    if [[ $METRIC_TTFT_MS -eq 0 ]]; then
        METRIC_TTFT_MS=$METRIC_TOTAL_MS
    fi

    # TPS calculation
    if [[ $METRIC_TOTAL_MS -gt 0 ]]; then
        METRIC_TPS=$(awk "BEGIN { printf \"%.2f\", ${METRIC_OUTPUT_TOKENS} / (${METRIC_TOTAL_MS} / 1000.0) }")
    fi
}

# ── Report helpers ───────────────────────────────────────────────────────────

# Print a single test result line (TSV format for easy parsing)
print_result_line() {
    local test_name="$1"
    local iteration="$2"
    echo -e "${test_name}\t${iteration}\t${METRIC_INPUT_TOKENS}\t${METRIC_OUTPUT_TOKENS}\t${METRIC_TTFT_MS}\t${METRIC_TOTAL_MS}\t${METRIC_TPS}"
}

# Print a formatted summary table header
print_table_header() {
    printf "%-40s %6s %8s %8s %10s %12s %10s\n" \
        "Test" "Iter" "InTok" "OutTok" "TTFT(ms)" "Total(ms)" "TPS"
    printf "%-40s %6s %8s %8s %10s %12s %10s\n" \
        "----------------------------------------" "------" "--------" "--------" "----------" "------------" "----------"
}

# Print a formatted summary table row
print_table_row() {
    local test_name="$1"
    local iteration="$2"
    printf "%-40s %6s %8s %8s %10s %12s %10s\n" \
        "$test_name" "$iteration" "$METRIC_INPUT_TOKENS" "$METRIC_OUTPUT_TOKENS" \
        "$METRIC_TTFT_MS" "$METRIC_TOTAL_MS" "$METRIC_TPS"
}

# Write a markdown summary to a file
write_markdown_summary() {
    local output_file="$1"
    local model_label="$2"
    local server_label="${3:-server (version not reported)}"
    local timestamp
    timestamp=$(date '+%Y-%m-%d %H:%M:%S %Z')

    cat > "$output_file" <<EOF
# Benchmark Report: ${model_label}

- **Date:** ${timestamp}
- **Target:** ${BASE_URL}
- **Server:** ${server_label}
- **Model:** ${model_label}

## Results

| Test | Iter | Input Tokens | Output Tokens | TTFT (ms) | Total (ms) | TPS |
|------|------|-------------|---------------|-----------|------------|-----|
EOF

    # Append data rows (expects TSV on stdin)
    while IFS=$'\t' read -r test_name iter in_tok out_tok ttft total tps; do
        echo "| ${test_name} | ${iter} | ${in_tok} | ${out_tok} | ${ttft} | ${total} | ${tps} |" >> "$output_file"
    done

    cat >> "$output_file" <<'EOF'

## Notes

- TTFT = Time To First Token (ms)
- TPS = Tokens Per Second (output tokens / total duration)
- Total = End-to-end request duration (ms)
- Each test runs multiple iterations; results are averaged in the comparison report.
EOF
}


