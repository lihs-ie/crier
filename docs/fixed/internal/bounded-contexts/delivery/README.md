# Delivery BC

# コンテキスト

Caller からの送信指示 (MessageDispatch) を展開して生成された個別の通知 Message のライフサイクルを所有する Bounded Context。1 件の Message は 1 つの宛先に対する 1 つの配信単位を表し、本 BC は Message のキュー投入・チャネル別配信実行・状態遷移・リトライスケジュール・連動キャンセル・Webhook 起点の到達確認反映を担う。

チャネル (Email / SMS / PushFCM / PushAPNs / LINE / Slack) ごとの差分は Message 集約内の `sender` / `address` / `content` の variant 型 VO で吸収する。本 BC は単一集約 (Message) を所有し、`channel` フィールドが各 variant の整合性を司る。

# 含む集約

| 集約 | 責務 | 設計書 |
|---|---|---|
| Message | 個別 Message の状態機械 (Validated → 配送前フィルタ / スケジュール → 配送実行 → 到達確認 / 失敗) を Decider で表現。チャネル別 sender / address / content の variant を保持 | `message.md` |

# 対応ユースケース

| UC | アクター | 操作 | 一次ソース |
|---|---|---|---|
| send-message | (内部) チャネル別 dispatcher | Queued → Dispatching → Sent / TransientlyFailed / Failed / Bounced / Exhausted | `../../use-cases/send-message.md` |
| enqueue-message | (内部) message-enqueue-subscriber | Validated → Suppressed / OptedOut / Scheduled / Queued | `../../use-cases/enqueue-message.md` |
| retry-message | (内部) message-retry-schedule-subscriber + message-enqueue-subscriber | TransientlyFailed → RetryScheduled → Queued | `../../use-cases/retry-message.md` |
| get-message | Operator | Message 単一取得 (read-only) | `../../use-cases/get-message.md` |
| search-message | Operator | Message 検索 (read-only) | `../../use-cases/search-message.md` |
| handle-provider-webhook (handler 部分) | (内部) email-webhook-handler-subscriber / sms-webhook-handler-subscriber | Sent → Delivered / Read / Clicked / Bounced | `../../use-cases/handle-provider-webhook.md` |

# 対応サービス (ADR-013 §13-3、 1 UC / 1 Subscriber = 1 Cloud Run binary)

cabal package `crier-delivery` の executable stanza として 8 deployable binary を提供する (cabal target: `crier-delivery:exe:<binary 名>`)。

| binary 名 | 利用者層 | trigger | 役割 | 一次ソース |
|---|---|---|---|---|
| `crier-delivery-uc-get-message` | Operator | HTTP (PSC + IAM) | GET /admin/messages/{id} (詳細照会、 read-only) | UC: `../../use-cases/get-message.md` |
| `crier-delivery-uc-search-message` | Operator | HTTP (PSC + IAM) | GET /admin/messages (検索、 read-only) | UC: `../../use-cases/search-message.md` |
| `crier-delivery-uc-enqueue-message` | (内部) | Pub/Sub `domain-events` 購読 | `MessageInitialized` / `MessageRetryScheduled` を受け、 Suppression / OptOut チェック後に enqueue / Suppressed / OptedOut / Scheduled へ遷移 | UC: `../../use-cases/enqueue-message.md` |
| `crier-delivery-uc-retry-message` | (内部) | Pub/Sub `domain-events` 購読 | `MessageAttemptRecorded(nextStatus=TransientlyFailed)` を受け Retry / RetryScheduled へ遷移 | UC: `../../use-cases/retry-message.md` |
| `crier-delivery-uc-send-message` | (内部) | Pub/Sub `channel.{channel}` 購読 | 4 channel (email / sms / push / thirdparty) を 1 binary 内 channel router で分岐し外部プロバイダ API (SendGrid / Plivo / FCM / APNs / LINE / Slack) を呼出。 channel ごと circuit breaker | UC: `../../use-cases/send-message.md` |
| `crier-delivery-sub-message-enqueue` | (内部) | Pub/Sub `domain-events` 購読 | UC `enqueue-message` を Subscriber 経路で起動する frame (`crier-subscriber-base` 依存) | Subscriber: `../../subscribers/message-enqueue.md` |
| `crier-delivery-sub-message-retry-schedule` | (内部) | Pub/Sub `domain-events` 購読 | UC `retry-message` を Subscriber 経路で起動する frame | Subscriber: `../../subscribers/message-retry-schedule.md` |
| `crier-delivery-sub-message-cascade-cancel` | (内部) | Pub/Sub `domain-events` 購読 | Dispatch BC `MessageDispatchCancelled` を受け配下 Message を連動キャンセル | Subscriber: `../../subscribers/message-cascade-cancel.md` |

