# Events (Published Language)

# コンテキスト

- Delivery BC が公開する DomainEvent の仕様
- 他 BC および横断 Subscriber が購読する際の Published Language として機能
- ADR-010 §10-4 に従い、本ファイルが本 BC の対外契約となる
- 論理モデル `../../domains/events.md` §メッセージイベント (MessageEvent) と整合

# DomainEvent 一覧

すべての本 BC events は `aggregateIdentifier = MessageIdentifier` を持つ。

| Event | 発生条件 (state 遷移) | 主な引数 | 主な購読側 |
|---|---|---|---|
| MessageInitialized | NoMessage → Validated | message: Message (identifier / dispatch / channel / sender / address / content / template? / retryPolicy / timeline) / occurredAt | message-enqueue-subscriber / audit-log-record-subscriber |
| MessageEnqueued | Validated / Scheduled / Throttled / RetryScheduled → Queued | occurredAt | チャネル別 dispatcher (email / sms / push / thirdparty) / dispatch-counter-update-subscriber / audit-log-record-subscriber |
| MessageScheduled | Validated / Throttled → Scheduled | scheduledAt: Instant / occurredAt | dispatch-counter-update-subscriber / audit-log-record-subscriber |
| MessageThrottled | Validated → Throttled | occurredAt | dispatch-counter-update-subscriber / audit-log-record-subscriber |
| MessageSuppressed | Validated → Suppressed (終端) | occurredAt | dispatch-counter-update-subscriber / audit-log-record-subscriber |
| MessageOptedOut | Validated → OptedOut (終端) | occurredAt | dispatch-counter-update-subscriber / audit-log-record-subscriber |
| MessageDispatchingStarted | Queued → Dispatching | occurredAt | audit-log-record-subscriber |
| MessageAttemptRecorded | Dispatching / TransientlyFailed で配送試行記録 | attempt: DeliveryAttempt / nextStatus: DeliveryStatus (Sent / TransientlyFailed / Failed / Exhausted) / occurredAt | message-retry-schedule-subscriber (nextStatus = TransientlyFailed のみ) / dispatch-counter-update-subscriber / caller-webhook-notify-subscriber / audit-log-record-subscriber |
| MessageSent | Dispatching → Sent (`MessageAttemptRecorded(nextStatus=Sent)` の上位 alias、purchasing 側が状態のみ識別したい場合に使用) | attempt: DeliveryAttempt / occurredAt | dispatch-counter-update-subscriber / audit-log-record-subscriber |
| MessageDelivered | Sent → Delivered | at: Instant / occurredAt | dispatch-counter-update-subscriber / caller-webhook-notify-subscriber / audit-log-record-subscriber |
| MessageBounced | Sent → Bounced (終端) | at: Instant / occurredAt | suppression-list-auto-update-subscriber (HardBounce 判定) / dispatch-counter-update-subscriber / caller-webhook-notify-subscriber / audit-log-record-subscriber |
| MessageRead | Delivered → Read | at: Instant / occurredAt | caller-webhook-notify-subscriber / audit-log-record-subscriber |
| MessageClicked | Delivered / Read → Clicked (終端) | at: Instant / occurredAt | caller-webhook-notify-subscriber / audit-log-record-subscriber |
| MessageFailed | Dispatching / TransientlyFailed → Failed (終端、`MessageAttemptRecorded(nextStatus=Failed)` に伴う上位 alias) | attempt: DeliveryAttempt / occurredAt | dispatch-counter-update-subscriber / caller-webhook-notify-subscriber / audit-log-record-subscriber |
| MessageExhausted | TransientlyFailed → Exhausted (終端、`MessageAttemptRecorded(nextStatus=Exhausted)` に伴う上位 alias) | attempt: DeliveryAttempt / occurredAt | dispatch-counter-update-subscriber / caller-webhook-notify-subscriber / audit-log-record-subscriber |
| MessageCancelled | 非終端 → Cancelled | occurredAt | dispatch-counter-update-subscriber / audit-log-record-subscriber |
| MessageRetryScheduled | TransientlyFailed → RetryScheduled | nextRetryAt: Instant / occurredAt | message-enqueue-subscriber / audit-log-record-subscriber |

> 注: 本 BC の Published Language は論理モデル (`../../domains/events.md`) と一致させ、event 名を `MessageEnqueued` に統一する。購読側が状態名で参照する場合に用いられていた `MessageQueued` という補助名は本 BC では公開しない (envelope `eventType` 文字列は `MessageEnqueued` のみ)。状態フェーズ名としての `Queued` (`MessageState.Queued`) は集約内部の表現として `message.md` で扱う。

