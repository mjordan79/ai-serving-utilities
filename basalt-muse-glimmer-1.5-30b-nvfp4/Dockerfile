# syntax=docker/dockerfile:1
# ============================================================
#  Basalt — Muse Glimmer 1.5 30B (NVFP4) — image build from release archive
#
#  Basalt is the Blackwell-optimized fork of Strata (jesdga95/basalt).
#  This image builds the engine from the pinned release archive:
#  downloads the tagged tar.gz, verifies its sha256, installs the
#  Python venv, and wires the OpenAI-compatible server behind our
#  entrypoint wrapper (API key sync + config JSON rendering).
#
#  Muse Glimmer 1.5 support requires Basalt >= 0.10.0 (the release
#  that added the museglimmer architecture). The NVFP4 pack is NOT
#  baked into the image — it lives on /data (mounted volume). Set
#  ALLOW_DOWNLOAD=1 in .env to fetch it on first boot (the venv's
#  huggingface_hub `hf` CLI does the download), or set MODEL_PATH to
#  point at a pre-fetched pack instead.
#
#  To track a newer Basalt release, bump BASALT_VERSION and
#  BASALT_ARCHIVE_SHA256 (from the release page), then:
#    docker compose up -d --build
# ============================================================

# --- Pinned versions ---------------------------------------------------------
ARG BASALT_VERSION=0.12.0
ARG BASALT_ARCHIVE_SHA256=c8366c300cf896b3bf5221b9a15a52dae27735c1429af51ae7b4712e5f948244
ARG CUDA_TAG=13.4.3

# --- Stage 1: builder ---------------------------------------------------------
FROM nvidia/cuda:${CUDA_TAG}-devel-ubuntu24.04 AS builder

ARG BASALT_VERSION
ARG BASALT_ARCHIVE_SHA256

# Build tools
RUN apt-get update && apt-get install -y --no-install-recommends \
        ca-certificates \
        curl \
        cmake \
        ninja-build \
        git \
        python3 \
        python3-venv \
        python3-pip \
        build-essential \
    && rm -rf /var/lib/apt/lists/*

WORKDIR /opt/basalt

# Download and verify the release archive.
RUN set -eux; \
    ARCHIVE="basalt-v${BASALT_VERSION}-linux-x64.tar.gz"; \
    URL="https://github.com/jesdga95/basalt/releases/download/v${BASALT_VERSION}/${ARCHIVE}"; \
    curl -fsSL -o "${ARCHIVE}" "${URL}"; \
    echo "${BASALT_ARCHIVE_SHA256}  ${ARCHIVE}" | sha256sum -c -; \
    tar xzf "${ARCHIVE}" --strip-components=1; \
    rm -f "${ARCHIVE}"

# Create the Python venv and install the server dependencies from the
# release's pyproject.toml (0.10.0 dropped requirements.txt in favour of
# uv.lock/pyproject; 0.12.0 keeps the same layout). The project is NOT a
# package (`[tool.uv] package = false`) — `pip install .` has nothing to
# build; extract its
# `[project].dependencies` instead. huggingface_hub is not a Basalt
# dependency, but the entrypoint's optional first-boot download
# (ALLOW_DOWNLOAD=1) uses the venv's `hf` CLI.
RUN python3 -m venv .venv \
    && .venv/bin/pip install --no-cache-dir --upgrade pip \
    && DEPS=$(python3 -c "import tomllib; print(' '.join(tomllib.load(open('pyproject.toml','rb'))['project']['dependencies']))") \
    && .venv/bin/pip install --no-cache-dir $DEPS \
    && .venv/bin/pip install --no-cache-dir huggingface_hub

# --- Stage 2: runtime ---------------------------------------------------------
FROM nvidia/cuda:${CUDA_TAG}-runtime-ubuntu24.04

ARG CUDA_TAG

# Runtime dependencies: Python (for the venv), FFmpeg libs (video input),
# curl (healthcheck), CA certs.
RUN apt-get update && apt-get install -y --no-install-recommends \
        ca-certificates \
        curl \
        python3 \
        libavcodec60 \
        libavformat60 \
        libavutil58 \
        libswscale7 \
    && rm -rf /var/lib/apt/lists/*

WORKDIR /opt/basalt

# Copy the runtime tree from the builder: binaries, server, tools, data,
# project metadata (installed into the venv), and licenses.
COPY --from=builder /opt/basalt/.venv            /opt/basalt/.venv
COPY --from=builder /opt/basalt/bin              /opt/basalt/bin
COPY --from=builder /opt/basalt/serve            /opt/basalt/serve
COPY --from=builder /opt/basalt/tools            /opt/basalt/tools
COPY --from=builder /opt/basalt/data             /opt/basalt/data
COPY --from=builder /opt/basalt/pyproject.toml   /opt/basalt/pyproject.toml
COPY --from=builder /opt/basalt/uv.lock          /opt/basalt/uv.lock
COPY --from=builder /opt/basalt/LICENSE          /opt/basalt/LICENSE
COPY --from=builder /opt/basalt/THIRD_PARTY_LICENSES /opt/basalt/THIRD_PARTY_LICENSES

# Pin HOME to /data so the server's per-model cache (~/.cache/basalt) lands
# on the mounted volume, not in the ephemeral container layer.
ENV HOME=/data \
    PYTHONUNBUFFERED=1 \
    PATH=/opt/basalt/bin:$PATH

# Our entrypoint wrapper: syncs the API key into the basalt-keys volume,
# renders /data/basalt_config.json from environment variables, then execs
# the Basalt server.
COPY entrypoint.sh /opt/basalt/entrypoint.sh
RUN chmod 0755 /opt/basalt/entrypoint.sh

# The server listens on 8080 inside the container; the host mapping in
# docker-compose.yml must match. EXPOSE documents the port.
EXPOSE 8080

# Healthcheck: GET /health; healthy once the server answers. Basalt answers
# /health with HTTP 200 even while the model is still loading, so the image
# check only proves "the HTTP server is up"; the compose-level healthcheck
# (docker-compose.yml) additionally requires "loaded": true.
HEALTHCHECK --interval=30s --timeout=8s --retries=3 --start-period=600s \
    CMD curl -fsS http://localhost:8080/health || exit 1

ENTRYPOINT ["/opt/basalt/entrypoint.sh"]
