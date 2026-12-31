# Thin build on the official, verified Strata release image. It adds one
# thing only: entrypoint.sh, a wrapper that syncs the API key into the
# strata-keys volume (at /root/.strata-key/.api_key) before handing over to
# the official entrypoint.
#
# The base is self-contained (bundled Terminal/Python with hash-locked
# wheels, a handful of OS libs, the verified engine package) — there is no
# package layer to "update". To track a newer Strata release bump the tag
# below, then:  docker compose up -d --build
# 0.2.47 bundles engine 0.1.97 (STRATA_IMAGE_ENGINE_LABEL in the image).
ARG BASE_IMAGE=ghcr.io/niko1221/strata:0.2.47-cuda13
FROM ${BASE_IMAGE}

# keep the official entrypoint around; our wrapper execs it at the end
RUN mv /opt/strata/entrypoint.sh /opt/strata/entrypoint.strata.sh
COPY entrypoint.sh /opt/strata/entrypoint.sh
RUN chmod 0755 /opt/strata/entrypoint.sh
