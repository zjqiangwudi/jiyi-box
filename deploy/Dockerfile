# Multi-stage build for Jiyi-Box NAS Server (jiyi-box-server)
# Build from repository root:
#   docker build -f deploy/Dockerfile -t jiyi-box-server:latest .

FROM rust:1-bookworm AS builder

ARG USE_CN_MIRROR=1

WORKDIR /src/rust

# Optional mainland China crates.io sparse mirror (RsProxy) for fast fnOS Docker builds
RUN if [ "$USE_CN_MIRROR" = "1" ]; then \
      mkdir -p /usr/local/cargo && \
      printf '[source.crates-io]\nreplace-with = "rsproxy-sparse"\n[source.rsproxy-sparse]\nregistry = "sparse+https://rsproxy.cn/index/"\n[net]\ngit-fetch-with-cli = true\n' > /usr/local/cargo/config.toml; \
    fi

# Copy workspace manifests & crates
COPY rust/Cargo.toml rust/Cargo.lock ./
COPY rust/crates ./crates

RUN cargo build --release -p jiyi-box-server

FROM debian:bookworm-slim AS runtime

RUN apt-get update \
    && apt-get install -y --no-install-recommends ca-certificates tzdata \
    && rm -rf /var/lib/apt/lists/*

ENV JIYI_BOX_HOST=0.0.0.0 \
    JIYI_BOX_PORT=8790 \
    JIYI_BOX_DATA_DIR=/data \
    TZ=Asia/Shanghai

WORKDIR /app
COPY --from=builder /src/rust/target/release/jiyi-box-server /usr/local/bin/jiyi-box-server

RUN mkdir -p /data/downloads /data/uploads /data/private /data/state /data/tmp_uploads

EXPOSE 8790
VOLUME ["/data"]

ENTRYPOINT ["/usr/local/bin/jiyi-box-server"]
