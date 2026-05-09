# Events (Published Language)

# コンテキスト

- Dispatch BC が公開する DomainEvent の仕様
- 他 BC および横断 Subscriber が購読する際の Published Language として機能
- ADR-010 §10-4 に従い、本ファイルが本 BC の対外契約となる
- 本 BC は MessageDispatch 集約 1 つを所有し、その状態遷移を表す `MessageDispatchEvent` の variant を発行する

# DomainEvent 一覧

論理モデル (`../../domains/events.md` §メッセージ送信イベント) と整合。

| Event | 発生条件 | 主な引数 | 主な購読側 |
|---|---|---|---|
| MessageDispatchReceived | NoDispatch → Received (新規受領) | identifier / requestIdentity / priority / payload / intendedAddresses (1..N) / schedule (0..1) / occurredAt | audit-log-record-subscriber, dispatch-validation-expansion-service |
| MessageDispatchValidationStarted | Received → Validating | identifier / occurredAt | audit-log-record-subscriber |
| MessageDispatchRejected | Validating → Rejected | identifier / reason (RejectionReason) / occurredAt | audit-log-record-subscriber, caller-webhook-notify-subscriber |
| MessageDispatchExpansionStarted | Validating → Expanding | identifier / occurredAt | audit-log-record-subscriber |
| MessageDispatchExpanded | Expanding → Expanded | identifier / messageIdentifiers (MessageIdentifier, 1..N) / occurredAt | audit-log-record-subscriber, caller-webhook-notify-subscriber, message-enqueue-subscriber |
| MessageDispatchCancelled | 非終端 → Cancelled | identifier / reason (CancellationReason) / occurredAt | audit-log-record-subscriber, caller-webhook-notify-subscriber, message-cascade-cancel-subscriber |
| MessageDispatchCounterUpdated | counters の更新 | identifier / newCounters (ExpandedCounters) / occurredAt | audit-log-record-subscriber |
| MessageDispatchCompleted | Expanded → Completed (inFlight = 0 到達) | identifier / occurredAt | audit-log-record-subscriber, caller-webhook-notify-subscriber |

# Outcome 記録 events に関する補足

`MessageDispatchCounterUpdated` と `MessageDispatchCompleted` は、`dispatch-counter-update-subscriber` (本 BC 所属) が Delivery BC の Message 状態遷移イベントを `MessageDispatch.RecordMessageOutcome` コマンドへ翻訳した結果として発行される。

論理モデル (`../../domains/message-dispatch.md` §Decider) に従い、`RecordMessageOutcome` コマンドは以下の events を返す:

- 通常: `[MessageDispatchCounterUpdated(newCounters)]` の 1 件
- `newCounters.isComplete() = true` の場合: `[MessageDispatchCounterUpdated(newCounters), MessageDispatchCompleted]` の 2 件 (atomic に追記)

タスク説明にある「MessageDispatchOutcomeRecorded」という概念は、本 BC では上記 2 種の組み合わせ (`MessageDispatchCounterUpdated` + 場合によって `MessageDispatchCompleted`) として表現される。本 BC では「Outcome 記録」という単一 event 名は採用せず、論理モデルの粒度 (counters 更新 / 完了到達 を別 event) を維持する。

# 共通エンベロープ

すべての DomainEvent は以下の共通フィールドを持つ envelope に包んで発行する。

| フィールド名 | 論理名 | 型 | 保持数 | 備考 |
| - | - | - | - | - |
| eventIdentifier | イベント識別子 | EventIdentifier | 1 | 重複排除キー |
| aggregateIdentifier | 集約識別子 | MessageDispatchIdentifier | 1 | |
| aggregateType | 集約種別 | 文字列 | 1 | 固定値 `MessageDispatch` |
| sequenceNumber | 集約内連番 | 整数 | 1 | 1 起点、楽観的並行制御に使用 |
| eventType | イベント種別 | 文字列 | 1 | 例: `MessageDispatchReceived` |
| occurredAt | 発生時刻 | Instant | 1 | UTC |
| eventVersion | イベントバージョン | 整数 | 1 | 1 以上。スキーマ進化用、初期値は 1 |
| payload | ペイロード | (各 Event 固有の引数) | 1 | 上記 Event 一覧の引数 |

論理モデル (`../../domains/events.md` §ドメインイベント) の共通基底と整合。

# 各 event の payload 詳細

## MessageDispatchReceived

