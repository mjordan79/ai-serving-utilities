FROM lmsysorg/sglang:v0.5.23

# Needed for packages that require localization.
ENV DEBIAN_FRONTEND=noninteractive
ENV TZ=Europe/Rome

COPY entrypoint.sh /entrypoint.sh

# The base image ships the CUDA 13.0 toolkit as apt packages, with /usr/local/cuda
# managed by update-alternatives (auto mode). A full-upgrade pulls newer
# cuda-toolkit-*-config-common packages, which register a partial CUDA 13.4
# alternative at higher priority and flip /usr/local/cuda to a directory without
# nvcc — sgl-deep-gemm (JIT/PDL) asserts on /usr/local/cuda/bin/nvcc at startup
# and the server crashes. Hold the config metapackage and pin the alternative
# back to the 13.0 toolkit the image was built against.
RUN apt update && \
    apt-mark hold cuda-toolkit-config-common && \
    apt full-upgrade -y && \
    update-alternatives --set cuda /usr/local/cuda-13.0 && \
    chmod +x /entrypoint.sh

ENTRYPOINT ["/entrypoint.sh"]
