# Basalt — Muse Glimmer 1.5 30B (NVFP4) on Docker

Docker stack that serves **Meta Muse Glimmer 1.5 30B** via **Basalt LLM**
(the Blackwell-optimized fork of Strata) on a single **RTX 5090**: a base
`docker-compose.yml`, an optional `docker-compose.proxy.yml` overlay
(nginx + HTTPS + Let's Encrypt), and all configuration in environment
variables (`.env`), mapped onto `basalt serve` flags and a rendered
config JSON by the image's entrypoint.

Requires **Basalt ≥ 0.10.0** — the release that added the `museglimmer`
architecture. This stack pins **0.10.0**; the sibling
`basalt-qwen4-35b-a3b-nvfp4/` stack stays on its own (older) version.

## The model

- **Muse Glimmer 1.5 30B** (Meta, Apache-2.0) is a **dense** 52-layer
  transformer: text, images and video, with Meta's **DFlash 2** drafter.
  This stack serves the **NVFP4 pack** (~18 GiB), downloaded automatically
  on first boot.
- **Why it fits one 5090 (32 GB):** the weights live in VRAM at ~14.6 GiB
  (every tensor reads the release's NVFP4 codes as stored, the vision
  tower included). The KV cache then grows with your context setting —
  `KV=int8` (recommended) is 272 bytes per position per layer, `KV=nvfp4`
  (Meta's recipe, global layers only) 144 bytes, `fp16` 512.
- **Speculative decoding** is on via the pack's built-in **DFlash 2**
  drafter (the default; the engine drafts 16 tokens per pass, `DRAFT_SPEC`
  overrides, `0` = drafting off).
- **Vision** is on via `VISION=dynamic` (the only vision mode for this
  model): the model accepts image *and video* inputs; the vision tower is
  inside the pack and streams from page-locked RAM while a request is
  encoded, holding no VRAM between requests.
- **Tool calling** and reasoning-effort levels are supported (the model
  addresses its replies: answer / reasoning / commentary / tool calls).

## Requirements

1. Docker + Compose + the **NVIDIA Container Toolkit** on the host.
2. ~20 GB of disk for the model.
3. `PORT_HOST` (default `1242`) free on the host.
4. Only for HTTPS: an Internet-reachable machine with a public DNS name
   (e.g. DuckDNS) pointing at its IP.

## Setup

1. **Configure the environment**

   ```bash
   cd basalt-muse-glimmer-1.5-30b-nvfp4
   cp .env.example .env
   ```

   Then edit `.env`: set `API_KEY` (a long random string, e.g.
   `openssl rand -hex 24` — or leave it empty and the entrypoint generates
   one on first boot), and for HTTPS
   `LETSENCRYPT_DOMAIN` / `LETSENCRYPT_EMAIL`. All model and behaviour
   parameters have working defaults; see [Parameters](#parameters).

2. **Start**

   Without HTTPS (local API only):

   ```bash
   docker compose up -d --build
   docker compose logs -f basalt
   ```

   With HTTPS (the full layout):

   ```bash
   docker compose -f docker-compose.yml -f docker-compose.proxy.yml up -d --build
   ```

   `--build` builds the image from the pinned Basalt release archive; it
   is needed on the first start and whenever you change the base image tag.

   **The first start downloads the model (~18 GiB) and runs a one-time
   per-card tune**, so it takes a while: minutes on a fast link, ~40+
   minutes otherwise. The container stays `starting` (not `unhealthy`) for
   the whole window — `start_period: 7200s` in the healthcheck covers it.
   A restart with the model already downloaded returns to healthy within a
   few minutes.

Note on the healthcheck: Basalt answers `/health` with HTTP 200 even while
the model is still loading (`"loaded": false`). The compose healthcheck
therefore requires `"loaded": true` in the body, not just a 200 —
"healthy" always means "model loaded".

## Switching with the Qwen4 Basalt stack

The two Basalt stacks (this one and `basalt-qwen4-35b-a3b-nvfp4/`) are
fully independent: separate projects, containers, images, **and data
volumes**. Both model packs live on disk side by side, so switching is
just start/stop — **nothing is ever re-downloaded** after the first boot
of each stack.

```bash
# ── From Qwen4 to Muse Glimmer ───────────────────────────────────────────
# 1. (first time only) build the new 0.10.0 image
cd C:\DevOps\ai-serving-utilities\basalt-muse-glimmer-1.5-30b-nvfp4
docker compose build          # first start: downloads the ~18 GiB pack + per-card tune

# 2. stop the proxy that holds :80/:443 (ONLY if you use the HTTPS proxies;
#    without proxies, ports 1240/1242 are independent and both stacks can
#    run at the same time — but NOT at the same time on one GPU if you need
#    the full VRAM budget)
cd ..\vllm-muse-glimmer-30b-nvfp4
docker compose -f docker-compose.yml -f docker-compose.proxy.yml stop nginx docker-gen acme
#    (same for the basalt-qwen4 proxy if you want qwen4.duckdns.org back)

# 3. start Muse Glimmer
cd ..\basalt-muse-glimmer-1.5-30b-nvfp4
docker compose up -d          # or with the proxy overlay:
#    docker compose -f docker-compose.yml -f docker-compose.proxy.yml up -d
#    → API on https://museglimmer.duckdns.org/v1/*   (local: http://localhost:1242)

# ── Back to Qwen4 ──────────────────────────────────────────────────────────
# in the muse stack:
docker compose stop basalt
# and start the proxy you want (qwen4.duckdns.org or its own stack):
cd ..\basalt-qwen4-35b-a3b-nvfp4 && docker compose -f docker-compose.yml -f docker-compose.proxy.yml up -d
```

## Using the API

The API is OpenAI-compatible. Without the proxy it is served on
`http://localhost:1242/v1/*`; with the proxy on
`https://museglimmer.duckdns.org/v1/*`. All requests need the `API_KEY`
from your `.env`.

```bash
# list models
curl -s http://localhost:1242/v1/models \
  -H "Authorization: Bearer $(grep '^API_KEY=' .env | cut -d= -f2)"

# chat
curl -s http://localhost:1242/v1/chat/completions \
  -H "Authorization: Bearer $(grep '^API_KEY=' .env | cut -d= -f2)" \
  -H "Content-Type: application/json" \
  -d '{"model":"Muse-Glimmer-1.5-30B-NVFP4","messages":[{"role":"user","content":"Hello"}]}'
```

> Check the exact model name with `/v1/models` (the pack's reported name
> is what the client must send); it can be pinned via the `alias` field
> of the config if the pack's default ever changes.

The container is *healthy* only once the model reports `"loaded": true` on
`/health`; use `docker compose ps` to follow the first-boot progress.

## Basalt web UI (local only)

Basalt ships its own web UI (chat, model state, diagnostics). It is
exposed **only on the local loopback binding**, never on the public
proxy:

```
http://localhost:1243
```

The binding is `127.0.0.1:${UI_PORT:-1243}:8080` in `docker-compose.yml`
— loopback-only, so the UI is not reachable from the Internet. The public
proxy (nginx on :443) serves only `/v1/*` and `/health`; the dead-end app
(the repo's placeholder page) remains on `/` in remote, as in the other
stacks.

## Parameters

Every parameter is an environment variable in `.env`. A variable left
**unset or empty** is not passed to the container and Basalt applies its
own default. The main ones:

| Variable | Default | Meaning |
|----------|---------|---------|
| `ALLOW_DOWNLOAD` | `1` | download the NVFP4 pack into `/data/models` on first boot |
| `MODEL_PATH` | *(empty)* | use a pre-fetched pack directory instead of downloading |
| `CONTEXT` | *(empty)* | context window in tokens, up to `1048576` (Basalt default: 8192) |
| `KV` | *(empty)* | KV cache: `fp16` (default), `int8` (low VRAM, recommended), `fp8`, or `nvfp4` (Meta's recipe — smallest) |
| `VISION` | `dynamic` | image + video inputs (the only vision mode for this model) |
| `PARALLEL` | *(empty)* | concurrent streams — Basalt supports up to 64; keep low for comparability with the other stacks |
| `DRAFTER` | *(empty)* | `dflash2` (the pack's Meta drafter, default) — empty = Basalt's default |
| `DRAFT_SPEC` | *(empty)* | speculative tokens per step (default 16 with the DFlash 2 drafter); `0` = drafting off |
| `GPU` | *(empty)* | which GPU(s), as `nvidia-smi` numbers them: `"0"`, `"0,1"` or `"all"` — **default: GPU 0 alone**, not all visible |
| `API_KEY` | *(empty)* | fixed API key (16+ chars); empty = reuse the key on the `basalt-keys` volume, or the entrypoint generates one on first boot (Basalt itself never generates a key) |
| `HF_TOKEN`| *(empty)* | HuggingFace token for the downloader (only needed for gated repos) |
| `PORT_HOST`| `1242` | host port of the API |
| `UI_PORT` | `1243` | host port of the Basalt web UI (bound to `127.0.0.1` only) |
| `LETSENCRYPT_DOMAIN` / `LETSENCRYPT_EMAIL` | *(empty)* | required only for the HTTPS proxy overlay |

## Data & state

Two dedicated Docker volumes hold everything persistent:

| Volume | Contents |
|--------|----------|
| `basalt-muse-glimmer-1.5-30b-nvfp4_basalt-data` → `/data` | NVFP4 pack (~18 GiB), Basalt state, per-card tuning |
| `basalt-muse-glimmer-1.5-30b-nvfp4_basalt-keys` → `/root/.basalt-key` | API key file (`/root/.basalt-key/.api_key`) |

The proxy overlay additionally creates `nginx-certs`, `nginx-html` and
`acme-data` for TLS.

### API key lifecycle

The image's `entrypoint.sh` wrapper handles the key before handing over to
the Basalt server:

- `API_KEY` set in `.env` → mirrored to `/root/.basalt-key/.api_key`
  (umask 077) and used as THE key clients send. The path follows the same
  `/root/.<engine>-key/.api_key` convention as the vLLM/SGLang/Strata
  stacks (benchmark `recover_api_key` reads the same paths).
- `API_KEY` empty, key already on the volume → reused.
- `API_KEY` empty, volume empty → the entrypoint **generates** one on first
  boot and saves it to the same file, so it survives restarts. Basalt never
  generates a key itself: with an empty or missing key file it exits(2).

To rotate the key, set a new `API_KEY` in `.env` and restart the stack.
This stack's key is **separate from the Qwen4 stack's key** — each stack
has its own `basalt-keys` volume.

### Tuning

The per-card tuning produced on first boot lives in a preset inside the
`basalt-data` volume (`/data/state`) and is reused on subsequent boots.

## Notes & known constraints

- **Proxy exclusivity:** the HTTPS proxy overlays of this stack, the
  `basalt-qwen4` stack and the `vllm-muse-glimmer` stack all want :80/:443
  and this stack's overlay **reuses `museglimmer.duckdns.org`** (the vllm
  stack's DuckDNS name) on purpose. Only **one** proxy may run at a time
  on this machine: stop the other one's proxy (nginx / docker-gen / acme)
  before starting this one, and vice versa. The vllm-muse stack itself
  (container + volumes) is left untouched by this stack.
- **Concurrency:** `PARALLEL` up to 64; the running slots decode together
  in batch windows. Keep it low for comparability with the other stacks.
- **Ports:** `1242` (host) → `8080` (container) for the API;
  `1243` (host, `127.0.0.1` only) → `8080` (container) for the Basalt web
  UI. With the proxy overlay nginx also listens on 443 and proxies to the
  same container, so the local `1242` entry keeps working alongside the
  public HTTPS one. The UI binding is loopback-only and is never dropped
  by the proxy overlay.
- **Clean stop:** `stop_grace_period: 2m` lets the engine drain its KV
  before the container exits (`SIGTERM` → Basalt's own handler, the same
  path as Ctrl+C: it sends QUIT to the engine, so the child is never
  orphaned).

## Updating

To move to a newer Basalt release, change the tag in `ARG BASALT_VERSION`
in the `Dockerfile` (and the matching `BASALT_ARCHIVE_SHA256` from the
release page), then:

```bash
docker compose up -d --build
```

If the new engine invalidates the tuning, delete the tune preset in the
`basalt-data` volume (or drop and recreate the volume — it also holds the
downloaded pack) so the stack re-tunes on the next boot.