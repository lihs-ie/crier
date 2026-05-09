set shell := ["bash", "-cu"]

DOCKER_DIR := "docker"
COMPOSE := "docker compose -f " + DOCKER_DIR + "/compose.yaml --env-file " + DOCKER_DIR + "/.env.local"

# Default: list available recipes
default:
    @just --list

# ---------------------------------------------------------------------------
# Local Docker development environment
# ---------------------------------------------------------------------------

# core stack (emulators + firebase-functions + pubsub-init) を起動
up:
    {{COMPOSE}} --profile core up -d

# core + 全 35 app service を起動
up-all:
    {{COMPOSE}} --profile core --profile apps up -d

# core + 指定 BC profile を起動
# usage: just up-bc dispatch
up-bc bc:
    {{COMPOSE}} --profile core --profile {{bc}} up -d

# 全 service 停止
down:
    {{COMPOSE}} --profile core --profile apps --profile build --profile dispatch --profile delivery --profile caller-management --profile template-management --profile suppression-and-opt-out --profile webhook-ingestion --profile cross-cutting down

# 全 service 停止 + volume も削除
clean:
    {{COMPOSE}} --profile core --profile apps --profile build --profile dispatch --profile delivery --profile caller-management --profile template-management --profile suppression-and-opt-out --profile webhook-ingestion --profile cross-cutting down -v

# 共通 builder image を rebuild (cabal file 変更時のみ実行、 初回 20-40 分)
rebuild-builder:
    {{COMPOSE}} --profile build build crier-builder

# 1 つの service だけ rebuild (高速、 builder image 再利用)
# usage: just rebuild crier-dispatch-uc-message-dispatch
rebuild service:
    {{COMPOSE}} build {{service}}

# service の log を tail
# usage: just logs firebase-functions
logs service:
    {{COMPOSE}} logs -f {{service}}

# 起動中の service 一覧
ps:
    {{COMPOSE}} ps

# Firebase Emulator UI を開く (Firestore inspector)
ui:
    open http://localhost:4000

# Pub/Sub Emulator に publish (REST 直叩き、 gcloud 不要)
# usage: just publish dispatch.events '{"hello":"world"}'
publish topic payload:
    #!/usr/bin/env bash
    set -euo pipefail
    b64=$(printf %s '{{payload}}' | base64 | tr -d '\n')
    curl -fsS -X POST "http://localhost:8085/v1/projects/crier-local/topics/{{topic}}:publish" \
      -H 'content-type: application/json' \
      -d "{\"messages\":[{\"data\":\"${b64}\"}]}" | python3 -m json.tool

# Pub/Sub topic 一覧 (REST 直叩き)
topics:
    @curl -fsS http://localhost:8085/v1/projects/crier-local/topics | python3 -m json.tool

# Pub/Sub subscription 一覧 (REST 直叩き)
subs:
    @curl -fsS http://localhost:8085/v1/projects/crier-local/subscriptions | python3 -m json.tool

# compose.yaml 構文確認 (build 不要)
validate:
    {{COMPOSE}} config --quiet
