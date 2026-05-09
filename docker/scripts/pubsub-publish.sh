#!/usr/bin/env bash
# 開発用: ホストから Pub/Sub Emulator へ publish する REST wrapper (gcloud 不要)
# usage: pubsub-publish.sh <topic> <json-payload>
set -euo pipefail

TOPIC="${1:?topic required}"
PAYLOAD="${2:?payload required}"
PROJECT="${GOOGLE_CLOUD_PROJECT:-crier-local}"
EMU="${PUBSUB_EMULATOR_HOST:-localhost:8085}"

B64=$(printf %s "${PAYLOAD}" | base64 | tr -d '\n')
curl -fsS -X POST "http://${EMU}/v1/projects/${PROJECT}/topics/${TOPIC}:publish" \
  -H 'content-type: application/json' \
  -d "{\"messages\":[{\"data\":\"${B64}\"}]}"
