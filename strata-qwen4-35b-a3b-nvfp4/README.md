# Strata — Qwen4-35B-A3B (Strata Ultra) on Docker

Docker stack that serves **Qwen4-35B-A3B** via **Strata LLM** on a single
**RTX 5090**: a base `docker-compose.yml`, an optional
`docker-compose.proxy.yml` overlay (nginx + HTTPS + Let's Encrypt), and all
configuration in environment variables (`.env`), mapped onto `strata launch`
flags by the image's entrypoint. Base image: `ghcr.io/niko1221/strata:0.2.47-cuda13`
(engine 0.1.97).

## The model

- **Qwen4-35B-A3B** is a Mixture-of-Experts with **35B total / 3B active**
  parameters per token. This stack serves the **Strata Ultra** `.strata` pack
  (~28 GB, built for 32 GiB cards), downloaded automatically on first boot
  (plus PLE, MTP and vision sidecars).
- **Why it fits one 5090 (32 GB):** the Ultra pack runs on the main engine
  with experts resident in VRAM (those that do not fit spill to host RAM on
  the CPU pool) and an int8 KV cache. `LOOP=off` (the upstream default): the
  looped transformer stays off, so the main route's batch slots
  (`PARALLEL`) work.
- **Speculative decoding** is on via `DRAFTING=auto`, which uses a drafter
  already in `/data` and never downloads one at start.
- **Vision** is on via `VISION=on`: the model accepts image inputs (a
  ~0.9 GB picture-reader file is downloaded with the model on first boot).

## Requirements

1. Docker + Compose + the **NVIDIA Container Toolkit** on the host.
2. ~40 GB of disk for the model and sidecars and ~36 GB of free host RAM
   headroom (spill pool + KV).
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

   **The first start downloads the Ultra pack (~28 GB) and sidecars and
   runs a one-time per-card tune**, so it takes a while: minutes on a fast
   link, ~40+ minutes otherwise. The container stays `starting` (not
   `unhealthy`) for the whole window — `start_period: 7200s` in the
   healthcheck covers it. A restart with the model already downloaded
   returns to healthy within a few minutes. After a Strata/engine bump,
   set `RETUNE=1` once so the tune is re-measured for the new engine.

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
| `MODEL`   | `Ultra`         | `.strata` build (Compact / Balanced / Ultra) or a GGUF quant (e.g. `UD-Q4_K_XL`) |
| `ALLOW_DOWNLOAD` | `1` | download the pack into `/data` on first boot; also keeps the start going if an older volume layout is left unread |
| `LOOP`    | `off`           | looped transformer (2-step recurrent pass, Qwen4-35B-A3B only). Off by default upstream; `off` also clears an earlier `on` from the saved preset. `on` trades speed for quality and forces `PARALLEL=1` |
| `DRAFTING`| `auto`          | drafter: `auto` (already in `/data`, never downloads), `mtp`, `dflash2`, or `off` |
| `KV`      | `int8`          | KV cache dtype (low VRAM); also `q4_0`, `k8v4`, `fp16` |
| `VISION`  | `on`            | image inputs (`off` = text-only; also `gpu` / `cpu`) |
| `VISION_TOKENS` | `1024`    | max image tokens per picture (reader default) |
| `TUNE`    | `quick`         | one-time per-card tune |
| `RETUNE`  | *(empty)*       | `1` re-measures the tune (set once after a Strata/engine bump) |
| `DRAFT_VOCAB` | *(empty)*    | draft vocab: `cjk` \| `en` \| `cyrillic` \| `fr` \| `latin` |
| `CONTEXT` | *(empty)*       | context window, e.g. `32k`, `128k` (unset = largest that fits) |
| `PARALLEL`| `4`             | concurrent streams (main route `--batch N`, 1–8). Unset = fit-to-card (up to 8 at 32K on a 32 GiB card). `LOOP=on` forces 1 |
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
| `strata-qwen4-35b-a3b-nvfp4_strata-data` → `/data` | Ultra pack (~28 GB) + PLE/MTP/vision sidecars under `/data/Strata-data`, Strata state, per-card tuning |
| `strata-qwen4-35b-a3b-nvfp4_strata-keys` → `/keys` | API key file (`/root/.strata-key/.api_key`) |

The 0.2.47 entrypoint moves model files from the older image layout
(`/data/models`, `/data/packs`, `/data/mtp`) into `/data/Strata-data`
automatically (a rename inside the volume, no re-download) and drops saved
run settings that name engine folders the new image does not have.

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

- **`PARALLEL` on the main route.** `.strata` builds run on the main engine
  (since 0.2.32/0.2.34; `strata-q4-lite` is gone) and support `--batch N`
  slots, 1–8. Unset `PARALLEL` for fit-to-card (the rule gives up to 8 at
  32K context on a 32 GiB card); this stack starts at `PARALLEL=4` as a
  measured-safe point. `LOOP=on` forces one request at a time regardless.
  Raise only after an A/B benchmark — per-chat decode drops as slots grow.
  (The old GGUF path never got slots: `parallel_for` returns 1 for GGUF
  builds.)
- **Ports:** `1240` (host) → `8080` (container). With the proxy overlay
  nginx also listens on 443 and proxies to the same container, so the
  local `1240` entry keeps working alongside the public HTTPS one.
- **Clean stop:** `stop_grace_period: 2m` lets the MoE drain its KV before
  the container exits (`SIGTERM` → `strata launch --stop`).

## Updating

To move to a newer Strata release, change the tag in `ARG BASE_IMAGE` in
the `Dockerfile`, then:

```bash
docker compose up -d --build
```

Set `RETUNE=1` once after the bump so the per-card tune is re-measured for
the new engine (the tuned preset is reused otherwise). The entrypoint
drops saved run settings that name engine folders the new image lacks;
model files are kept. To go back to the previous checkpoint, restore
`MODEL=UD-Q4_K_XL` / `LOOP=on` / `PARALLEL=1` in `.env` — the GGUF files
stay in the volume if the image's legacy-layout move did not consume
them; otherwise `ALLOW_DOWNLOAD=1` re-downloads them.