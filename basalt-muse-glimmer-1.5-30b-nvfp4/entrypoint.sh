#!/bin/sh
# Entrypoint wrapper for the Basalt Muse Glimmer stack.
#
# Responsibilities:
#   1. Sync the API key into the basalt-keys volume
#      (/root/.basalt-key/.api_key — same /root/.<engine>-key convention
#      as the vLLM/SGLang/Strata/Basalt-Qwen4 stacks). Basalt never
#      generates a key of its own: with no key on the volume and API_KEY
#      unset, this wrapper generates one, so the server always starts
#      authenticated.
#   2. Render /data/basalt_config.json (v2) from environment variables.
#      Unset/empty vars = Basalt's own built-in default (the field is
#      simply not passed).
#   3. Download the model pack on first boot if ALLOW_DOWNLOAD=1 and the
#      pack is not already present (huggingface_hub CLI, installed in the
#      venv by the Dockerfile).
#   4. Exec the Basalt server with the rendered config and the API key
#      file.
set -eu

# --- 1. API key sync ---------------------------------------------------------
# The basalt-keys volume is mounted at /root/.basalt-key, following the
# /root/.<engine>-key/.api_key convention used by the vLLM/SGLang/Strata
# stacks (benchmark recover_api_key reads the same paths).
mkdir -p /root/.basalt-key
KEY_FILE=/root/.basalt-key/.api_key

if [ -n "${API_KEY:-}" ]; then
    # API_KEY set in .env → mirror it to the key file (umask 077).
    ( umask 077; printf '%s\n' "$API_KEY" > "$KEY_FILE" )
elif [ -s "$KEY_FILE" ]; then
    # API_KEY empty, key already on the volume → reuse it.
    :
else
    # API_KEY empty, no key on the volume → generate one. Basalt exits(2)
    # on an empty/missing --api-key-file and never writes a key itself.
    ( umask 077
      od -vN 32 -An -tx1 /dev/urandom | tr -d ' \n' | cut -c1-48 > "$KEY_FILE"
      printf '\n' >> "$KEY_FILE" )
    echo "[entrypoint] API_KEY unset and no key on the volume: generated a key at $KEY_FILE"
fi

# --- 2. Model pack path ------------------------------------------------------
# Fixed pack for this stack: Muse Glimmer 1.5 30B NVFP4 (~18 GiB), from
# jesdga/Muse-Glimmer-1.5-Basalt. Default location:
# /data/models/Muse-Glimmer-1.5-30B-NVFP4.basalt (MODEL_PATH env overrides
# for pre-fetched packs).
PACK_DIR="${MODEL_PATH:-/data/models}"
PACK_NAME="Muse-Glimmer-1.5-30B-NVFP4.basalt"
PACK_PATH="${PACK_DIR}/${PACK_NAME}"

# --- 3. Download on first boot (if ALLOW_DOWNLOAD=1) ------------------------
if [ "${ALLOW_DOWNLOAD:-0}" = "1" ] && [ ! -f "$PACK_PATH" ]; then
    echo "[entrypoint] ALLOW_DOWNLOAD=1 and pack not found at ${PACK_PATH}"
    echo "[entrypoint] Downloading Muse Glimmer 1.5 30B NVFP4 pack from Hugging Face..."
    mkdir -p "$PACK_DIR"
    # The venv carries huggingface_hub (installed by the Dockerfile); its
    # `hf` CLI is at /opt/basalt/.venv/bin/hf. The pack repo is public, so
    # HF_TOKEN is only needed for gated repos (huggingface_hub reads
    # HF_TOKEN from the environment itself).
    /opt/basalt/.venv/bin/hf download jesdga/Muse-Glimmer-1.5-Basalt "$PACK_NAME" --local-dir "$PACK_DIR"
    echo "[entrypoint] Download complete."
fi

# --- 4. Render basalt_config.json -------------------------------------------
# Config v2 shape: { "version": 2, "models": [...], "engine": {...}, "server": {...} }
# Only set fields are included; unset = Basalt's default.
CONFIG_FILE="/data/basalt_config.json"

# Build the models array (single model entry). The model path is the pack
# FILE; relative paths in the config resolve against the config file's
# directory (/data), so the absolute path is fine as-is.
MODEL_ENTRY="{\"model\": \"${PACK_PATH}\""

