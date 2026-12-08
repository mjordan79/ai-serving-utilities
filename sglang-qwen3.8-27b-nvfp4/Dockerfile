FROM lmsysorg/sglang:v1.0.0

# Needed for packages that require localization.
ENV DEBIAN_FRONTEND=noninteractive
ENV TZ=Europe/Rome

COPY entrypoint.sh /entrypoint.sh

# The base image ships the CUDA 13.0 toolkit as apt packages, with /usr/local/cuda
# managed by update-alternatives. A full-upgrade can pull newer
# cuda-toolkit-*-config-common packages, which may register a partial toolkit
# alternative at higher priority and flip /usr/local/cuda to a directory without
# nvcc — sgl-deep-gemm (JIT/PDL) asserts on /usr/local/cuda/bin/nvcc at startup
# and the server crashes. Hold the config metapackage so the upgrade cannot
# register new alternatives, and defensively re-pin the alternative back to the
# toolkit dir the image was built against. The v1.0.0 image ships the layout
# already clean (single 13.0 alternative, auto mode), so the pin is defensive.
RUN apt update && \
    NVCC_CUDA_DIR="$(readlink -f /usr/local/cuda)" && \
    apt-mark hold cuda-toolkit-config-common && \
    apt full-upgrade -y && \
    update-alternatives --set cuda "$NVCC_CUDA_DIR" && \
    chmod +x /entrypoint.sh

ENTRYPOINT ["/entrypoint.sh"]
