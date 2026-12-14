# syntax=docker/dockerfile:1@sha256:572cebbc2b15e6f84c077742952674889cb63cd5e9b80abdffcbe587b6f19183
FROM --platform=$BUILDPLATFORM tonistiigi/xx:1.10.0@sha256:40fe21f44bb8cddf1eb1226db190d0a984118f62ee02a91b77d99448d28264a6 AS xx

FROM --platform=$BUILDPLATFORM rust:1.100-alpine3.21@sha256:ee8a7478373f5dd94e46fdea48778a0f01714a98c87103fe3906613aa39eca35 AS builder
ARG TARGETPLATFORM
COPY --from=xx / /
RUN apk add --no-cache clang lld && \
    xx-apk add --no-cache musl-dev gcc

WORKDIR /build
ENV XX_RUSTFLAGS="-C target-feature=+crt-static"

# 1. Dependency caching layer using dummy sources (native host speed via xx, no QEMU).
COPY Cargo.toml Cargo.lock ./
RUN xx-cargo --setup-target-triple && \
    TARGET="$(xx-cargo --print-target-triple)" && \
    mkdir -p src && \
    echo "pub fn _dummy() {}" > src/lib.rs && \
    echo "fn main() {}" > src/main.rs && \
    xx-cargo build --release --locked && \
    rm -rf src \
      "target/$TARGET/release/.fingerprint/mc-agent-"* \
      "target/$TARGET/release/deps/mc_agent"* \
      "target/$TARGET/release/deps/libmc_agent"* \
      "target/$TARGET/release/mc-agent"*

# 2. Build actual mc-agent binary statically linked against musl
COPY src ./src
RUN TARGET="$(xx-cargo --print-target-triple)" && \
    xx-cargo build --release --locked && \
    cp "target/$TARGET/release/mc-agent" /build/mc-agent

FROM gcr.io/distroless/static-debian12:nonroot@sha256:afa5c872c891853ca7fcf1f12c3edb23f7eeef36189728842dd51042ff57f7ab
COPY --from=builder /build/mc-agent /mc-agent
USER 65532:65532
EXPOSE 8080
HEALTHCHECK --interval=30s --timeout=5s --start-period=10s --retries=3 \
    CMD ["/mc-agent", "--healthcheck"]
ENTRYPOINT ["/mc-agent"]