> **Note**: 旧 ADR-009 §9-7 で 4 dispatcher (email / sms / push / thirdparty) が独立 Cloud Run サービスだった構成は ADR-013 §13-3 で `crier-delivery-uc-send-message` 1 binary に統合され、 channel router + per-channel circuit breaker / async 分離で外部プロバイダ障害隔離を担保する。 旧 `operator-message-api` (2 UC を 1 サービスで host) も 1 UC = 1 binary に分割。 全 8 binary は同一 `crier-delivery.cabal` 内 executable stanza。
>
> WebhookIngestion BC の `crier-webhook-ingestion-uc-handle-provider-webhook` (ADR-013 §13-3) は本 BC の Message に対して `MarkAsDelivered` / `MarkAsBounced` / `MarkAsRead` / `MarkAsClicked` コマンドを発行するが、 binary 自体は WebhookIngestion BC に帰属する。 本 BC 側はそのために Message 集約のコマンドを Published Language として支援する。

# 対応 Subscriber

本 BC が所有する内部 Subscriber:

| Subscriber | 購読元 BC | 購読 events | 設計書 |
|---|---|---|---|
| message-enqueue-subscriber | Delivery BC | MessageInitialized / MessageRetryScheduled | `../../subscribers/message-enqueue.md` |
| message-retry-schedule-subscriber | Delivery BC | MessageAttemptRecorded (nextStatus=TransientlyFailed) | `../../subscribers/message-retry-schedule.md` |
| message-cascade-cancel-subscriber | Dispatch BC | MessageDispatchCancelled | `../../subscribers/message-cascade-cancel.md` |

本 BC が他 BC events を購読する経路:

- Dispatch BC の `MessageDispatchExpanded` → 配下 `MessageInitialized` 生成 (展開トリガ)。実際の展開は Dispatch BC の `dispatch-validation-expansion-service` が行うが、`MessageInitialized` を本 BC events として publish する仕組みは ACL の翻訳ルールで定義する。
- Dispatch BC の `MessageDispatchCancelled` → 配下 Message を `Cancel` (連動キャンセル)。
- WebhookIngestion BC の `email-webhook-events` / `sms-webhook-events` → `MarkAsDelivered` / `MarkAsBounced` / `MarkAsRead` / `MarkAsClicked` (handler subscriber 経由)。

詳細は `acl.md` を参照。

# Published Language (本 BC が公開する events)

本 BC が `domain-events` トピックに publish する DomainEvent:

| Event | 主な発生条件 | 主な購読側 |
|---|---|---|
| MessageInitialized | NoMessage → Validated (Dispatch 展開時) | message-enqueue-subscriber / audit-log-record-subscriber |
| MessageEnqueued | Validated / Scheduled / Throttled / RetryScheduled → Queued | チャネル別 dispatcher / dispatch-counter-update-subscriber / audit-log-record-subscriber |
| MessageScheduled | Validated / Throttled → Scheduled | audit-log-record-subscriber |
| MessageThrottled | Validated → Throttled | audit-log-record-subscriber |
| MessageSuppressed | Validated → Suppressed (終端) | dispatch-counter-update-subscriber / audit-log-record-subscriber |
| MessageOptedOut | Validated → OptedOut (終端) | dispatch-counter-update-subscriber / audit-log-record-subscriber |
| MessageDispatchingStarted | Queued → Dispatching | audit-log-record-subscriber |
| MessageAttemptRecorded | 配信試行を記録 (nextStatus = Sent / TransientlyFailed / Failed / Exhausted) | message-retry-schedule-subscriber (TransientlyFailed のみ) / dispatch-counter-update-subscriber / caller-webhook-notify-subscriber / audit-log-record-subscriber |
| MessageDelivered | Sent → Delivered | dispatch-counter-update-subscriber / caller-webhook-notify-subscriber / audit-log-record-subscriber |
| MessageBounced | Sent → Bounced (終端) | suppression-list-auto-update-subscriber (HardBounce 判定) / dispatch-counter-update-subscriber / caller-webhook-notify-subscriber / audit-log-record-subscriber |
| MessageRead | Delivered → Read | caller-webhook-notify-subscriber / audit-log-record-subscriber |
| MessageClicked | Delivered / Read → Clicked (終端) | caller-webhook-notify-subscriber / audit-log-record-subscriber |
| MessageFailed | Dispatching / TransientlyFailed → Failed (終端、`MessageAttemptRecorded(nextStatus=Failed)` 発行に伴う) | dispatch-counter-update-subscriber / caller-webhook-notify-subscriber / audit-log-record-subscriber |
| MessageExhausted | TransientlyFailed → Exhausted (終端、`MessageAttemptRecorded(nextStatus=Exhausted)` 発行に伴う) | dispatch-counter-update-subscriber / caller-webhook-notify-subscriber / audit-log-record-subscriber |
| MessageCancelled | 非終端 → Cancelled | dispatch-counter-update-subscriber / audit-log-record-subscriber |
| MessageRetryScheduled | TransientlyFailed → RetryScheduled | message-enqueue-subscriber / audit-log-record-subscriber |

