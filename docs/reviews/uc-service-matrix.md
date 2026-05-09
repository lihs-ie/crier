# UC × Cloud Run binary 棚卸し表 (ADR-013 §13-3 連動)

ADR-013 §13-3 で確定した「1 UseCase = 1 Cloud Run binary、 1 Subscriber = 1 Cloud Run binary、 横断 inframa exe 2」 = 合計 **35 deployable Cloud Run binary** を BC 別 / 利用者層別に棚卸しする。

旧 ADR-009 §9-7 では「23 UC × 27 サービス対応表」 として作成予定だったが、 ADR-013 §13-3 で 1:1 化されたため本ファイルは「35 binary 棚卸し表」 として位置付ける (ADR-013 §13-7 連動)。

## サマリ

| 区分 | 数 |
|---|---|
| 横断 deployable (`packages/cross-cutting/`) | 2 |
| BC UseCase deployable (`packages/{bc}/handlers/<uc>/Main.hs` shell + 自 BC main lib UseCase module) | 23 |
| BC Subscriber deployable (`packages/{bc}/subscribers/<sub>/Main.hs` shell + 自 BC main lib Subscriber module) | 10 |
| **合計 deployable Cloud Run binary** | **35** |

cabal package 数: 横断 4 + BC main 6 = **10** (deployable binary 数 35 とは別)。

## 利用者層別

| 利用者層 | binary 数 | ingress | 認証 |
|---|---|---|---|
| Caller (利用アプリ) | 9 | PSC + Cloud Run IAM | Caller SA JWT |
| Operator (運用者) | 11 | PSC + Cloud Run IAM | Operator SA / 人間 IAM |
| ExternalProvider (Webhook) | 1 | 公開 (`INGRESS_TRAFFIC_ALL`) | プロバイダ署名検証 |
| (内部 / Pub/Sub trigger) | 12 | internal | Cloud Run IAM (Eventarc / Pub/Sub SA) |
| (横断 inframa) | 2 | internal | Eventarc SA (outbox) / Pub/Sub SA (audit-log) |
| **合計** | **35** | | |

## 全 35 binary 棚卸し

### 横断 (2 binary、 `packages/cross-cutting/`)

| binary 名 | cabal package | trigger | 役割 | 一次ソース |
|---|---|---|---|---|
| `crier-outbox-publisher` | `crier-outbox-publisher` (exe-only) | Eventarc (Firestore events サブコレクション write) | Firestore に書き込まれた DomainEvent を Pub/Sub `domain-events` に publish。 優先度に応じて `dispatch.high` / `dispatch.normal` / `dispatch.low` トピックにも分岐 publish | ADR-001 §6 / ADR-002 §5 / ADR-009 §9-5 |
| `crier-audit-log-record-subscriber` | `crier-audit-log-record-subscriber` (exe-only) | Pub/Sub `domain-events` 購読 | 全 DomainEvent を監査ログ永続化先に書き込み | `subscribers/audit-log-record.md` / ADR-009 §9-5 |

### Dispatch BC (7 binary、 cabal `crier-dispatch`)

| binary 名 | 利用者層 | trigger | 役割 | 一次ソース |
|---|---|---|---|---|
| `crier-dispatch-uc-message-dispatch` | Caller | HTTP POST /dispatches | 送信指示新規受領 (NoDispatch → Received) | `use-cases/message-dispatch.md` |
| `crier-dispatch-uc-get-dispatch` | Caller | HTTP GET /dispatches/{id} | 詳細照会 (read-only) | `use-cases/get-dispatch.md` |
| `crier-dispatch-uc-search-dispatches` | Caller | HTTP GET /dispatches | 検索 (read-only) | `use-cases/search-dispatches.md` |
| `crier-dispatch-uc-cancel-dispatch` | Caller | HTTP POST /dispatches/{id}/cancel | 全体キャンセル (非終端 → Cancelled) | `use-cases/cancel-dispatch.md` |
| `crier-dispatch-uc-validate-dispatch` | (内部) | Pub/Sub `domain-events` | 検証 (Received → Validating / Rejected) | `use-cases/validate-dispatch.md` |
| `crier-dispatch-uc-expand-dispatch` | (内部) | Pub/Sub `domain-events` | Message 展開 (Validating → Expanding → Expanded) | `use-cases/expand-dispatch.md` |
| `crier-dispatch-sub-dispatch-counter-update` | (内部) | Pub/Sub `domain-events` | Delivery BC events を `MessageDispatch.RecordMessageOutcome` へ翻訳し counters を更新 | `subscribers/dispatch-counter-update.md` |

