# Basalt — Qwen4-35B-A3B (NVFP4) on Docker

Docker stack that serves **Qwen4-35B-A3B** via **Basalt LLM** (the
Blackwell-optimized fork of Strata) on a single **RTX 5090**: a base
`docker-compose.yml`, an optional `docker-compose.proxy.yml` overlay
(nginx + HTTPS + Let's Encrypt), and all configuration in environment
variables (`.env`), mapped onto `basalt serve` flags and a rendered
config JSON by the image's entrypoint.

## The model

- **Qwen4-35B-A3B** is a Mixture-of-Experts with **35B total / 3B active**
  parameters per token. This stack serves the **NVFP4 pack** (~32 GiB),
  downloaded automatically on first boot.
- **Why it fits one 5090 (32 GB):** only the active trunk (~3B) and a small
  int8 KV cache live in VRAM, while the expert arena stays in system RAM
  behind Basalt's expert cache. Expect high host-RAM usage by design.
- **Speculative decoding** is on via the pack's built-in **DFlash 2** drafter
  (the default; `--drafter mtp` switches to the MTP drafter).
- **Vision** is on via `VISION=dynamic`: the model accepts image inputs
  (the vision tower is inside the pack, downloaded with the model on first
  boot).

## Requirements

1. Docker + Compose + the **NVIDIA Container Toolkit** on the host.
2. ~40 GB of disk for the model and ~36 GB of free host RAM headroom
   (expert arena + KV).
3. `PORT_HOST` (default `1240`) free on the host.
4. Only for HTTPS: an Internet-reachable machine with a public DNS name
   (e.g. DuckDNS) pointing at its IP.

## Setup

1. **Configure the environment**

   ```bash
   cd basalt-qwen4-35b-a3b-nvfp4
   cp .env.example .env
   ```

   Then edit `.env`: set `API_KEY` (a long random string, e.g.
   `openssl rand -hex 24`), and for HTTPS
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

   **The first start downloads the model (~32 GiB) and runs a one-time
   per-card tune**, so it takes a while: minutes on a fast link, ~40+
   minutes otherwise. The container stays `starting` (not `unhealthy`) for
   the whole window — `start_period: 7200s` in the healthcheck covers it.
   A restart with the model already downloaded returns to healthy within a
   few minutes.

Note on the healthcheck: Basalt v0.12.0 answers `/health` with HTTP 200 even
while the model is still loading (`"loaded": false`). The compose
healthcheck therefore requires `"loaded": true` in the body, not just a
200 — "healthy" always means "model loaded".

## Using the API

The API is OpenAI-compatible. Without the proxy it is served on
`http://localhost:1240/v1/*`; with the proxy on
`https://<domain>/v1/*`. All requests need the `API_KEY` from your `.env`.

```bash
# list models
curl -s http://localhost:1240/v1/models \
  -H "Authorization: Bearer $(grep '^API_KEY=' .env | cut -d= -f2)"

# chat
curl -s http://localhost:1240/v1/chat/completions \
  -H "Authorization: Bearer $(grep '^API_KEY=' .env | cut -d= -f2)" \
  -H "Content-Type: application/json" \
  -d '{"model":"qwen4-35b-a3b","messages":[{"role":"user","content":"Hello"}]}'
```

The container is *healthy* only once the model reports `"loaded": true` on
`/health`; use `docker compose ps` to follow the first-boot progress.

## Basalt web UI (local only)

Basalt ships its own web UI (chat, model state, diagnostics). It is
exposed **only on the local loopback binding**, never on the public
proxy:

```
http://localhost:1241
```

The binding is `127.0.0.1:${UI_PORT:-1241}:8080` in `docker-compose.yml`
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
| `CONTEXT` | *(empty)* | context window in tokens, e.g. `262144` (Basalt default: 8192) |
| `KV` | `int8` | KV cache dtype (low VRAM; recommended for RTX 5090) |
| `VISION` | `dynamic` | image inputs (`off` = text-only; `dynamic` = the model reads images) |
| `PLE_IO` | `direct` | n-gram table I/O: `direct` (SSD, default) or `ram` (lock in RAM) |
| `PARALLEL` | `1` | concurrent streams — keep at 1 for comparability with the strata stack; Basalt supports up to 64 |
| `DRAFTER` | *(empty)* | `dflash2` (default) or `mtp`; empty = Basalt's default |
| `DRAFT_SPEC` | *(empty)* | speculative tokens per step (default: 8); `0` = drafting off |
| `GPU` | *(empty)* | which GPU(s), as `nvidia-smi` numbers them: `"0"`, `"0,1"` or `"all"` — **default: GPU 0 alone**, not all visible |
| `API_KEY` | *(empty)* | fixed API key (16+ chars); empty = reuse the key on the `basalt-keys` volume, or the entrypoint generates one on first boot (Basalt itself never generates a key) |
| `HF_TOKEN`| *(empty)* | HuggingFace token for the downloader (only needed for gated repos) |
| `PORT_HOST`| `1240` | host port of the API |
| `UI_PORT` | `1241` | host port of the Basalt web UI (bound to `127.0.0.1` only) |
| `LETSENCRYPT_DOMAIN` / `LETSENCRYPT_EMAIL` | *(empty)* | required only for the HTTPS proxy overlay |

## Data & state

Two dedicated Docker volumes hold everything persistent:

| Volume | Contents |
|--------|----------|
| `basalt-qwen4-35b-a3b-nvfp4_basalt-data` → `/data` | NVFP4 pack (~32 GiB), Basalt state, per-card tuning |
| `basalt-qwen4-35b-a3b-nvfp4_basalt-keys` → `/root/.basalt-key` | API key file (`/root/.basalt-key/.api_key`) |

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

### Tuning

The per-card tuning produced on first boot lives in a preset inside the
`basalt-data` volume (`/data/state`) and is reused on subsequent boots.

## Notes & known constraints

- **`PARALLEL=1` is recommended** for comparability with the strata stack
  (one request at a time). Basalt supports up to 64 concurrent slots
  (`--max-running N`); raise `PARALLEL` only if you need it and have
  verified the memory budget.
- **Ports:** `1240` (host) → `8080` (container) for the API;
  `1241` (host, `127.0.0.1` only) → `8080` (container) for the Basalt web
  UI. With the proxy overlay nginx also listens on 443 and proxies to the
  same container, so the local `1240` entry keeps working alongside the
  public HTTPS one. The UI binding is loopback-only and is never dropped
  by the proxy overlay.
- **Clean stop:** `stop_grace_period: 2m` lets the MoE drain its KV before
  the container exits (`SIGTERM` → Basalt's own handler, the same path as
  Ctrl+C: it sends QUIT to the engine, so the child is never orphaned).
- **Concurrency caveat:** with `PARALLEL=1` the server handles one request
  at a time; queue clients accordingly.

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