# Optional model-entry fields. Note: the pack's own name is the default
# alias; GPU unset = GPU 0 alone (Basalt's default, not "all visible").
# Muse Glimmer notes:
#   - CONTEXT max is 1048576; KV int8 is the recommended low-VRAM setting
#     (nvfp4 also exists: Meta's 4-bit recipe for the global layers).
#   - The pack carries Meta's DFlash 2 drafter; with it the engine's
#     default --spec is 16 (DRAFT_SPEC overrides, 0 = drafting off).
#   - VISION=dynamic is the only vision mode for this model.
#   - PROMPT_CACHE_EVERY snapshots the KV cache every N prompt tokens
#     (multiple of 2048 to align with the prompt chunks) so a repeated
#     prompt resumes from a checkpoint instead of recomputing. The
#     underlying prompt-cache is on by default (6 checkpoints).
# There is no PLE_IO / EXPERT_CACHE here: those flags belong to
# Qwen4-35B-A3B (n-gram table / expert arena) and Muse Glimmer is dense.
[ -n "${CONTEXT:-}" ]        && MODEL_ENTRY="${MODEL_ENTRY}, \"max-context\": ${CONTEXT}"
[ -n "${KV:-}" ]             && MODEL_ENTRY="${MODEL_ENTRY}, \"kv\": \"${KV}\""
[ -n "${VISION:-}" ]         && MODEL_ENTRY="${MODEL_ENTRY}, \"vision\": \"${VISION}\""
[ -n "${PARALLEL:-}" ]       && MODEL_ENTRY="${MODEL_ENTRY}, \"max-running\": ${PARALLEL}"
[ -n "${DRAFTER:-}" ]        && MODEL_ENTRY="${MODEL_ENTRY}, \"drafter\": \"${DRAFTER}\""
[ -n "${DRAFT_SPEC:-}" ]     && MODEL_ENTRY="${MODEL_ENTRY}, \"spec\": ${DRAFT_SPEC}"
[ -n "${PROMPT_CACHE_EVERY:-}" ] && MODEL_ENTRY="${MODEL_ENTRY}, \"prompt-cache-every\": ${PROMPT_CACHE_EVERY}"
[ -n "${GPU:-}" ]            && MODEL_ENTRY="${MODEL_ENTRY}, \"gpu\": \"${GPU}\""

MODEL_ENTRY="${MODEL_ENTRY}}"

# Server-level fields. host/port live in the config only (not on the CLI).
# max-queue / queue-timeout bound the wait for a slot: past the queue depth
# a request gets an immediate 429, past the timeout a 503 (both with
# Retry-After). Unset = no limit (Basalt's default).
SERVER_FIELDS="\"host\": \"0.0.0.0\", \"port\": 8080"
[ -n "${MAX_QUEUE:-}" ]     && SERVER_FIELDS="${SERVER_FIELDS}, \"max-queue\": ${MAX_QUEUE}"
[ -n "${QUEUE_TIMEOUT:-}" ] && SERVER_FIELDS="${SERVER_FIELDS}, \"queue-timeout\": ${QUEUE_TIMEOUT}"

# Compose the final JSON.
cat > "$CONFIG_FILE" <<EOF
{
  "version": 2,
  "models": [${MODEL_ENTRY}],
  "server": {${SERVER_FIELDS}}
}
EOF

echo "[entrypoint] Rendered config:"
cat "$CONFIG_FILE"

# --- 5. Exec the server ------------------------------------------------------
# The server reads the config from /data (host/port from its "server" block).
# The API key is passed via --api-key-file (CLI only; Basalt forbids keys in
# the config file). No key file = no key: Basalt warns and serves openly.
if [ -s "$KEY_FILE" ]; then
    exec /opt/basalt/bin/basalt serve \
        --config "$CONFIG_FILE" \
        --api-key-file "$KEY_FILE" \
        "$@"
else
    echo "[entrypoint] WARNING: no API key on the volume — the server will be open to the network" >&2
    exec /opt/basalt/bin/basalt serve \
        --config "$CONFIG_FILE" \
        "$@"
fi