### Delivery BC (8 binary、 cabal `crier-delivery`)

| binary 名 | 利用者層 | trigger | 役割 | 一次ソース |
|---|---|---|---|---|
| `crier-delivery-uc-get-message` | Operator | HTTP GET /admin/messages/{id} | 詳細照会 (read-only) | `use-cases/get-message.md` |
| `crier-delivery-uc-search-message` | Operator | HTTP GET /admin/messages | 検索 (read-only) | `use-cases/search-message.md` |
| `crier-delivery-uc-enqueue-message` | (内部) | Pub/Sub `domain-events` | Suppression / OptOut チェック後に enqueue / Suppressed / OptedOut / Scheduled | `use-cases/enqueue-message.md` |
| `crier-delivery-uc-retry-message` | (内部) | Pub/Sub `domain-events` | Retry / RetryScheduled | `use-cases/retry-message.md` |
| `crier-delivery-uc-send-message` | (内部) | Pub/Sub `channel.{channel}` | 4 channel (email / sms / push / thirdparty) を 1 binary 内 channel router で分岐し外部プロバイダ API を呼出 | `use-cases/send-message.md` / ADR-003 / ADR-004 |
| `crier-delivery-sub-message-enqueue` | (内部) | Pub/Sub `domain-events` | UC `enqueue-message` を Subscriber 経路で起動 | `subscribers/message-enqueue.md` |
| `crier-delivery-sub-message-retry-schedule` | (内部) | Pub/Sub `domain-events` | UC `retry-message` を Subscriber 経路で起動 | `subscribers/message-retry-schedule.md` |
| `crier-delivery-sub-message-cascade-cancel` | (内部) | Pub/Sub `domain-events` | Dispatch BC `MessageDispatchCancelled` を受け配下 Message を連動キャンセル | `subscribers/message-cascade-cancel.md` |

### CallerManagement BC (10 binary、 cabal `crier-caller-management`)

| binary 名 | 利用者層 | trigger | 役割 | 一次ソース |
|---|---|---|---|---|
| `crier-caller-management-uc-register-caller` | Operator | HTTP POST /admin/callers | 新規登録 (NoCaller → Active) | `use-cases/register-caller.md` |
| `crier-caller-management-uc-edit-caller` | Operator | HTTP PATCH /admin/callers/{id} | Suspend / Resume / Revoke / ConfigureWebhook 等 | `use-cases/edit-caller.md` |
| `crier-caller-management-uc-archive-caller` | Caller (本人) | HTTP POST /callers/self/archive | RequestedByCaller archive | `use-cases/archive-caller.md` |
| `crier-caller-management-uc-operator-archive-caller` | Operator | HTTP POST /admin/callers/{id}/archive | OperatorOverride(note) archive | `use-cases/operator-archive-caller.md` |
| `crier-caller-management-uc-operator-purge-caller-pii` | Operator | HTTP POST /admin/callers/{id}/purge-pii | PII Tombstone Event 発行 (ADR-008) | `use-cases/operator-purge-caller-pii.md` |
| `crier-caller-management-uc-get-caller` | Operator | HTTP GET /admin/callers/{id} | 単一取得 (read-only) | `use-cases/get-caller.md` |
| `crier-caller-management-uc-search-caller` | Operator | HTTP GET /admin/callers | Criteria 検索 (read-only) | `use-cases/search-caller.md` |
| `crier-caller-management-sub-caller-pii-retention-purge` | (内部) | Cloud Scheduler | `CallerArchived` 後 36 ヶ月で PII Tombstone Event 発行 | `subscribers/caller-pii-retention-purge.md` |
| `crier-caller-management-sub-caller-webhook-notify` | (内部) | Pub/Sub `domain-events` | 他 BC events を Caller Webhook URL へ通知 | `subscribers/caller-webhook-notify.md` |
| `crier-caller-management-sub-system-automatic-archive` | (内部) | Pub/Sub `domain-events` (個別 trigger filter) | ADR-007 §2 自動 archive 共通フレーム | `subscribers/system-automatic-archive.md` |

