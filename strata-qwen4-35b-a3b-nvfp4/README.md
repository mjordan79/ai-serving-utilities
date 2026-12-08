# Strata — Qwen4-35B-A3B (GGUF) on Docker

Docker stack that serves **Qwen4-35B-A3B** via **Strata LLM** on a single
**RTX 5090**: a base `docker-compose.yml`, an optional
`docker-compose.proxy.yml` overlay (nginx + HTTPS + Let's Encrypt), and all
configuration in environment variables (`.env`), mapped onto `strata launch`
flags by the image's entrypoint.

## The model

- **Qwen4-35B-A3B** is a Mixture-of-Experts with **35B total / 3B active**
  parameters per token. This stack serves the **Unsloth `UD-Q4_K_XL`** GGUF
  (~36 GB), downloaded automatically on first boot.
- **Why it fits one 5090 (32 GB):** only the active trunk (~3B) and a small
  int8 KV cache live in VRAM, while the expert arena stays in system RAM
  behind Strata's *looped transformer* (`LOOP=on`). Expect high host-RAM
  usage by design.
- **Speculative decoding** is on via `DRAFTING=auto`, which enables the MTP
  draft layer for this model.
- **Vision** is on via `VISION=on`: the model accepts image inputs (a
  ~0.9 GB picture-reader file is downloaded with the model on first boot).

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
   cd strata-qwen4-35b-a3b-nvfp4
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
   docker compose logs -f strata
   ```

   With HTTPS (the full layout):

   ```bash
   docker compose -f docker-compose.yml -f docker-compose.proxy.yml up -d --build
   ```

   `--build` builds the thin image on top of the official Strata base; it
   is needed on the first start and whenever you change the base image tag.

   **The first start downloads the model (~36 GB) and runs a one-time
   per-card tune**, so it takes a while: minutes on a fast link, ~40+
   minutes otherwise. The container stays `starting` (not `unhealthy`) for
   the whole window — `start_period: 7200s` in the healthcheck covers it.
   A restart with the model already downloaded returns to healthy within a
   few minutes.

## Using the API

The API is OpenAI-compatible. Without the proxy it is served on
`http://localhost:1240/v1/*`; with the proxy on `https://<domain>/v1/*`.
All requests need the `API_KEY` from your `.env`.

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

The container is *healthy* only once the server answers `/v1/models` with
the model loaded; use `docker compose ps` to follow the first-boot
progress.

## Parameters

Every parameter is an environment variable in `.env`. A variable left
**unset or empty** is not passed to the container and Strata applies its
own default. The main ones:

| Variable | Default | Meaning |
|----------|---------|---------|
| `FAMILY`  | `qwen4-35b-a3b` | model family |
| `MODEL`   | `UD-Q4_K_XL`    | GGUF quantization (Unsloth) |
| `ALLOW_DOWNLOAD` | `1` | download the GGUF into `/data` on first boot |
| `LOOP`    | `on`            | looped transformer (experts in host RAM) |
| `DRAFTING`| `auto`          | MTP draft layer (speculative decoding) |
| `KV`      | `int8`          | KV cache dtype (low VRAM) |
| `VISION`  | `on`            | image inputs (`off` = text-only; also `gpu` / `cpu`) |
| `TUNE`    | `quick`         | one-time per-card tune |
| `DRAFT_VOCAB` | *(empty)*    | draft vocab size override for MTP drafting |
| `CONTEXT` | *(empty)*       | context window in tokens, e.g. `32768` |
| `PARALLEL`| `1`             | concurrent streams — **keep at 1** while `LOOP=on` (see notes below) |
| `MODEL_PATH` | *(empty)*    | use pre-fetched model files instead of downloading |
| `GPU`     | *(empty)*       | which GPU to use |
| `API_KEY` | *(empty)*       | fixed API key (16+ chars); empty = reuse the key on the `strata-keys` volume, or let Strata generate one on first boot |
| `HF_TOKEN`| *(empty)*       | HuggingFace token for the downloader (only needed for gated repos) |
| `PORT_HOST`| `1240`         | host port of the API |
| `LETSENCRYPT_DOMAIN` / `LETSENCRYPT_EMAIL` | *(empty)* | required only for the HTTPS proxy overlay |

## Data & state

Two dedicated Docker volumes hold everything persistent:

| Volume | Contents |
|--------|----------|
| `strata-qwen4-35b-a3b-nvfp4_strata-data` → `/data` | GGUF model (~36 GB), Strata state, per-card tuning |
| `strata-qwen4-35b-a3b-nvfp4_strata-keys` → `/keys` | API key file (`/root/.strata-key/.api_key`) |

The proxy overlay additionally creates `nginx-certs`, `nginx-html` and
`acme-data` for TLS.

### API key lifecycle

The thin image's `entrypoint.sh` wrapper handles the key before handing
over to the official entrypoint:

- `API_KEY` set in `.env` → mirrored to `/root/.strata-key/.api_key`
  (umask 077) and used as THE key clients send.
- `API_KEY` empty, key already on the volume → reused.
- `API_KEY` empty, volume empty → Strata generates one on first boot and
  it is saved to the same file on a clean stop, so it survives restarts.

To rotate the key, set a new `API_KEY` in `.env` and restart the stack.

### Tuning

The per-card tuning produced on first boot lives in a preset inside the
`strata-data` volume (`/data/state`) and is reused on subsequent boots.

## Notes & known constraints

- **`PARALLEL=1` is required while `LOOP=on`.** Strata 0.2.28's VRAM-based
  auto-fit stores `parallel=4` for this GGUF build, and engine 0.1.76
  rejects `--batch > 0` when the loop-adapter is active (crash-loop at
  startup). The `.env` default passes `PARALLEL=1` explicitly, which
  overrides the auto-fit. If a future Strata/engine release supports
  batch>0 with the loop-adapter, it can be raised and verified.
- **Ports:** `1240` (host) → `8080` (container). With the proxy overlay
  nginx also listens on 443 and proxies to the same container, so the
  local `1240` entry keeps working alongside the public HTTPS one.
- **Clean stop:** `stop_grace_period: 2m` lets the MoE drain its KV before
  the container exits (`SIGTERM` → `strata launch --stop`).
- **Concurrency caveat:** with `PARALLEL=1` the server handles one request
  at a time; queue clients accordingly (the benchmark suite runs the same
  regime).

## Updating

To move to a newer Strata release, change the tag in `ARG BASE_IMAGE` in
the `Dockerfile` (the Qwen4 engine requires Strata >= 0.2.26), then:

```bash
docker compose up -d --build
```

If the new engine invalidates the tuning, delete the tune preset in the
`strata-data` volume (or drop and recreate the volume — it also holds the
downloaded GGUF) so the stack re-tunes on the next boot.