| フィールド名 | 論理名 | 型 | 保持数 | 備考 |
| - | - | - | - | - |
| requestIdentity | 依頼識別 | RequestIdentity | 1 | (caller, idempotencyKey) の組 |
| priority | 優先度 | DispatchPriority | 1 | High / Normal / Low |
| payload | 配信ペイロード | DispatchPayload | 1 | DirectContent または TemplateBound |
| intendedAddresses | 宛先 | Address | 1..N | チャネル別 variant |
| schedule | スケジュール | Schedule | 0..1 | 予約配信時のみ |

## MessageDispatchValidationStarted

| フィールド名 | 論理名 | 型 | 保持数 | 備考 |
| - | - | - | - | - |
| (追加 payload なし) | - | - | - | envelope のみ |

## MessageDispatchRejected

| フィールド名 | 論理名 | 型 | 保持数 | 備考 |
| - | - | - | - | - |
| reason | 拒否理由 | RejectionReason | 1 | BC ごと独自定義 (Shared Kernel に含めない、ADR-010 §10-3) |

## MessageDispatchExpansionStarted

| フィールド名 | 論理名 | 型 | 保持数 | 備考 |
| - | - | - | - | - |
| (追加 payload なし) | - | - | - | envelope のみ |

## MessageDispatchExpanded

ADR-012 §12-1 に従い、payload は展開後 Message の識別子一覧のみを含める。Message の仕様 (channel / sender / address / content / templateBinding / schedule) は本 BC の `MessageDispatchReadRepository.findExpandedMessageSpec` で取得する経路に分離する。

| フィールド名 | 論理名 | 型 | 保持数 | 備考 |
| - | - | - | - | - |
| messageIdentifiers | 展開後 Message 識別子一覧 | MessageIdentifier | 1..N | 展開時に Dispatch BC が採番した Message 識別子。`intendedAddresses` の件数に一致 |

## MessageDispatchCancelled

| フィールド名 | 論理名 | 型 | 保持数 | 備考 |
| - | - | - | - | - |
| reason | キャンセル理由 | CancellationReason | 1 | BC ごと独自定義 (Shared Kernel に含めない、ADR-010 §10-3) |

## MessageDispatchCounterUpdated

| フィールド名 | 論理名 | 型 | 保持数 | 備考 |
| - | - | - | - | - |
| newCounters | 新配信集計 | ExpandedCounters | 1 | total / succeeded / failed / filtered / inFlight / lastAggregatedAt |

## MessageDispatchCompleted

| フィールド名 | 論理名 | 型 | 保持数 | 備考 |
| - | - | - | - | - |
| (追加 payload なし) | - | - | - | envelope のみ。`MessageDispatchCounterUpdated` 直後に発行され、状態は CompletedCounters へ昇格する |

# 互換性方針

- 必須フィールドの削除・rename は破壊的変更とみなし ADR を必須とする。
- optional フィールドの追加は非破壊。
- enum variant の追加は非破壊 (購読側は未知 variant を `Unknown` として扱える設計を要求)。
- payload 構造の意味変更 (例: 同名フィールドの単位変更) は破壊的変更。
- `MessageDispatchExpanded.messageIdentifiers` の件数は `intendedAddresses` 件数と一致する不変条件として固定 (ADR-012 §12-1)。
- `priority` の variant 集合 (High / Normal / Low) は Outbox publisher の topic ルーティング (`dispatch.high` / `dispatch.normal` / `dispatch.low`) と直接対応するため、variant 削除は破壊的変更。

詳細な互換性管理 (envelope バージョニング、JSON Schema での明示) は別 ADR で確定する (ADR-010 §後続項目)。

# 内部 ACL からの参照

本 BC events を購読する他 BC の ACL 翻訳ルールは、購読側 BC の `acl.md` を参照する。本 BC の events 自体には他 BC への参照は含めない。

本 BC events を購読する他 BC は以下:

- CallerManagement BC の `caller-webhook-notify-subscriber` (`MessageDispatchExpanded` / `MessageDispatchRejected` / `MessageDispatchCancelled` / `MessageDispatchCompleted`)
- Delivery BC の `message-cascade-cancel-subscriber` (`MessageDispatchCancelled`)

これらの翻訳ルールはそれぞれ受信側 BC の `acl.md` で定義する。

# 関連

- 論理モデル: `../../domains/events.md` §メッセージ送信イベント
- ADR-009 §9-7: `dispatch-validation-expansion-service` / `dispatch-counter-update-subscriber` (本 BC 内 Subscriber)
- ADR-010 §10-4: Published Language + 受信 BC ACL
- ADR-012 §12-1: `MessageDispatchExpanded` payload 軽量化 (`messageIdentifiers` のみ) と `MessageDispatchReadRepository.findExpandedMessageSpec` の新規追加
