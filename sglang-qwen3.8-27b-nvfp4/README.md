# Qwen 27B NVFP4 -- SGLang Server

![NVIDIA](https://img.shields.io/badge/NVIDIA-76B900?style=for-the-badge&logo=nvidia&logoColor=white) ![Alibaba Cloud](https://img.shields.io/badge/Alibaba%20Cloud-FF6A00?style=for-the-badge&logo=alibabacloud&logoColor=white) ![Gittensor](https://img.shields.io/badge/Gittensor-1F2937?style=for-the-badge) ![SGLang](https://img.shields.io/badge/SGLang-4B8BBE?style=for-the-badge&logo=python&logoColor=white) ![Docker](https://img.shields.io/badge/Docker-2496ED?style=for-the-badge&logo=docker&logoColor=white)

Docker Compose deployment for Qwen 27B NVFP4 on SGLang (OpenAI-compatible API).

- **Model** -- `gittensor-model-hub/Qwen3.8-27B-NVFP4-RTX5090` (NVFP4, Mamba/hybrid attention)
- **Image** -- `lmsysorg/sglang:v1.0.0` (stable release, see *Notes*)
- **Speculative decoding** -- DSpark v2 drafter, enabled by default (set `SPECULATIVE_ALGORITHM=none` for full context)

by Renato Perini (mjordan79)

## Prerequisites

- **NVIDIA GPU** with CUDA drivers (tested on Geforce RTX 5090 -- 32 GB VRAM)
- **NVIDIA Container Toolkit** (natively or on WSL) installed (`nvidia-container-toolkit`)
- **Docker** + **Docker Compose**
- **HuggingFace token** for `gittensor-model-hub/Qwen3.8-27B-NVFP4-RTX5090` (`.env` -> `MODEL_NAME`)

### For remote access via HTTPS (optional)

- **DuckDNS account** with a subdomain (e.g., `your-domain.duckdns.org`) -- free, up to 5 subdomains
- **Ports 80 and 443** forwarded from your router to the Docker host
- DuckDNS subdomain pointing to your public IP (update at [duckdns.org](https://www.duckdns.org))

## Setup

### 1. Configure the HuggingFace token

Create a `.env` file in the same directory as `docker-compose.yml`:

```env
HF_TOKEN=hf_your_token_here

# Model (SGLang)
MODEL_NAME=gittensor-model-hub/Qwen3.8-27B-NVFP4-RTX5090
HF_CACHE_VOLUME=hf-cache-gittensor

# Reverse proxy (optional)
LETSENCRYPT_DOMAIN=your-domain.duckdns.org
LETSENCRYPT_EMAIL=you@example.com
```

> The token must **never** be hardcoded in docker-compose or the entrypoint.
> The cache lives on the named volume `hf-cache-gittensor` so it persists across container restarts.

For remote HTTPS access, the `LETSENCRYPT_DOMAIN` / `LETSENCRYPT_EMAIL` lines are already in the block above.

To pin a fixed API key (optional) instead of the auto-generated one, add `VLLM_API_KEY=sk-...` to `.env` (documented in `.env.example`). Keep the value in the gitignored `.env`, never in compose.

> `.env` is listed in `.gitignore` -- never commit it.
> The variable name is `VLLM_API_KEY` (not `SGLANG_API_KEY`) for **exact parity** with the sibling vLLM deployments; the `.env` convention is shared across the whole project.

### 2. Build and start

```bash
docker compose build
docker compose up -d
```

The first run downloads the model (~15 GB) and stores it in the HuggingFace cache mounted at `/root/.cache/huggingface`.

### 2b. Remote access via HTTPS (optional)

To expose the API over HTTPS through a DuckDNS domain, start with the proxy overlay:

```bash
docker compose -f docker-compose.yml -f docker-compose.proxy.yml up -d
```

This starts additional containers:
- **docker-gen** -- required by acme-companion (watches Docker events, no-op template)
- **nginx** -- vanilla reverse proxy on ports 80/443 with SSL hardening; generates a self-signed placeholder on first boot, then symlinks to the Let's Encrypt cert once issued
- **acme-companion** -- auto-provisions and renews a free Let's Encrypt certificate for `LETSENCRYPT_DOMAIN`

On the first run, certificate issuance takes ~2 minutes. Check progress:

```bash
docker compose -f docker-compose.yml -f docker-compose.proxy.yml logs -f acme-companion
```

Once the certificate is ready, access the API at `https://<your-domain.duckdns.org>`.

> **Without the proxy overlay**, the API is exposed directly on port `1238` (HTTP). Compose binds this port on `0.0.0.0` by default, so it is reachable from the LAN, not only localhost. It is Bearer-authenticated, but use the TLS proxy for anything non-local.
>
> **Port 80/443 conflict:** every proxy overlay in this repo binds the same host ports 80/443 -- **only one proxy can run at a time** (this proxy and the `vllm-qwen-3.8-27b-nvfp4` proxy additionally share the same domain). The direct-mode ports do not conflict (Qwen-vLLM `1235`, Muse `1236`, Nemotron `1237`, Qwen-SGLang `1238`, Gemma 4 `1239`).

### 3. Get your API key

API authentication is **enabled by default** (`ENABLE_API_KEY=true`). On the first run, the entrypoint generates a key and prints it to the logs:

```bash
docker compose logs | grep "Generated API key"
```

Save this value -- it will **not** be shown again on subsequent restarts. You can also retrieve it anytime:

```bash
docker exec sglang-qwen-server cat /root/.sglang-key/.api_key
```

To disable authentication, edit `docker-compose.yml` and change the pass-through entry `- ENABLE_API_KEY` to `- ENABLE_API_KEY=false` (`.env` only holds the variables in `.env.example`; tuning is done in the compose file).

### 4. Verify

**Direct mode (default):**

```bash
curl http://localhost:1238/v1/models \
  -H "Authorization: Bearer YOUR_API_KEY"
```

**Proxy mode (with overlay):**

```bash
curl -k https://<your-domain.duckdns.org>/v1/models \
  -H "Authorization: Bearer YOUR_API_KEY"
```

You should see the model in the list.

## Usage (OpenAI-compatible API)

```bash
# Direct mode
curl http://localhost:1238/v1/chat/completions \
  -H "Authorization: Bearer YOUR_API_KEY" \
  -H "Content-Type: application/json" \
  -d '{
    "model": "gittensor-model-hub/Qwen3.8-27B-NVFP4-RTX5090",
    "messages": [
      {"role": "user", "content": "Hello, who are you?"}
    ]
  }'

# Proxy mode (HTTPS)
curl -k https://<your-domain.duckdns.org>/v1/chat/completions \
  -H "Authorization: Bearer YOUR_API_KEY" \
  -H "Content-Type: application/json" \
  -d '{
    "model": "gittensor-model-hub/Qwen3.8-27B-NVFP4-RTX5090",
    "messages": [
      {"role": "user", "content": "Hello, who are you?"}
    ]
  }'
```

> Use `-k` (insecure) on first boot before Let's Encrypt issues the cert (self-signed placeholder). Remove `-k` once the cert is active.

## Configurable Parameters

All parameters are in `docker-compose.yml` under `environment` (values marked *from `.env`* are interpolated from your `.env` file):

### Model & quantization

| Variable | Default | Description |
|---|---|---|
| `MODEL_NAME` | `gittensor-model-hub/Qwen3.8-27B-NVFP4-RTX5090` | HuggingFace model name -- set in `.env` |
| `HF_CACHE_VOLUME` | `hf-cache-gittensor` | Named volume for the HF cache |
| `KV_CACHE_DTYPE` | `fp8_e4m3` | KV cache data type |
| `MEM_FRACTION_STATIC` | `0.85` | Fraction of usable VRAM (0.0-1.0). Deviates from the model card (0.90): 0.85 is the zero-UVM-spill tuning for the WDDM/WSL2 target platform |
| `TRUST_REMOTE_CODE` | `false` | Pass `--trust-remote-code`. `false` for this checkpoint (no custom HF modeling code ships with it); set `true` only if the model gains a `modeling_*.py` / `auto_map` |
| `HF_TOKEN` | *(from `.env`)* | HuggingFace token |

### Performance

| Variable | Default | Description |
|---|---|---|
| `ATTENTION_BACKEND` | `flashinfer` | Attention backend |
| `MAX_RUNNING_REQUESTS` | `2` | Maximum concurrent requests |
| `CONTEXT_LENGTH` | `262144` | Context length (architecture ceiling -- the effective per-request window is `min(CONTEXT_LENGTH, KV pool)`; the pool is what you can tune via `MEM_FRACTION_STATIC`) |
| `CHUNKED_PREFILL_SIZE` | `1024` | Chunked prefill size (model card: `2048`; `1024` is the WDDM/WSL2 low-spill tuning) |
| `MAX_MAMBA_CACHE_SIZE` | `12` | Maximum Mamba cache entries |

### Mamba (hybrid attention state)

| Variable | Default | Description |
|---|---|---|
| `MAMBA_SSM_DTYPE` | `bfloat16` | Mamba SSM data type |
| `MAMBA_RADIX_CACHE_STRATEGY` | `extra_buffer_lazy` | Mamba radix cache strategy (model card default) |

### Speculative decoding (DSpark v2)

| Variable | Default | Description |
|---|---|---|
| `SPECULATIVE_ALGORITHM` | `DSPARK` | `DSPARK` for the fastest profile, or `none` for full context |
| `SPECULATIVE_DRAFT_MODEL_PATH` | `gittensor-model-hub/Qwen3.8-27B-DSpark-NVFP4` | DSpark v2 drafter |
| `SPECULATIVE_DSPARK_BLOCK_SIZE` | `7` | DSpark block size |
| `SPECULATIVE_DRAFT_MODEL_QUANTIZATION` | `modelopt_fp4` | Drafter quantization (required for the NVFP4 checkpoint) |

> The default DSpark profile is the fastest model-card configuration (161.7 tok/s). Use `SPECULATIVE_ALGORITHM=none` when the full 262K context window is required.

### Optional: vLLM-Copilot budget

vLLM-Copilot is an **optional** VS Code client for this stack -- the server needs no client-side tuning and serves any OpenAI-compatible consumer out of the box. The parameters below are the recommended entry if you use the extension: they keep the Output Length picker and the input window inside the measured ~129.6K KV pool (worst case `67584 + 32768 = 100.4K`), so the client neither 400s the request nor triggers a silent `--allow-auto-truncate` prompt cut.

Recommended model entry (`sglang/gittensor-model-hub/Qwen3.8-27B-NVFP4-RTX5090`):

| Parameter | Value | Rationale |
|---|---|---|
| `maxOutputTokens` | `[32768, 16384, 8192]` (array -- Output Length picker, first value = default) | Effective per-request window is the measured KV pool (~129.6K tokens at `MEM_FRACTION_STATIC=0.85` on the WDDM/WSL2 target platform), not the 262K architecture ceiling. Default pick 32768 keeps the worst case `67584 + 32768 = 100.4K < 129.6K`. A 65536 pick would leave ~64K input headroom: enough for the base agent prompt (~30K), but multi-turn history can still exceed it and `--allow-auto-truncate` would then **silently truncate the prompt** -- losing context with no error. |
| `maxInputTokens` | `67584` | Pinned below the auto-computed `pool - 32768 = 96.8K`: `67584 + 32768 = 100.4K` stays under the measured pool with ~29.2K slack. |

**Trade-off:** omitting the 65536 pick removes one-shot very long generation. To get it back, raise `MEM_FRACTION_STATIC` to 0.90 -- on the WDDM/WSL2 target platform 0.90 causes UVM spill, 0.85 avoids it -- or accept that a second concurrent request waits for KV release.

### Template kwargs (per-request)

The model's chat template accepts these kwargs in the `chat_template_kwargs` field of the `/v1/chat/completions` request body. This stack's entrypoint sets no server-side defaults, so the template defaults (column 2) apply unless the client sends kwargs.

| Kwargs | Default | Effect |
|---|---|---|
| `reasoning_effort` | `xhigh` | `xhigh` / `medium` / `low`. xhigh is the cheapest at equal accuracy (245 vs 584 reasoning tokens at 12/12 on the card's validation set). Invalid values raise. |
| `enable_thinking` | `true` | `false` emits a closed, empty think block -- use for short answers |
| `preserve_thinking` | `true` | Keeps reasoning in history; `false` is prefix-cache safe. For this stack's mamba prefix-cache (align blocks of 1600 tokens) keep it `false` so the prompt prefix stays stable across turns and multi-turn TTFT is preserved |
| `tool_call_format` | `xml` | `json` switches to `{"name": ..., "arguments": {...}}` |
| `continue_final_message` | `false` | Prefills the final assistant turn; takes precedence over `add_generation_prompt` |
| `auto_disable_thinking_with_tools` | `false` | Turns thinking off when tools are present |
| `max_tool_arg_chars` / `max_tool_response_chars` | `0` | Opt-in truncation of tool args / tool responses; `0` = off |

`system` and `developer` roles are both accepted, and consecutive tool responses are grouped into a single turn.

### Behavior & features

| Variable | Default | Description |
|---|---|---|
| `REASONING_PARSER` | `qwen3` | Parser that splits reasoning content from the response |
| `TOOL_CALL_PARSER` | `qwen3_coder` | Tool-call response parser |
| `ALLOW_AUTO_TRUNCATE` | `true` | Pass `--allow-auto-truncate` (auto-truncate over-long prompts) |
| `JSON_MODEL_OVERRIDE_ARGS` | `{"language_model_only": true}` | JSON string for `--json-model-override-args`. Default disables the vision tower (same convention as the sibling vLLM stack: encoder weights never loaded, VRAM freed for KV cache; multimodal requests rejected). Set `{}` to serve images, or a custom JSON string for other config overrides |

### API & server

| Variable | Default | Description |
|---|---|---|
| `ENABLE_API_KEY` | `true` | API key authentication (auto-generates on first run) |
| `VLLM_API_KEY` | *(empty -> auto-generated)* | Pass-through: set a fixed key in `.env` (gitignored -- the one secret allowed there); if empty, the entrypoint generates and persists `sk-<uuid>` |
| `PORT` | `30000` | In-container port (host mapping `1238:30000`) |

### Logging

| Variable | Default | Description |
|---|---|---|
| `LOG_LEVEL` | `info` | Logger level (`--log-level`). The periodic `Decode batch ... gen throughput` stats lines are INFO -- set `warning` only if you do not need them |
| `LOG_LEVEL_HTTP` | `warning` | HTTP server log level (`--log-level-http`); silences per-request access chatter (parity with the sibling vLLM stack's `--uvicorn-log-level warning`) |
| `DECODE_LOG_INTERVAL` | `400` | Decode steps between throughput stats lines (SGLang default 40 approx. 1 line/s; 400 approx. 1 line every ~8s, close to the vLLM stats cadence) |

### Runtime & low-level

| Variable | Default | Description |
|---|---|---|
| `NVIDIA_VISIBLE_DEVICES` | `all` | GPU passthrough |
| `NVIDIA_DRIVER_CAPABILITIES` | `compute,utility` | GPU driver capabilities |

### Proxy overlay (Let's Encrypt)

| Variable | Default | Description |
|---|---|---|
| `LETSENCRYPT_DOMAIN` | *(none)* | Domain for Let's Encrypt certificate (e.g., `your-domain.duckdns.org`) |
| `LETSENCRYPT_EMAIL` | *(none)* | Email for Let's Encrypt certificate notifications |

## Security posture

The nginx control set is identical to the sibling vLLM stacks (allowlist, rate limit, body cap, TLS). The engine is SGLang, not vLLM:

**Why the allowlist is the main defense:** SGLang exposes a wider native surface than vLLM (`/generate`, `/get_model_info`, `/server_info`, `/v1/models`, `/metrics`, `/abort_request`, ...) and its `--api-key` key coverage is version-dependent. The allowlist keeps every non-`/v1` path blocked regardless of what the key covers -- the clients use only the OpenAI-compatible `/v1/*` surface. **Probe at first activation:** with the server up, `GET /v1/models` and one non-`/v1` path (e.g. `/get_model_info`) without a key (expect 401/404) and confirm no client depends on a non-`/v1` path; if one does, extend the allowlist deliberately.

**Controls (nginx, HTTPS path):**

| Control | Value | Purpose |
|---|---|---|
| Endpoint allowlist | only `/v1/*` and `/health` are proxied, everything else -> `404` | blocks the entire non-OpenAI native surface |
| Rate limit | 10 req/s per IP, burst 20, then `503` | bounds abuse and queue-flooding |
| Body-size cap | `client_max_body_size 4m` | the full context window fits with margin; bounds abuse |
| TLS | Mozilla Intermediate, HSTS, OCSP stapling | transport |

**Controls (engine):** no `VLLM_MAX_N_SEQUENCES` equivalent in this stack -- the engine is SGLang. Concurrency is bounded by `--max-running-requests` (`MAX_RUNNING_REQUESTS`).

**Residual risks:**

- Port `1238` stays published on the host in proxy mode (see known limitation above) -- LAN-only exposure; the non-allowlisted native surface is reachable on 1238 with no nginx in front.
- `LETSENCRYPT_DOMAIN` is shared with the qwen stack -- only one of the two can hold the public 80/443 proxy at a time (see Notes).
- `TRUST_REMOTE_CODE` defaults to `false`: this checkpoint ships no custom HF modeling code (no `modeling_*.py`, no `auto_map`), so no remote-code surface is exposed at load. Set `TRUST_REMOTE_CODE=true` only if the checkpoint later gains a `modeling_*.py`/`auto_map`; with `true` it becomes a supply-chain trust in the Hugging Face repo, not a runtime API surface.

## Notes

- **Image:** `lmsysorg/sglang:v1.0.0` is the first 1.0-series stable release (multi-arch; the default tag carries CUDA 13.0, a `v1.0.0-cu130` variant exists, and arm64 is available via `v1.0.0-runtime`/`v1.0.0`). All the 0.5-series fixes this stack relied on (DSpark NVFP4 drafter, Mamba + speculative-decode fixes) are in it, plus the new `sgl-router` 0.1.0 (in-image, unused in this single-node setup). The entrypoint flags were audited against the 1.0 removal table -- none are renamed or removed. Breaking-change notes: admin endpoints (`/v1/weight/updates`, LoRA, `/set_internal_state`, `/pause_generation`, ...) now require `--admin-api-key` separately from `--api-key` (this stack only serves `/v1/chat/completions` + `/health`, so no change was made); the hybrid-Mamba checkpoint default moved to level 2; invalid env-var values now stop startup; `SGL_`-prefixed legacy env vars are rejected. The old 0.5-series image (`sglang-qwen-38-27b-nvfp4-sglang:v0.5.23`-based build) remains locally tagged for rollback.
- **Rebuild note (CUDA toolkit):** sgl-deep-gemm asserts that `/usr/local/cuda/bin/nvcc` is executable at startup (JIT/PDL init). `apt full-upgrade` in the Dockerfile can pull newer `cuda-toolkit-*-config-common` packages that register a partial toolkit alternative and flip `/usr/local/cuda` to a dir without `nvcc`. The build holds `cuda-toolkit-config-common` and re-pins the `cuda` alternative back to the toolkit dir it read before the upgrade (defensive — the v1.0.0 image already ships a clean single 13.0 alternative in auto mode). After any future base-image bump, run `docker compose run --rm sglang update-alternatives --list cuda` (note: `--list`, not `-l`, which this Debian variant rejects) and confirm `/usr/local/cuda/bin/nvcc` exists; adjust the pin in the Dockerfile if the active alternative points to a dir without `nvcc`.
- **API Key:** enabled by default (`ENABLE_API_KEY=true`). An `sk-<uuid>` is auto-generated on first run and saved to the `sglang-keys` volume at `/root/.sglang-key/.api_key`. Retrieve it with `docker exec sglang-qwen-server cat /root/.sglang-key/.api_key`. To use a fixed key, set `VLLM_API_KEY` in `.env` (gitignored; compose passes it through and the entrypoint uses it instead of generating one). To disable, change `- ENABLE_API_KEY` to `- ENABLE_API_KEY=false` in `docker-compose.yml`.
- **DSpark v2:** enabled by default with the Gittensor drafter. It reaches the model-card profile of 161.7 tok/s on a dedicated 32 GB GPU; with speculation enabled the practical context window is about 165K tokens.
- **VRAM:** with `MEM_FRACTION_STATIC=0.85` on 32 GB, the main model and approximately 1.4 GB drafter fit in the static budget.
- **HuggingFace Cache:** the cache is mounted at `/root/.cache/huggingface` and persists across container restarts (named volume `hf-cache-gittensor`).
- **Port:** the API is exposed on host port `1238` (mapped from internal port 30000), bound to `0.0.0.0` by default -- reachable from the LAN, not only localhost. It is Bearer-authenticated, but prefer the TLS proxy for non-local access.
- **Reverse Proxy:** two modes via overlay:
  - **Direct** (default): `docker compose up -d` -> API on port `1238` (HTTP, LAN-reachable, Bearer-authenticated)
  - **Proxy**: `docker compose -f docker-compose.yml -f docker-compose.proxy.yml up -d` -> API on `https://<your-domain.duckdns.org>` (HTTPS, remote)
  - The proxy overlay adds 3 containers: `docker-gen` (required by acme-companion), `nginx` (reverse proxy with SSL), and `acme-companion` (Let's Encrypt cert management). Nginx generates a self-signed placeholder on first boot and symlinks to the Let's Encrypt cert once issued. The domain (`LETSENCRYPT_DOMAIN`) is resolved from `.env` at runtime -- never hardcoded in config files.
  - **Known limitation:** the overlay's `ports: []` does NOT remove the base file's `1238:30000` publish (Compose merges lists; an empty list is a no-op). Port `1238` stays published on the host even in proxy mode -- LAN hosts can reach SGLang directly, bypassing the nginx allowlist (see Security posture).
  - **80/443 exclusivity:** every proxy overlay in this repo binds the same host ports 80/443 -- run **one** proxy at a time. This proxy and the `vllm-qwen-3.8-27b-nvfp4` proxy additionally share the same `LETSENCRYPT_DOMAIN` (from each `.env`).
- **DuckDNS:** register at [duckdns.org](https://www.duckdns.org), create a subdomain, and ensure it resolves to your public IP. Ports 80 and 443 must be forwarded from your router to the Docker host for Let's Encrypt validation. Set `LETSENCRYPT_DOMAIN` in `.env` to your DuckDNS subdomain.
- **Let's Encrypt:** no separate registration required. The `acme-companion` container handles certificate issuance and renewal automatically. Provide `LETSENCRYPT_EMAIL` in `.env` for renewal notifications.

## Useful Commands

```bash
# Start (direct mode -- HTTP on port 1238, bound to 0.0.0.0)
docker compose up -d

# Start with HTTPS proxy (remote access via DuckDNS)
docker compose -f docker-compose.yml -f docker-compose.proxy.yml up -d

# Real-time logs
docker compose logs -f

# Proxy logs (acme-companion certificate status)
docker compose -f docker-compose.yml -f docker-compose.proxy.yml logs -f acme-companion

# Stop (direct mode)
docker compose down

# Stop (proxy mode)
docker compose -f docker-compose.yml -f docker-compose.proxy.yml down

# Stop and remove volumes (re-downloads model on next start)
docker compose down -v

# Rebuild after entrypoint/Dockerfile changes
docker compose build --no-cache
```
