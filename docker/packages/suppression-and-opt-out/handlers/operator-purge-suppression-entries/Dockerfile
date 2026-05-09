# syntax=docker/dockerfile:1.7
ARG BUILDER_IMAGE=crier-builder:local
FROM ${BUILDER_IMAGE} AS builder

FROM debian:bookworm-slim AS runtime
ARG BIN_NAME=crier-suppression-and-opt-out-uc-operator-purge-suppression-entries
ENV BIN_NAME=${BIN_NAME}

RUN apt-get update \
 && apt-get install -y --no-install-recommends ca-certificates libgmp10 libffi8 netbase tini \
 && rm -rf /var/lib/apt/lists/*

COPY --from=builder /out/${BIN_NAME} /usr/local/bin/${BIN_NAME}

ENV PORT=8080
EXPOSE 8080
USER nobody
# Placeholder Main.hs が即 exit する間 container を生かしておく workaround.
# Main.hs に Warp 起動 + /healthz 実装が入った段階で sleep 部分を削除する.
ENTRYPOINT ["/bin/sh","-c","/usr/local/bin/${BIN_NAME}; exec sleep infinity"]
