# Anti-Corruption Layer (ACL)

# コンテキスト

本ファイルは CallerManagement BC が **受信側** として、他 BC events を本 BC モデルへ翻訳するルールを記述する (ADR-010 §10-4 / §10-5)。

本 BC で他 BC events を購読する Subscriber は **`caller-webhook-notify-subscriber`** の 1 種のみ。本 Subscriber の責務は、Delivery BC events と Dispatch BC events を Caller の Webhook URL に署名付き HTTP POST で外部通知することにある。

本 ACL の特徴:

- 通常の ACL は「他 BC events → 自 BC 集約への書き戻し」の翻訳を扱うが、本 BC の `caller-webhook-notify-subscriber` は **集約への書き戻しを行わない** (Caller 集約の状態は他 BC events を受けても変化しない)。
- 翻訳の本質は「他 BC events → Caller の Webhook 通知 payload (外部 HTTP POST の body) への射影」であり、本 BC のドメインモデルには書き込まない side-effect-only な ACL となる。
- 本 ACL は「他 BC events を本 BC で扱う際の **Caller 通知 payload schema** および **CallerIdentifier の解決経路**」を定義する。

# 購読対象 events

`caller-webhook-notify-subscriber` は以下の 10 種の他 BC events を購読する (`../../subscribers/caller-webhook-notify.md` 参照)。

## Delivery BC events

| 送信側 event | フィルタ条件 | 一次ソース |
|---|---|---|
| MessageDelivered | なし | `../delivery/events.md` |
| MessageRead | なし | `../delivery/events.md` |
| MessageClicked | なし | `../delivery/events.md` |
| MessageBounced | なし | `../delivery/events.md` |
| MessageAttemptRecorded | `nextStatus IN (Failed, Exhausted)` のときのみ | `../delivery/events.md` |

> 注: `MessageAttemptRecorded` は配送試行ごとに発行されるが、Caller 通知としては「永続失敗 / リトライ上限到達」のみが意味を持つため `nextStatus = Failed` または `Exhausted` のときのみ通知対象。中間状態 (`Sent` / `TransientlyFailed`) は通知しない。論理モデルでは `MessageFailed` / `MessageExhausted` として表現される概念は、Delivery BC の Published Language では `MessageAttemptRecorded(nextStatus=Failed)` / `MessageAttemptRecorded(nextStatus=Exhausted)` に統合されている (`../../domains/events.md` § MessageEvent 注記)。

## Dispatch BC events

| 送信側 event | フィルタ条件 | 一次ソース |
|---|---|---|
| MessageDispatchExpanded | なし | `../dispatch/events.md` |
| MessageDispatchRejected | なし | `../dispatch/events.md` |
| MessageDispatchCancelled | なし | `../dispatch/events.md` |
| MessageDispatchCompleted | なし | `../dispatch/events.md` |

# CallerIdentifier の解決経路

各 event の `aggregateIdentifier` から CallerIdentifier への解決経路を以下に示す。

## Delivery BC events (Message 系)

| 送信側 event | aggregateIdentifier | CallerIdentifier への解決 |
|---|---|---|
| MessageDelivered / MessageRead / MessageClicked / MessageBounced / MessageAttemptRecorded | MessageIdentifier | (1) Delivery BC の `MessageEventStore.load(messageIdentifier)` で Message state を復元し、`state.dispatch` (MessageDispatchIdentifier) を取得 → (2) Dispatch BC の `MessageDispatchEventStore.load(dispatchIdentifier)` で MessageDispatch state を復元し、`state.requestIdentity.caller` (CallerIdentifier) を取得 |

## Dispatch BC events (MessageDispatch 系)

| 送信側 event | aggregateIdentifier | CallerIdentifier への解決 |
|---|---|---|
| MessageDispatchExpanded / MessageDispatchRejected / MessageDispatchCancelled / MessageDispatchCompleted | MessageDispatchIdentifier | Dispatch BC の `MessageDispatchEventStore.load(dispatchIdentifier)` で MessageDispatch state を復元し、`state.requestIdentity.caller` (CallerIdentifier) を取得 |

> 注: 本 ACL は他 BC の EventStore (`MessageEventStore` / `MessageDispatchEventStore`) を read 経路で参照する。これは ADR-010 §10-5 の依存方向ルール (`受信BC.acl` は `他BC.events` のみ依存可) において、events package の型定義に加えて events 復元 port を BC 境界をまたいで利用するパターンとなる。本 BC の `acl/` package は他 BC の `events/` package のみを `build-depends` し、他 BC の EventStore port は本 BC の `crier-caller-management-infra` で adapter 実装を提供する形を取る (詳細は infrastructure 層の責務、本ファイルの範囲外)。

