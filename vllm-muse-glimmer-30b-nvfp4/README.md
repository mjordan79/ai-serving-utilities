# Muse Glimmer 1.5 30B NVFP4 -- vLLM Server

![NVIDIA](https://img.shields.io/badge/NVIDIA-76B900?style=for-the-badge&logo=nvidia&logoColor=white) ![Meta](https://img.shields.io/badge/Meta-0081FB?style=for-the-badge&logo=meta&logoColor=white) ![vLLM](https://img.shields.io/badge/vLLM-4B8BBE?style=for-the-badge&logo=python&logoColor=white) ![Docker](https://img.shields.io/badge/Docker-2496ED?style=for-the-badge&logo=docker&logoColor=white)

Docker Compose deployment for [meta-models/Muse-Glimmer-1.5-30B-NVFP4](https://huggingface.co/meta-models/Muse-Glimmer-1.5-30B-NVFP4) on vLLM (OpenAI-compatible API) -- a dense 29.6B multimodal model (52 layers, Apache 2.0) with a ViT-G/14 vision encoder, NVFP4-quantized weights in ModelOpt mixed-precision format (`modelopt_mixed`; vision tower and embeddings stay in BF16). Runs on vLLM **nightly** (see *Notes*) -- the 1.5 checkpoint requires upstream PR #75696, which no release tag contains yet.

by Renato Perini (mjordan79)

## How this model answers

Muse Glimmer does **not** use JSON tool calls or `think` tags. Its output is **channel-scoped**:

- `to=self` -- internal reasoning channel
- `to=user` -- the final answer channel
- `to=commentary` -- intermediate commentary channel (1.5)
- ATEM XML blocks for tool calls

The vLLM `muse_glimmer` reasoning and tool-call parsers (native since vLLM 0.27.0) decode these channels and map them onto the standard `reasoning` / `content` / `tool_calls` response fields. Two consequences:

1. **Never run greedy.** The checkpoint is tuned for `temperature 1.0 / top_p 0.95 / top_k 64`. The server loads that generation config (`--generation-config auto`); request payloads should carry the same sampling.
2. **Size `max_tokens` generously.** A tight cap truncates the final `to=user` channel mid-stream: the response ends with `finish_reason: stop` and an **empty `content` field** while the reasoning channel looks fine.

Reasoning strength is controlled **client-side** via a line in the system prompt:

```
Reasoning strength: <low|medium|high|xhigh>
```

There is no `enable_thinking` flag and no `chat_template_kwargs` knob for this model.

## Prerequisites

- **NVIDIA GPU** with CUDA drivers (tested on GeForce RTX 5090 -- 32 GB VRAM, `TP_SIZE=1`)
- **NVIDIA Container Toolkit** (natively or on WSL) installed (`nvidia-container-toolkit`)
- **Docker** + **Docker Compose**
- **HuggingFace token** for `meta-models/Muse-Glimmer-1.5-30B-NVFP4`

### For remote access via HTTPS (optional)

- **DuckDNS account** with a subdomain (e.g., `your-domain.duckdns.org`) -- free, up to 5 subdomains
- **Ports 80 and 443** forwarded from your router to the Docker host
- DuckDNS subdomain pointing to your public IP (update at [duckdns.org](https://www.duckdns.org))

## Setup

### 1. Configure the HuggingFace token

Create a `.env` file in the same directory as `docker-compose.yml` (a filled `.env.example` is included):

```env
HF_TOKEN=hf_your_token_here
MODEL_NAME=meta-models/Muse-Glimmer-1.5-30B-NVFP4
QUANTIZATION=modelopt_mixed
HF_CACHE_VOLUME=hf-cache-museglimmer
#MAX_MODEL_LEN=131072
MAX_MODEL_LEN=auto
```

> The token must **never** be hardcoded in docker-compose or the entrypoint.

For remote HTTPS access, also add:

```env
LETSENCRYPT_DOMAIN=your-domain.duckdns.org
LETSENCRYPT_EMAIL=you@example.com
```

To pin a fixed API key (optional) instead of the auto-generated one, add `VLLM_API_KEY=sk-...` to `.env` (documented in `.env.example`). Keep the value in the gitignored `.env`, never in compose.

> `.env` is listed in `.gitignore` -- never commit it.

### 2. Build and start

```bash
docker compose build
docker compose up -d
```

The first run downloads the model (~25 GB) and stores it in the HuggingFace cache mounted at `/root/.cache/huggingface`. Initialization takes ~10 minutes; the healthcheck has a 600 s start period for exactly this reason. Watch the logs:

```bash
docker compose logs -f
```

Expected at the end of init (recipe numbers, 1x RTX 5090): ~28.8 GB used of 32.6 GB available, KV pool of ~179,647 tokens at the full 128K context, no OOM.

### 2b. Remote access via HTTPS (optional)

To expose the API over HTTPS through a DuckDNS domain, start with the proxy overlay:

```bash
docker compose -f docker-compose.yml -f docker-compose.proxy.yml up -d
```

This starts additional containers:
- **muse-docker-gen** -- required by acme-companion (watches Docker events, no-op template)
- **muse-nginx** -- vanilla reverse proxy on ports 80/443 with SSL hardening; generates a self-signed placeholder on first boot, then symlinks to the Let's Encrypt cert once issued
- **muse-acme** -- auto-provisions and renews a free Let's Encrypt certificate for `LETSENCRYPT_DOMAIN`

On the first run, certificate issuance takes ~2 minutes. Check progress:

```bash
docker compose -f docker-compose.yml -f docker-compose.proxy.yml logs -f acme-companion
```

Once the certificate is ready, access the API at `https://<your-domain.duckdns.org>`.

> **Without the proxy overlay**, the API is exposed directly on port `1236` (HTTP). Compose binds this port on `0.0.0.0` by default, so it is reachable from the LAN, not only localhost. It is Bearer-authenticated, but use the TLS proxy for anything non-local.
>
> **Port 80/443 conflict:** if any of the other deployments in this repo runs its proxy overlay at the same time, both stacks claim 80/443 on the same host. Run one proxy at a time. The direct-mode ports do not conflict (Qwen `1235`, Muse `1236`, Nemotron `1237`, Qwen-SGLang `1238`, Gemma 4 `1239`).

### 3. Get your API key

API authentication is **enabled by default** (`ENABLE_API_KEY=true`). On the first run, the entrypoint generates a key and prints it to the logs:

```bash
docker compose logs | grep "Generated API key"
```

Save this value -- it will **not** be shown again on subsequent restarts. You can also retrieve it anytime:

```bash
docker exec vllm-museglimmer-server cat /root/.vllm-key/.api_key
```

To disable authentication, edit `docker-compose.yml` and change the pass-through entry `- ENABLE_API_KEY` to `- ENABLE_API_KEY=false` (`.env` only holds the variables in `.env.example`; tuning is done in the compose file).

### 4. Verify

**Direct mode (default):**

```bash
curl http://localhost:1236/v1/models
```

**Proxy mode (with overlay):**

```bash
curl -k https://<your-domain>/v1/models \
  -H "Authorization: Bearer YOUR_API_KEY"
```

You should see the model in the list.

## Usage (OpenAI-compatible API)

```bash
# Direct mode
curl http://localhost:1236/v1/chat/completions \
  -H "Authorization: Bearer YOUR_API_KEY" \
  -H "Content-Type: application/json" \
  -d '{
    "model": "vllm/meta/museglimmer-1.5-30b-nvfp4",
    "messages": [
      {"role": "system", "content": "Reasoning strength: medium"},
      {"role": "user", "content": "Hello, who are you?"}
    ],
    "temperature": 1.0,
    "top_p": 0.95,
    "top_k": 64,
    "max_tokens": 1024
  }'
```

> Use `-k` (insecure) on first boot before Let's Encrypt issues the cert (self-signed placeholder). Remove `-k` once the cert is active.
>
> **Images:** Muse Glimmer is a VLM -- you can send `image_url` parts (base64 or URL) in message content alongside text.
>
> **Tool calling:** pass the standard OpenAI `tools` array with `tool_choice: "auto"`. The `muse_glimmer` parser translates the model's ATEM XML blocks into `tool_calls`; the server must be started with `--enable-auto-tool-choice` (default here).

## Configurable Parameters

All parameters are in `docker-compose.yml` under `environment` (values marked *from `.env`* are interpolated from your `.env` file; runtime defaults come from `entrypoint.sh`):

### Model & quantization

| Variable | Default | Description |
|---|---|---|
| `MODEL_NAME` | `meta-models/Muse-Glimmer-1.5-30B-NVFP4` | HuggingFace model name |
| `SERVED_MODEL_NAME` | `vllm/meta/museglimmer-1.5-30b-nvfp4` | Name exposed via `/v1/models` |
| `QUANTIZATION` | `modelopt_mixed` | Quantization backend -- mandatory: the checkpoint's `quant_algo` is `MIXED_PRECISION` and vLLM hard-fails on any other value |
| `HF_CACHE_VOLUME` | `hf-cache-museglimmer` | Named volume for the HF cache |
| `MAX_MODEL_LEN` | `131072` | Maximum context length (128K) |
| `DTYPE` | `auto` | Data type for model weights |
| `TRUST_REMOTE_CODE` | `false` | Pass `--trust-remote-code`. `false` for this stack (Muse Glimmer is a built-in vLLM architecture and the NVFP4 checkpoint is handled natively via `modelopt_mixed` -- no custom HF modeling code expected); set `true` only if the checkpoint fails to load with a `--trust-remote-code` error |
| `HF_TOKEN` | *(from `.env`)* | HuggingFace token |

### Performance

| Variable | Default | Description |
|---|---|---|
| `TP_SIZE` | `1` | Tensor parallelism (1 = single GPU) |
| `GPU_MEMORY_UTILIZATION` | `0.94` | Fraction of usable VRAM (0.0-1.0) |
| `MAX_NUM_SEQS` | `1` | Maximum concurrent sequences |
| `MAX_NUM_BATCHED_TOKENS` | `6144` | Maximum tokens per prefill batch |
| `MAX_NUM_QUEUED_REQS` | `4` | Admission cap: max in-flight requests (waiting + running); `4` = `4x MAX_NUM_SEQS`. Overflow -> HTTP `503` |
| `MAX_NUM_QUEUED_TOKENS` | `128K` | Admission cap: max queued prefill tokens counted conservatively (prefix-cache hits are not subtracted); `128K` spans the full single-prompt context, so a long prompt up to `MAX_MODEL_LEN` is admitted. Overflow -> HTTP `503` |
| `KV_CACHE_DTYPE` | `fp8_e4m3` | KV cache data type (`fp8_e4m3` to halve KV footprint) |
| `ATTENTION_BACKEND` | `flashinfer` | Attention backend |
| `PERFORMANCE_MODE` | `interactivity` | vLLM performance mode |
| `ENABLE_CHUNKED_PREFILL` | `true` | Split long prefills into chunks |
| `ENABLE_PREFIX_CACHING` | `true` | Cache shared prompt prefixes |
| `ENABLE_HYBRID_KV_CACHE_MANAGER` | `true` | Hybrid (CPU+GPU) KV cache manager |
| `ENABLE_SPEC_DECODING` | `false` | DFlash speculative decoding (see Notes) |
| `SPEC_METHOD` | `dflash` | Speculative decoding method |
| `SPEC_MODEL` | `meta-models/Muse-Glimmer-1.5-30B-assistant` | DFlash draft head |
| `SPEC_NUM_TOKENS` | `15` | Speculative tokens per step |
| `PER_REQUEST_SPEC_DECODE_METRICS` | `none` | Per-request spec-decode acceptance metrics in the response (`metrics.speculative_decoding`): `none` off \| `summary` \| `detailed` |

### Optional: vLLM-Copilot budget

vLLM-Copilot is an **optional** VS Code client for this stack -- the server needs no client-side tuning and serves any OpenAI-compatible consumer out of the box. The parameters below are the recommended entry if you use the extension: a generous `maxOutputTokens` protects the final `to=user` channel from empty-content truncation, and an unset `maxInputTokens` keeps every prompt + `max_tokens` pair inside the 128K window.

Recommended model entry (`vllm/meta/museglimmer-1.5-30b-nvfp4`):

| Parameter | Value | Rationale |
|---|---|---|
| `maxOutputTokens` | `65536` | `MAX_MODEL_LEN=131072` gives 65536 output headroom at zero input. The cap must be generous (see *How this model answers*): a tight cap truncates the final `to=user` channel with an empty `content` field. |
| `maxInputTokens` | *(unset)* | Auto-computed as `131072 - 65536 = 65536`. Do **not** pin it to a value above `MAX_MODEL_LEN - maxOutputTokens` (e.g. 100K): vLLM hard-rejects any request with `prompt + max_tokens > MAX_MODEL_LEN` with a 400 -- an input claim of 100K is false on a 128K window. |
| `defaultParams` | `{ temperature: 1.0, top_p: 0.95, top_k: 64 }` | Carries the checkpoint's tuned sampling (temp 1.0 / top_p 0.95 / top_k 64) on every request, per the model card. Without it the entry relies solely on the server's `--generation-config auto`; if that resolution changes, the model silently falls back to greedy. |

### Behavior & features

| Variable | Default | Description |
|---|---|---|
| `REASONING_PARSER` | `muse_glimmer` | Parser that splits the `to=self` channel into `reasoning` (forces `skip_special_tokens=False`) |
| `TOOL_CALL_PARSER` | `muse_glimmer` | Translates ATEM XML blocks into OpenAI `tool_calls` |
| `GENERATION_CONFIG` | `auto` | Load the checkpoint's published generation config (temp 1.0 / top_p 0.95 / top_k 64) -- see Notes |
| `ENABLE_AUTO_TOOL_CHOICE` | `true` | Allow `tool_choice: "auto"` |

### API & server

| Variable | Default | Description |
|---|---|---|
| `ENABLE_API_KEY` | `true` | API key authentication (auto-generates on first run) |
| `VLLM_API_KEY` | *(empty -> auto-generated)* | Pass-through: set a fixed key in `.env` (gitignored -- the one secret allowed there); if empty, the entrypoint generates and persists `sk-<uuid>` |
| `ENABLE_REQUEST_METRICS` | `true` | Per-request metrics (profiling) |
| `DISABLE_LOG_STATS` | `false` | Disable periodic vLLM throughput statistics; requires `ENABLE_REQUEST_METRICS=false` |
| `ENABLE_PROMPT_TOKENS_DETAILS` | `true` | Detailed prompt-token breakdown in usage |
| `PORT` | `8000` | In-container port (host mapping `1236:8000`) |

### Runtime & low-level

| Variable | Default | Description |
|---|---|---|
| `SAFETENSORS_LOAD_STRATEGY` | `prefetch` | Weight loading strategy |
| `VLLM_USE_V2_MODEL_RUNNER` | `1` | **Hardcoded in `docker-compose.yml`** (not a pass-through): the V2 model runner is the GA default on vLLM 0.30; pinned to `1` -- one-line rollback to the V1 runner: `0`; `VLLM_WSL2_ENABLE_PIN_MEMORY=1` enables the V2 UVA path on the target WSL2 platform |
| `VLLM_MEMORY_PROFILER_ESTIMATE_CUDAGRAPHS` | `1` | Estimate CUDA-graph memory in the profiler (on) |
| `VLLM_FLASHINFER_AUTOTUNE_CACHE_DIR` | `/tmp/flashinfer_autotune_cache` | FlashInfer autotune cache location |
| `NVIDIA_VISIBLE_DEVICES` | `all` | GPU passthrough |
| `NVIDIA_DRIVER_CAPABILITIES` | `compute,utility` | GPU driver capabilities |

### Proxy overlay (Let's Encrypt)

| Variable | Default | Description |
|---|---|---|
| `LETSENCRYPT_DOMAIN` | *(none)* | Domain for Let's Encrypt certificate (e.g., `your-domain.duckdns.org`) |
| `LETSENCRYPT_EMAIL` | *(none)* | Email for Let's Encrypt certificate notifications |

## Security posture

Hardened against the [vLLM security docs](https://docs.vllm.ai/en/latest/usage/security/); the unauthenticated-endpoint list below was probed live on this repo's vLLM stacks; re-probe it after each vLLM upgrade, as endpoint authentication can change between releases. This stack shares the identical nginx control set.

**What `--api-key` does not protect:** the key only authenticates `/v1`, `/v2` and `/inference`. The following endpoints answer **without credentials**: `/invocations` (SageMaker-compatible inference -- a full auth bypass), `/generative_scoring`, `/tokenize`, `/detokenize`, `/scale_elastic_ep`, `/is_scaling_elastic_ep`, `/ping`, `/version`, `/metrics`, `/load`.

**Controls (nginx, HTTPS path):**

| Control | Value | Purpose |
|---|---|---|
| Endpoint allowlist | only `/v1/*` and `/health` are proxied, everything else -> `404` | blocks every unauthenticated endpoint above; endpoints added by future vLLM releases stay blocked by default |
| Rate limit | 10 req/s per IP, burst 20, then `503` | bounds abuse and queue-flooding |
| Body-size cap | `client_max_body_size 4m` | the full 128k-token context fits with margin; bounds abuse |
| TLS | Mozilla Intermediate, HSTS, OCSP stapling | transport |

**Controls (vLLM):** `VLLM_MAX_N_SEQUENCES=16` caps the `n` parameter (vLLM default 16384). Dev-mode endpoints, profilers, gRPC and endpoint plugins are off by default in this entrypoint. Admission control (`--max-num-queued-reqs` / `--max-num-queued-tokens`, defaults `4` / `128K`) caps in-flight requests and queued prefill tokens server-side; overflow returns HTTP `503` from the engine as a backstop under the nginx rate limit.

**Residual risks:**

- Port `1236` stays published on the host in proxy mode (see known limitation above) -- LAN-only exposure. The unauthenticated endpoints listed above are reachable on 1236 with no nginx in front.
- `TRUST_REMOTE_CODE` defaults to `false`: Muse Glimmer loads through vLLM's built-in architecture registry and its NVFP4 weights are consumed natively via `modelopt_mixed`, so no remote-code surface is exposed at load. Set `TRUST_REMOTE_CODE=true` only if the checkpoint starts failing with a custom-code / `auto_map` load error; with `true` the flag becomes a supply-chain trust in the Hugging Face repo, not a runtime API surface.

## Notes

- **vLLM image:** the deployment builds on `vllm/vllm-openai:nightly` -- the only deliberate exception to the other stacks' pinned release tags. The 1.5 checkpoint requires upstream [PR #75696](https://github.com/vllm-project/vllm/pull/75696) (vision config handling in `muse_glimmer.py` and `to=commentary` channel support in both parsers); it merged to `main` on 2026-12-21 but no release tag contains it yet (v0.36.0 predates the merge). Pin a release tag as soon as one includes #75696, then re-test. Trade-off accepted: nightly is a moving target, so the build is not reproducible by tag alone.
- **`MAX_MODEL_LEN`:** the `.env` and the `.env.example` both ship `MAX_MODEL_LEN=auto` (the example keeps `131072` as a commented reference); the effective context is whatever fits the KV pool budget at boot -- confirm the resolved value in the boot log.
- **`--generation-config auto`:** if the image rejects the flag on startup, remove the `GENERATION_CONFIG` block from `entrypoint.sh` and rebuild -- sampling then comes from the request payloads. Do **not** run the model greedy either way.
- **Coexistence with the Qwen deployment:** the two stacks run side by side -- separate compose project names, containers (`vllm-museglimmer-server` vs `vllm-qwen-server`), host ports (`1236` vs `1235`), HF cache and API-key volumes.
- **Speculative decoding (DFlash):** off by default -- the 5.1 GB draft head (`meta-models/Muse-Glimmer-1.5-30B-assistant`, 15 tokens/step) OOMs on a single RTX 5090 (~400 MiB headroom). On a 2x setup with `TP_SIZE=2` the recipe measured ~240 tok/s decode (~3.5x). Enable via `ENABLE_SPEC_DECODING=true` only in that configuration.
- **Per-request spec-decode metrics:** `PER_REQUEST_SPEC_DECODE_METRICS` (default `none`) controls the experimental `metrics.speculative_decoding` response field: `summary` adds mean acceptance length, draft acceptance rate and a step-by-draft-length histogram; `detailed` additionally records the ordered per-step accepted/proposed arrays. Reported only for single-sequence requests (`n=1`); independent of `DISABLE_LOG_STATS`. vLLM refuses to start if set to a non-`none` value while speculative decoding is disabled -- DFlash is off by default in this stack, so the variable must stay `none` unless spec decoding is enabled.
- **VRAM:** with `GPU_MEMORY_UTILIZATION=0.92` on 32 GB, consumption is ~28.8 GB (recipe, model + full 128K KV pool at ~179,647 tokens).
- **HuggingFace Cache:** the cache is mounted at `/root/.cache/huggingface` and persists across container restarts.
- **Port:** the API is exposed on host port `1236` (mapped from internal port 8000), bound to `0.0.0.0` by default -- reachable from the LAN, not only localhost. It is Bearer-authenticated, but prefer the TLS proxy for non-local access.
- **Reverse Proxy:** two modes via overlay:
  - **Direct** (default): `docker compose up -d` -> API on port `1236` (HTTP, LAN-reachable, Bearer-authenticated)
  - **Proxy**: `docker compose -f docker-compose.yml -f docker-compose.proxy.yml up -d` -> API on `https://<domain>` (HTTPS, remote)
  - The proxy overlay adds 3 containers: `muse-docker-gen`, `muse-nginx`, `muse-acme`. Nginx generates a self-signed placeholder on first boot and symlinks to the Let's Encrypt cert once issued. The domain (`LETSENCRYPT_DOMAIN`) is resolved from `.env` at runtime -- never hardcoded in config files.
  - **Known limitation:** the overlay's `ports: []` does NOT remove the base file's `1236:8000` publish (Compose merges lists; an empty list is a no-op). Port `1236` stays published on the host even in proxy mode -- LAN hosts can reach vLLM directly, bypassing the nginx allowlist (see Security posture).
- **DuckDNS:** register at [duckdns.org](https://www.duckdns.org), create a subdomain, and ensure it resolves to your public IP. Ports 80 and 443 must be forwarded from your router to the Docker host for Let's Encrypt validation. Set `LETSENCRYPT_DOMAIN` in `.env` to your DuckDNS subdomain.
- **Let's Encrypt:** no separate registration required. The `muse-acme` container handles certificate issuance and renewal automatically. Provide `LETSENCRYPT_EMAIL` in `.env` for renewal notifications.

## Useful Commands

```bash
# Start (direct mode -- HTTP on port 1236, bound to 0.0.0.0)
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