### TemplateManagement BC (3 binary、 cabal `crier-template-management`)

| binary 名 | 利用者層 | trigger | 役割 | 一次ソース |
|---|---|---|---|---|
| `crier-template-management-uc-create-template` | Caller | HTTP POST /templates | Draft 作成 (NoTemplate → Draft) | `use-cases/create-template.md` |
| `crier-template-management-uc-activate-template` | Caller | HTTP POST /templates/{id}/activate | Draft → Active | `use-cases/activate-template.md` |
| `crier-template-management-uc-get-template` | Caller | HTTP GET /templates/{id} | 詳細照会 (read-only) | `use-cases/get-template.md` |

### SuppressionAndOptOut BC (4 binary、 cabal `crier-suppression-and-opt-out`)

| binary 名 | 利用者層 | trigger | 役割 | 一次ソース |
|---|---|---|---|---|
| `crier-suppression-and-opt-out-uc-operator-purge-suppression-entries` | Operator | HTTP POST /admin/{suppression,opt-out}-lists/{callerId}/{channel}/purge-entry | Operator による特定エントリ論理削除 | `use-cases/operator-purge-suppression-entries.md` |
| `crier-suppression-and-opt-out-sub-suppression-list-auto-update` | (内部) | Pub/Sub `domain-events` | Delivery `MessageBounced` + WebhookIngestion `EmailSpamReported` を受領し SuppressionList に AddSuppressionEntry | `subscribers/suppression-list-auto-update.md` |
| `crier-suppression-and-opt-out-sub-suppression-list-archive` | (内部) | Pub/Sub `domain-events` | CallerManagement `CallerArchived` を受領し配下 SuppressionList を ArchiveList | `subscribers/suppression-list-archive.md` |
| `crier-suppression-and-opt-out-sub-opt-out-list-archive` | (内部) | Pub/Sub `domain-events` | CallerManagement `CallerArchived` を受領し配下 OptOutList を ArchiveList | `subscribers/opt-out-list-archive.md` |

### WebhookIngestion BC (1 binary、 cabal `crier-webhook-ingestion`)

| binary 名 | 利用者層 | trigger | 役割 | 一次ソース |
|---|---|---|---|---|
| `crier-webhook-ingestion-uc-handle-provider-webhook` | ExternalProvider + 内部 Pub/Sub | 公開 HTTPS POST /webhooks/{email\|sms\|push\|line\|slack} + Pub/Sub `*-webhook-events` 購読 | 1 binary 内 channel router で署名検証 (SendGrid ECDSA / Plivo HMAC-SHA256 等) → 内部正規化 events 発行 → 自 BC events 経由で Delivery / SuppressionAndOptOut Subscriber が下流処理 | `use-cases/handle-provider-webhook.md` |

## 旧 ADR-009 §9-7 → 本表 (ADR-013 §13-3) の対応