> 注: `MessageFailed` / `MessageExhausted` の 2 種は論理モデル (`../../domains/events.md`) では独立 event として定義されておらず、`MessageAttemptRecorded(nextStatus=Failed)` / `MessageAttemptRecorded(nextStatus=Exhausted)` に対応する。本 BC の wire-format 上の `eventType` も `MessageAttemptRecorded` 単一で発行され、購読側は `nextStatus` フィルタで識別する (詳細は `events.md` §注参照)。

詳細は `events.md` を参照。

# 論理モデルとの関係

本 BC の Message 集約は論理モデル (`../../domains/message.md`) と一致する。差分なし。本 BC は論理モデルをそのまま実装し、独自表現は持たない。論理モデル更新時は本 BC の `message.md` を同 PR で更新する。

snapshot として保持する他 BC モデル:

| snapshot | 由来 BC | 用途 | 保持フィールド |
|---|---|---|---|
| CallerSnapshot | CallerManagement BC | チャネル別 dispatcher が発信側 SA の有効性検証に使用 | `CallerIdentifier` + Active 状態フラグ |

dispatcher 自身は MessageDispatch を ACL 経由で参照する経路は持たない (Message が `dispatch: MessageDispatchIdentifier` を保持するのみ)。連動キャンセル時の `MessageReadRepository.search(Criteria { dispatch })` は本 BC 内の Read Model を参照する。

# 関連 ADR

- ADR-009: BC 確定 (§9-1 で Delivery BC を 6 BC の一つとして識別)、サービス分解 (§9-7 で 8 サービス確定)
- ADR-010: BC ごとモデル独立 (§10-2)、Shared Kernel 範囲 (§10-3)、ACL 配置ルール (§10-4)、パッケージレイアウトと依存方向ルール (§10-5)
- ADR-001: Pure Event Sourcing + Outbox + Pub/Sub (本 BC は本方針の主要な実装場所)
- ADR-003: Email チャネル (SendGrid)
- ADR-004: SMS チャネル (Plivo)

# Shared Kernel 利用

本 BC は以下の Shared Kernel 型を利用する。

- `Identifier` (MessageIdentifier の基底、`../_shared-kernel/identifier.md`)
- `Instant` / `Timeline` (`../_shared-kernel/instant-and-timeline.md`)
- `Channel` (Message の `channel` フィールドおよび Sender / Address / Content variant の整合性、`../_shared-kernel/channel.md`)
- `ValidationError` (入力検証、`../_shared-kernel/validation-error.md`)

`I18nMap` / `Language` は本 BC では直接使用しない (Content は既にレンダリング済みであり多言語表現は TemplateManagement BC の責務)。

# ファイル構成

```
delivery/
├── README.md           本ファイル
├── message.md          Message 集約
├── caller-snapshot.md  CallerManagement BC からの ACL 経由参照モデル
├── events.md           Published Language
├── acl.md              他 BC events → 自 BC モデルへの翻訳ルール
└── repositories.md     EventStore / ReadRepository port
```
