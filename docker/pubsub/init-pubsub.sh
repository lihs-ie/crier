#!/usr/bin/env bash
# Pub/Sub Emulator は topic を auto-create しないため REST API 経由で一括作成する。
# Push subscription も同時に各 Subscriber binary の HTTP endpoint へ向けて作成。
set -euo pipefail

PROJECT="${GOOGLE_CLOUD_PROJECT:-crier-local}"
EMU="${PUBSUB_EMULATOR_HOST:-pubsub-emulator:8085}"

create_topic() {
  local t="$1"
  local code
  code=$(curl -fsS -o /dev/null -w "%{http_code}" -X PUT \
    "http://${EMU}/v1/projects/${PROJECT}/topics/${t}" || true)
  case "$code" in
    200|409) echo "topic ready: ${t} (HTTP ${code})" ;;
    *) echo "ERROR: topic creation failed: ${t} (HTTP ${code})" >&2; exit 1 ;;
  esac
}

create_push_subscription() {
  local sub="$1" topic="$2" url="$3"
  local code
  code=$(curl -fsS -o /dev/null -w "%{http_code}" -X PUT \
    "http://${EMU}/v1/projects/${PROJECT}/subscriptions/${sub}" \
    -H 'content-type: application/json' \
    -d "{
      \"topic\":\"projects/${PROJECT}/topics/${topic}\",
      \"pushConfig\":{ \"pushEndpoint\":\"${url}\" },
      \"ackDeadlineSeconds\":60
    }" || true)
  case "$code" in
    200|409) echo "push sub ready: ${sub} -> ${url} (HTTP ${code})" ;;
    *) echo "ERROR: subscription creation failed: ${sub} (HTTP ${code})" >&2; exit 1 ;;
  esac
}

echo "creating topics on ${EMU} for project=${PROJECT}"

# 1. Outbox priority lanes (ADR-013 §13-3)
for t in dispatch.high dispatch.normal dispatch.low; do
  create_topic "$t"
done

# 2. BC ごとの domain event topic
for bc in dispatch delivery caller-management template-management suppression-and-opt-out webhook-ingestion; do
  create_topic "${bc}.events"
done

# 3. Subscriber 用 push subscription (Subscriber binary 1 つにつき 1 subscription)
create_push_subscription dispatch-counter-update dispatch.events \
  http://crier-dispatch-sub-dispatch-counter-update:8080/

create_push_subscription delivery-message-enqueue dispatch.normal \
  http://crier-delivery-sub-message-enqueue:8080/
create_push_subscription delivery-message-retry-schedule delivery.events \
  http://crier-delivery-sub-message-retry-schedule:8080/
create_push_subscription delivery-message-cascade-cancel dispatch.events \
  http://crier-delivery-sub-message-cascade-cancel:8080/

create_push_subscription caller-pii-retention-purge caller-management.events \
  http://crier-caller-management-sub-caller-pii-retention-purge:8080/
create_push_subscription caller-webhook-notify caller-management.events \
  http://crier-caller-management-sub-caller-webhook-notify:8080/
create_push_subscription system-automatic-archive caller-management.events \
  http://crier-caller-management-sub-system-automatic-archive:8080/

create_push_subscription opt-out-list-archive suppression-and-opt-out.events \
  http://crier-suppression-and-opt-out-sub-opt-out-list-archive:8080/
create_push_subscription suppression-list-archive suppression-and-opt-out.events \
  http://crier-suppression-and-opt-out-sub-suppression-list-archive:8080/
create_push_subscription suppression-list-auto-update suppression-and-opt-out.events \
  http://crier-suppression-and-opt-out-sub-suppression-list-auto-update:8080/

# 4. Audit log fan-out: 全 BC.events から audit-log-record-subscriber へ
for bc in dispatch delivery caller-management template-management suppression-and-opt-out webhook-ingestion; do
  create_push_subscription "audit-log-record--${bc}-events" "${bc}.events" \
    http://crier-audit-log-record-subscriber:8080/
done

echo "pubsub-init done."