## CallerIdentifier 解決失敗時の挙動

- Message / MessageDispatch のいずれかが復元できない (events が空 / 削除済み) 場合: 警告ログ + ack して終了 (HTTP 呼び出しなし)
- 復元できた MessageDispatch state の `requestIdentity.caller` が Caller の権威集約に存在しない場合: `CallerReadRepository.find` が未指定を返却 → 警告ログ + ack
- これら復元失敗は外部通知の取りこぼしを発生させるが、本 BC events (CallerArchived / CallerPiiPurged) より後に Message 系 events が後着するケース (eventual consistency) は許容する

# Caller 通知 payload への射影

各 event を Caller 側の Webhook URL に POST する payload に射影する。

## 共通 envelope (POST Body)

すべての通知は以下の共通 envelope を持つ JSON で送信する。

| フィールド名 | 論理名 | 型 | 保持数 | 備考 |
| - | - | - | - | - |
| eventType | イベント種別 | 文字列 | 1 | 例: `MessageDelivered` / `MessageDispatchCompleted`。送信側 BC events の eventType をそのまま採用 |
| eventIdentifier | イベント識別子 | EventIdentifier | 1 | 送信側 event envelope の eventIdentifier。Caller 側冪等性キー |
| occurredAt | 発生時刻 | Instant | 1 | UTC、ISO 8601 形式 |
| aggregateIdentifier | 集約識別子 | 文字列 | 1 | 送信側 event の aggregateIdentifier (MessageIdentifier または MessageDispatchIdentifier) を文字列化 |
| callerIdentifier | 呼び出し元識別子 | CallerIdentifier | 1 | ACL 解決経路で算出した CallerIdentifier |
| payload | イベント固有 payload | (event 種別ごとに異なる) | 1 | 下記 event ごとの射影ルール |

## HTTP リクエストヘッダ

| ヘッダ名 | 値の射影元 | 備考 |
|---|---|---|
| `Content-Type` | (固定) | `application/json` |
| `X-Crier-Event-Type` | envelope.eventType | event variant 名 |
| `X-Crier-Event-Id` | envelope.eventIdentifier | Caller 側冪等性キー |
| `X-Crier-Signature` | `WebhookConfiguration.sign(body)` | HMAC-SHA256 を hex 表現 (HmacSignature) |

## event ごとの payload 射影

### MessageDelivered → MessageDeliveredPayload

| 通知 payload フィールド | 送信側 event フィールド | 備考 |
|---|---|---|
| at | event.at | 配送完了時刻 |

### MessageRead → MessageReadPayload

| 通知 payload フィールド | 送信側 event フィールド | 備考 |
|---|---|---|
| at | event.at | 既読時刻 |

### MessageClicked → MessageClickedPayload

| 通知 payload フィールド | 送信側 event フィールド | 備考 |
|---|---|---|
| at | event.at | クリック時刻 |

### MessageBounced → MessageBouncedPayload

| 通知 payload フィールド | 送信側 event フィールド | 備考 |
|---|---|---|
| at | event.at | バウンス検知時刻 |

### MessageAttemptRecorded(nextStatus=Failed) → MessageFailedPayload

| 通知 payload フィールド | 送信側 event フィールド | 備考 |
|---|---|---|
| at | event.attempt.attemptedAt | 試行時刻 |
| reason | event.attempt.reason | 失敗理由 (DeliveryAttempt の射影) |

> 注: 通知 envelope の `eventType` は `MessageFailed` を採用 (Delivery BC の `MessageAttemptRecorded` を Caller 視点の `MessageFailed` に射影する)。これは Caller 側 API 契約として「永続失敗の通知」という意味を強調するため。

### MessageAttemptRecorded(nextStatus=Exhausted) → MessageExhaustedPayload

| 通知 payload フィールド | 送信側 event フィールド | 備考 |
|---|---|---|
| at | event.attempt.attemptedAt | 最終試行時刻 |
| attempts | event.attempt.attemptNumber | 試行回数 |

> 注: 通知 envelope の `eventType` は `MessageExhausted` を採用。

### MessageDispatchExpanded → MessageDispatchExpandedPayload

| 通知 payload フィールド | 送信側 event フィールド | 備考 |
|---|---|---|
| expandedCount | event.expandedCount | 展開された Message 件数 |

### MessageDispatchRejected → MessageDispatchRejectedPayload

| 通知 payload フィールド | 送信側 event フィールド | 備考 |
|---|---|---|
| reason | event.reason | RejectionReason の射影 (variant 名 + 詳細) |

