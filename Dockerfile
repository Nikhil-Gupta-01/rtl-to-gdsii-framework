# ============================================================
# Base operating system
# ============================================================

FROM ubuntu:22.04

ENV DEBIAN_FRONTEND=noninteractive


# ============================================================
# Install system and Python dependencies
# ============================================================

RUN apt-get update && apt-get install -y --no-install-recommends \
    bash \
    make \
    gcc \
    g++ \
    python3 \
    python3-yaml \
    python3-matplotlib \
    graphviz \
    curl \
    ca-certificates \
    git \
    && rm -rf /var/lib/apt/lists/*


# ============================================================
# Install fixed OSS CAD Suite release
# ============================================================

ARG OSS_CAD_VERSION=20261204
ARG OSS_CAD_RELEASE=2026-12-04

RUN curl -fL \
    "https://github.com/YosysHQ/oss-cad-suite-build/releases/download/${OSS_CAD_RELEASE}/oss-cad-suite-linux-x64-${OSS_CAD_VERSION}.tgz" \
    -o /tmp/oss-cad-suite.tgz \
    && tar -xzf /tmp/oss-cad-suite.tgz -C /opt \
    && rm /tmp/oss-cad-suite.tgz


# ============================================================
# Install Verible
# ============================================================

ARG VERIBLE_VERSION=v0.0-4298-g085eef05

RUN curl -fL \
    "https://github.com/chipsalliance/verible/releases/download/${VERIBLE_VERSION}/verible-${VERIBLE_VERSION}-linux-static-x86_64.tar.gz" \
    -o /tmp/verible.tar.gz \
    && mkdir -p /opt/verible \
    && tar -xzf /tmp/verible.tar.gz \
        --strip-components=1 -C /opt/verible \
    && rm /tmp/verible.tar.gz

RUN chmod -R a+rX /opt/verible
# ============================================================
# Configure tool environment
# ============================================================

ENV PATH="/usr/bin:/opt/oss-cad-suite/bin:/opt/verible/bin:${PATH}"

ENV MPLBACKEND=Agg


# ============================================================
# Project working directory
# ============================================================

WORKDIR /project


# ============================================================
# Default container command
# ============================================================

CMD ["/bin/bash"]