| 旧 ADR-009 §9-7 サービス名 | 旧 host UC 数 | 上書き後 binary 名群 | 備考 |
|---|---|---|---|
| `caller-dispatch-api` | 4 | `crier-dispatch-uc-{message-dispatch,get-dispatch,search-dispatches,cancel-dispatch}` | Caller HTTP API を UC ごと分割 |
| `dispatch-validation-expansion-service` | 2 | `crier-dispatch-uc-{validate-dispatch,expand-dispatch}` | 内部 Pub/Sub UC を分割 |
| `dispatch-counter-update-subscriber` | (Sub) | `crier-dispatch-sub-dispatch-counter-update` | binary 維持、 cabal package collapse |
| `operator-message-api` | 2 | `crier-delivery-uc-{get-message,search-message}` | Operator HTTP API を UC ごと分割 |
| `email-dispatcher` / `sms-dispatcher` / `push-dispatcher` / `thirdparty-dispatcher` | 1 (`send-message` 共通) | `crier-delivery-uc-send-message` (1 binary、 channel router) | 4 サービス → 1 binary、 per-channel circuit breaker で隔離 |
| `message-enqueue-subscriber` / `message-retry-schedule-subscriber` / `message-cascade-cancel-subscriber` | (Sub × 3) | `crier-delivery-sub-{message-enqueue,message-retry-schedule,message-cascade-cancel}` | binary 維持、 cabal package collapse |
| `caller-self-api` | 1 | `crier-caller-management-uc-archive-caller` | binary 維持、 名称統一 |
| `operator-caller-api` | 6 | `crier-caller-management-uc-{register-caller,edit-caller,operator-archive-caller,operator-purge-caller-pii,get-caller,search-caller}` | Operator HTTP API を UC ごと分割 |
| `caller-pii-retention-purge-subscriber` / `caller-webhook-notify-subscriber` / `system-automatic-archive-subscriber` | (Sub × 3) | `crier-caller-management-sub-{caller-pii-retention-purge,caller-webhook-notify,system-automatic-archive}` | binary 維持、 cabal package collapse |
| `caller-template-api` | 3 | `crier-template-management-uc-{create-template,activate-template,get-template}` | Caller HTTP API を UC ごと分割 |
| `operator-suppression-api` | 1 | `crier-suppression-and-opt-out-uc-operator-purge-suppression-entries` | binary 維持、 名称統一 |
| `suppression-list-auto-update-subscriber` / `suppression-list-archive-subscriber` / `opt-out-list-archive-subscriber` | (Sub × 3) | `crier-suppression-and-opt-out-sub-{suppression-list-auto-update,suppression-list-archive,opt-out-list-archive}` | binary 維持、 cabal package collapse |
| `email-webhook-receiver` / `sms-webhook-receiver` / `email-webhook-handler-subscriber` / `sms-webhook-handler-subscriber` | 1 (`handle-provider-webhook` 共通) | `crier-webhook-ingestion-uc-handle-provider-webhook` (1 binary、 channel router) | 4 サービス → 1 binary、 per-channel circuit breaker で隔離 |
| `outbox-publisher` (横断) | (横断) | `crier-outbox-publisher` | binary 維持、 cabal package 維持 |
| `audit-log-record-subscriber` (横断) | (横断) | `crier-audit-log-record-subscriber` | binary 維持、 cabal package 維持 |

旧 27 → 新 **35** (caller HTTP / operator HTTP / template HTTP の集約解除で +8、 dispatcher と webhook receiver/handler の統合で -7、 計 +8 / -7 で +8 …実態は: 旧 caller-dispatch-api 1→4、 dispatch-validation-expansion-service 1→2、 operator-message-api 1→2、 4 dispatcher 4→1、 4 webhook 系 4→1、 caller-self-api 1→1、 operator-caller-api 1→6、 caller-template-api 1→3、 operator-suppression-api 1→1。 BC sub 11、 横断 2 は変わらず → 合計 4+2+2+1+1+1+6+3+1+11+2 = 35)。

## 関連

- ADR-013 §13-3 (本表の根拠)
- ADR-009 §9-7 (旧 27 サービス棚卸し、 本 ADR-013 で上書き済み、 §9-7 末尾 Note 参照)
- 各 BC の `bounded-contexts/{bc}/README.md` 「対応サービス」 表 (ADR-013 §13-7 連動で更新済み)
- `docs/fixed/internal/use-cases/*.md` (23 UC ファイル、 1:1 で binary 名対応)
- `docs/fixed/internal/subscribers/*.md` (11 Subscriber ファイル、 内 1 横断 + 10 BC sub)