> 注: 論理モデル (`../../domains/events.md`) では `MessageSent` / `MessageFailed` / `MessageExhausted` を独立 event として定義せず、すべて `MessageAttemptRecorded(attempt, nextStatus)` の `nextStatus` で表現している。本 BC の Published Language もこれに準拠し、購読側は `MessageAttemptRecorded` の `nextStatus` フィルタ (`Sent` / `Failed` / `Exhausted`) で識別する。本 events.md の上記表における `MessageSent` / `MessageFailed` / `MessageExhausted` は、購読側 BC の ACL ドキュメントが状態遷移を読み解く際の論理単位として記す (実際の wire-format 上の event 種別文字列は `MessageAttemptRecorded` 単一)。

# 共通エンベロープ

すべての DomainEvent は以下の共通フィールドを持つ envelope に包んで発行する。

| フィールド名 | 論理名 | 型 | 保持数 | 備考 |
| - | - | - | - | - |
| eventIdentifier | イベント識別子 | EventIdentifier | 1 | 重複排除キー |
| aggregateIdentifier | 集約識別子 | MessageIdentifier | 1 | |
| aggregateType | 集約種別 | 文字列 | 1 | 固定値 `Message` |
| sequenceNumber | 集約内連番 | 整数 | 1 | 1 起点、楽観的並行制御に使用 |
| eventType | イベント種別 | 文字列 | 1 | 例: `MessageInitialized` / `MessageEnqueued` / `MessageAttemptRecorded` |
| occurredAt | 発生時刻 | Instant | 1 | UTC |
| eventVersion | イベントバージョン | 整数 | 1 | 1 以上、初期値は 1 |
| payload | ペイロード | (各 Event 固有の引数) | 1 | 上記 Event 一覧の引数 |

# Pub/Sub トピック・ルーティング

| トピック | 発行元 | 用途 |
|---|---|---|
| `domain-events` | outbox-publisher | 全 DomainEvent (横断 Subscriber および BC 跨ぎ Subscriber 用) |
| `channel.email` | outbox-publisher (`MessageEnqueued` を `address.channel = Email` でフィルタ) | email-dispatcher が購読 |
| `channel.sms` | 同上 (`address.channel = SMS`) | sms-dispatcher が購読 |
| `channel.push` | 同上 (`address.channel = PushFCM` または `PushAPNs`) | push-dispatcher が購読 |
| `channel.thirdparty` | 同上 (`address.channel = LINE` または `Slack`) | thirdparty-dispatcher が購読 |

`MessageEnqueued` は outbox-publisher 経由で `domain-events` および対応する `channel.{channel}` トピックの両方に publish される (ADR-009 §9-7 横断インフラ層)。

# 互換性方針

- 必須フィールドの削除・rename は破壊的変更とみなし ADR を必須とする
- optional フィールドの追加は非破壊
- enum variant の追加は非破壊 (購読側は未知 variant を `Unknown` として扱える設計を要求)
- `nextStatus` enum (DeliveryStatus) への variant 追加は非破壊だが、追加 variant に依存する購読側の挙動は別途定義する
- payload 構造の意味変更 (例: 同名フィールドの単位変更) は破壊的変更

詳細な互換性管理 (envelope バージョニング、JSON Schema での明示) は別 ADR で確定する。

# 内部 ACL からの参照

本 BC events を購読する他 BC の ACL 翻訳ルールは、購読側 BC の `acl.md` を参照する。本 BC の events 自体には他 BC への参照は含めない。

| 購読 BC | 購読 events | 用途 |
|---|---|---|
| Dispatch BC | MessageInitialized / MessageEnqueued / MessageSuppressed / MessageOptedOut / MessageScheduled / MessageThrottled / MessageDelivered / MessageBounced / MessageRead / MessageClicked / MessageCancelled / MessageAttemptRecorded (`nextStatus = Sent / Failed / Exhausted`) | dispatch-counter-update-subscriber が `MessageDispatch.RecordMessageOutcome` で counters を更新 |
| SuppressionAndOptOut BC | MessageBounced | suppression-list-auto-update-subscriber が HardBounce 判定で `AddSuppressionEntry` を発行 |
| CallerManagement BC | MessageDelivered / MessageBounced / MessageRead / MessageClicked / MessageAttemptRecorded (`nextStatus = Failed / Exhausted`) | caller-webhook-notify-subscriber が Caller 設定済み Webhook URL に通知発信 |

横断 Subscriber:

| Subscriber | 購読 events | 用途 |
|---|---|---|
| audit-log-record-subscriber | 全 events | 監査ログ記録 |

# 関連

- ADR-009 §9-7: Subscriber 配置と purchasing 関係
- ADR-010 §10-4: Published Language + 受信 BC ACL
- 論理モデル: `../../domains/events.md` §メッセージイベント
- 本 BC の集約定義: `message.md`