### MessageDispatchCancelled → MessageDispatchCancelledPayload

| 通知 payload フィールド | 送信側 event フィールド | 備考 |
|---|---|---|
| reason | event.reason | CancellationReason の射影 (variant 名 + 詳細) |

### MessageDispatchCompleted → MessageDispatchCompletedPayload

| 通知 payload フィールド | 送信側 event フィールド | 備考 |
|---|---|---|
| (なし、envelope のみ) | - | 全 Message が終端到達した完了通知 |

# Webhook 送信判定の事前条件

ACL 翻訳で生成した payload を Caller の WebhookURL に POST するか否かは以下の判定で決定する (`../../subscribers/caller-webhook-notify.md` 参照)。

| 判定 | 動作 |
|---|---|
| `CallerReadRepository.find(callerIdentifier)` が未指定 | 警告ログ + ack (HTTP 呼び出しなし) |
| Caller の `webhook = Disabled` | ack (HTTP 呼び出しなし、Webhook 通知を希望しない Caller を許容) |
| Caller の `state = Archived` かつ `isPurged() = true` (PII Purged 済み) | ack (`webhook = Disabled` への reduce 済みのため上の条件で吸収される) |
| Caller の `webhook = Enabled(configuration)` | `configuration.url` に POST を実行 |

# Caller 集約への書き戻しは行わない

本 ACL は **Caller 集約の状態を変更しない**。`caller-webhook-notify-subscriber` は外部 HTTP POST のみを行い、`CallerEventStore.appends` を呼ばない。

理由:

- 他 BC events (Delivery / Dispatch) は Caller のライフサイクル (Active / Suspended / Archived) と無関係 (Message 配送結果や Dispatch 完了は Caller の状態に影響しない)
- Webhook 送信の成否 (HTTP レスポンス、retry 状況) は本 BC のドメインモデルに含めない
- 通知の送信履歴は audit-log-record-subscriber および外部の Cloud Logging で trace する

書き戻しが必要となるケース (例: Webhook 送信失敗が一定回数を超えた Caller を `Suspended` にするフィードバック制御) は本 ADR / 本 ACL の対象外。将来そのようなフィードバックが必要となった場合、別 ADR で `system-automatic-archive-subscriber` 配下の trigger として `webhook.persistent_failure` 等を起票し、本 ACL とは別経路で実装する。

# CallerArchived / CallerPiiPurged 後の挙動

| 状態 | 通知挙動 |
|---|---|
| Caller が Archived 状態 (PII 未 Purged) | `webhook = Disabled` にユーザーが明示変更している場合のみ通知スキップ。Active 時の Webhook 設定が残存していれば送信を試みる (Caller アーカイブが Webhook 通知を自動停止する設計ではない) |
| Caller が Archived 状態かつ `CallerPiiPurged` 適用済み | `webhook = Disabled` に reduce 済みのため通知スキップ (HTTP 呼び出しなし、ack) |
| Caller が Revoked 状態 | Webhook 設定が残存していれば送信を試みる。`Revoked` は Webhook 通知の停止を意味しない (システム取消であり、運用上は通知を残すケースもある) |

> 注: Archive と Webhook 通知停止の関係は ADR-006 で意図的に分離されている。Caller アーカイブ後も Webhook 通知を希望する運用ケース (アーカイブ時点で進行中だった Dispatch の完了通知を受け取りたい等) を許容するため、`webhook` フィールドの自動 Disabled は行わない。`CallerPiiPurged` 適用後のみ強制的に `Disabled` に reduce される (PII 消去の必然的副作用)。

# 互換性方針

- 送信側 BC events の payload に optional フィールドが追加された場合、本 ACL の射影ルールは未対応フィールドを通知 payload に含めない (forward-compatible)
- 送信側 BC events の必須フィールドが削除・rename された場合、本 ACL の射影ルールは破壊的変更となり ADR を必須とする
- 送信側 BC events の variant 追加 (例: `MessageEvent` への新 variant 追加) は本 ACL では `Unknown` として扱い ack のみ行う (購読対象外として skip)

# 関連

- 本 BC Subscriber: `../../subscribers/caller-webhook-notify.md`
- 送信側 events: `../delivery/events.md` / `../dispatch/events.md`
- ADR-010 §10-4: Published Language + 受信 BC ACL ルール
- ADR-010 §10-5: 依存方向ルール (`送信BC.events ← 受信BC.acl ← 受信BC.domain`)
- ADR-006: Archive と Webhook の関係 (Archive は Webhook 通知を自動停止しない)
- ADR-008: CallerPiiPurged 後の `webhook = Disabled` reduce
