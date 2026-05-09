# syntax=docker/dockerfile:1.7
FROM haskell:9.10.3 AS builder

WORKDIR /workspace

RUN apt-get update \
 && apt-get install -y --no-install-recommends \
        zlib1g-dev libpq-dev libssl-dev pkg-config \
 && rm -rf /var/lib/apt/lists/*

COPY cabal.project cabal.project.freeze ./

COPY packages/cross-cutting/kernel/crier-kernel.cabal                                                 packages/cross-cutting/kernel/
COPY packages/cross-cutting/subscriber-base/crier-subscriber-base.cabal                               packages/cross-cutting/subscriber-base/
COPY packages/cross-cutting/outbox-publisher/crier-outbox-publisher.cabal                             packages/cross-cutting/outbox-publisher/
COPY packages/cross-cutting/audit-log-record-subscriber/crier-audit-log-record-subscriber.cabal       packages/cross-cutting/audit-log-record-subscriber/
COPY packages/dispatch/crier-dispatch.cabal                                                           packages/dispatch/
COPY packages/delivery/crier-delivery.cabal                                                           packages/delivery/
COPY packages/caller-management/crier-caller-management.cabal                                         packages/caller-management/
COPY packages/template-management/crier-template-management.cabal                                     packages/template-management/
COPY packages/suppression-and-opt-out/crier-suppression-and-opt-out.cabal                             packages/suppression-and-opt-out/
COPY packages/webhook-ingestion/crier-webhook-ingestion.cabal                                         packages/webhook-ingestion/

RUN --mount=type=cache,target=/root/.cabal/store,sharing=locked \
    --mount=type=cache,target=/workspace/dist-newstyle,sharing=locked \
    cabal update && cabal build all --only-dependencies --disable-tests

COPY packages/ packages/

RUN --mount=type=cache,target=/root/.cabal/store,sharing=locked \
    set -eux; \
    mkdir -p /out; \
    cabal install --disable-tests \
        --installdir=/out \
        --install-method=copy \
        --overwrite-policy=always \
        crier-dispatch \
        crier-delivery \
        crier-caller-management \
        crier-template-management \
        crier-suppression-and-opt-out \
        crier-webhook-ingestion \
        crier-outbox-publisher \
        crier-audit-log-record-subscriber; \
    ls -la /out; \
    test "$(ls /out | wc -l)" = "35" || { echo "ERROR: expected 35 binaries, got $(ls /out | wc -l)"; exit 1; }

FROM debian:bookworm-slim AS export
COPY --from=builder /out /out
