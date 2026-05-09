# メッセージ (Message)

# コンテキスト

- Delivery BC が所有する集約
- Caller からの送信指示 (MessageDispatch) を Dispatch BC が展開して生成する個別の通知メッセージ
- 1 件の Message は 1 つの宛先 (Address) に対する 1 つの配信単位を表す
- 単一の集約として扱い、チャネルごとの差分は値オブジェクト (`Sender` / `Address` / `Content`) の variant 型で吸収する
- ライフサイクル: NoMessage → Validated → (Queued / Scheduled / Throttled / Suppressed / OptedOut) → (Sent / Delivered / Read / Clicked / Bounced / Failed / Exhausted / Cancelled / TransientlyFailed / RetryScheduled / Dispatching) の状態機械

# 集約

## Message

論理モデル (`../../domains/message.md` §メッセージ) と完全一致する。本 BC では論理モデルの仕様をそのまま実装する。

### フィールド

| フィールド名 | 論理名 | 型 | 保持数 | 備考 |
| - | - | - | - | - |
| identifier | 識別子 | MessageIdentifier | 1 | |
| dispatch | 送信指示 | MessageDispatchIdentifier | 1 | 派生元の MessageDispatch への参照 (Dispatch BC の集約識別子) |
| channel | チャネル | Channel | 1 | Email / SMS / PushFCM / PushAPNs / LINE / Slack |
| sender | 送り主 | Sender | 1 | variant 型 VO。`channel` に対応する variant を保持する |
| address | 宛先 | Address | 1 | variant 型 VO。`channel` に対応する variant を保持する |
| content | コンテンツ | Content | 1 | variant 型 VO。レンダリング済みコンテンツ |
| template | テンプレート | TemplateIdentifier | 0..1 | TemplateManagement BC の集約識別子 |
| retryPolicy | リトライポリシー | RetryPolicy | 1 | 展開時にスナップショット |
| state | 状態 | MessageState | 1 | |
| timeline | タイムライン | Timeline | 1 | createdAt / updatedAt |

### 不変条件

- `dispatch` は必須。Message は MessageDispatch の展開を介してのみ生成される
- `channel` と `sender.channel` / `address.channel` / `content.channel` がすべて一致する (チャネル整合性)
- `template` が指定される場合、参照元 MessageDispatch の `payload.template` と一致 (boundary 検証は Dispatch BC の展開時に実施)
- `retryPolicy` は Message 生成時に固定され、以降変更されない (snapshot)

# 値オブジェクト

論理モデル (`../../domains/message.md` §値オブジェクト) で定義された以下を本 BC で使用する。

| 値オブジェクト | 役割 | 一次ソース |
|---|---|---|
| MessageIdentifier | Message の識別子 (Shared Kernel の Identifier 基底に従う) | `../../domains/message.md` §メッセージ識別子 |
| Channel | 通知チャネル (Shared Kernel) | `../_shared-kernel/channel.md` |
| MessageState | 配信ライフサイクル状態 (variant 型) | `../../domains/message.md` §状態 |
| DeliveryStatus | 状態 variant 名の軽量 enum (検索条件・ログ用) | `../../domains/message.md` §状態フェーズ |
| ClickConfirmation | Clicked variant の確認情報 | `../../domains/message.md` §クリック確認 |
| Sender (variant 型) | 送り主 (EmailSender / SMSSender / PushSender / LineSender / SlackSender) | `../../domains/message.md` §送り主 |
| Address (variant 型) | 宛先 (EmailAddress / SMSPhoneNumber / FCMRegistrationToken / APNsDeviceToken / LineRecipient / SlackRecipient) | `../../domains/message.md` §宛先 |
| Content (variant 型) | コンテンツ (EmailContent / SMSContent / PushContent / LineContent / SlackContent) | `../../domains/message.md` §コンテンツ |
| DeliveryAttempt | 1 回の配送試行 | `../../domains/message.md` §配信試行 |
| AttemptOutcome (variant 型) | 試行結果 (SuccessOutcome / FailureOutcome) | `../../domains/message.md` §試行結果 |
| RetryPolicy | 再試行戦略 (snapshot) | `../../domains/message.md` §リトライポリシー |
| BackoffStrategy | バックオフ戦略 (Exponential / Linear / Fixed) | `../../domains/message.md` §バックオフ戦略 |
| ProviderName | 通知プロバイダー (SendGrid / Plivo / FCM / APNs / LineMessagingAPI / Slack) | `../../domains/message.md` §プロバイダー名 |
| ProviderMessageIdentifier | プロバイダー固有の追跡識別子 | `../../domains/message.md` §プロバイダーメッセージ識別子 |
| Criteria | 検索条件 | `../../domains/message.md` §検索条件 |
| MessageDecideError | Decider のエラー値 (BC ごと独自定義、Shared Kernel に含めない) | `../../domains/message.md` §decide エラー |

# 状態 (MessageState)

論理モデル (`../../domains/message.md` §状態) と完全一致する。各 variant は固有のフィールドを持ち、illegal state を構造的に排除する。

| variant | 保持フィールド | 区分 | 終端 | 備考 |
| - | - | - | - | - |
| NoMessage | - | - | | 集約イベント未発生 (`initialState`) |
| Validated | - | 受付 | | チャネル別の宛先形式検証を通過、初期状態 |
| Rejected | reason: RejectionReason | 受付 | ✓ | 宛先形式検証に失敗 |
| Suppressed | - | 配送前フィルタ | ✓ | サプレッションリストにヒット |
| OptedOut | - | 配送前フィルタ | ✓ | ユーザーが購読停止 |
| Throttled | - | 配送前フィルタ | | レート制限・QuietHours で保留中 |
| Scheduled | scheduledAt: Instant | スケジュール | | 予約送信時刻待ち |
| RetryScheduled | attempts: DeliveryAttempt (1..N), nextRetryAt: Instant | スケジュール | | TransientlyFailed 後の再試行待ち |
| Cancelled | - | スケジュール | ✓ | 明示的にキャンセル |
| Queued | - | 配送実行 | | ワーカー待ちキュー投入済み |
| Dispatching | - | 配送実行 | | プロバイダー API 呼び出し中 |
| Sent | attempts: DeliveryAttempt (1..N) | 配送実行 | | プロバイダーが受領 |
| Delivered | attempts: DeliveryAttempt (1..N), deliveredAt: Instant | 到達確認 | | エンドポイント到達確認 |
| Read | attempts: DeliveryAttempt (1..N), deliveredAt: Instant, readAt: Instant | 到達確認 | | 既読 |
| Clicked | attempts: DeliveryAttempt (1..N), confirmation: ClickConfirmation | 到達確認 | ✓ | リンククリック |
| TransientlyFailed | attempts: DeliveryAttempt (1..N) | 失敗 | | リトライ対象 |
| Bounced | attempts: DeliveryAttempt (1..N), bouncedAt: Instant | 失敗 | ✓ | 配送不能 |
| Failed | attempts: DeliveryAttempt (1..N) | 失敗 | ✓ | 永続失敗 |
| Exhausted | attempts: DeliveryAttempt (1..N) | 失敗 | ✓ | リトライ上限到達 (attempts.length = retryPolicy.maxAttempts) |

# Decider

論理モデル (`../../domains/message.md` §Decider) を参照する。コマンド・成功時イベント・事前条件違反エラーの対応は論理モデルが一次ソース。

## コマンド一覧と Decider テーブル

| コマンド | 事前条件 (state variant) | 成功時イベント | 事前条件違反時 |
| - | - | - | - |
| Initialize(...) | NoMessage | MessageInitialized(...) | AlreadyInitialized |
| Reject(reason) | Validated | MessageRejected(reason) | InvalidStateForCommand |
| Suppress | Validated | MessageSuppressed | InvalidStateForCommand |
| OptOut | Validated | MessageOptedOut | InvalidStateForCommand |
| Throttle | Validated | MessageThrottled | InvalidStateForCommand |
| Schedule | Validated / Throttled で schedule != 未指定 | MessageScheduled(scheduledAt) | InvalidStateForCommand |
| Enqueue | Validated / Scheduled / Throttled / RetryScheduled | MessageEnqueued | InvalidStateForCommand |
| Retry(nextRetryAt) | TransientlyFailed | MessageRetryScheduled(nextRetryAt) | InvalidStateForCommand |
| StartDispatching | Queued | MessageDispatchingStarted | InvalidStateForCommand |
| RecordAttempt(attempt) | Dispatching / TransientlyFailed | MessageAttemptRecorded(attempt, nextStatus) | InvalidStateForCommand。nextStatus は `MessageState.afterAttempt` で算出 |
| MarkAsDelivered(at) | Sent | MessageDelivered(at) | InvalidStateForCommand |
| MarkAsRead(at) | Delivered | MessageRead(at) | InvalidStateForCommand |
| MarkAsClicked(at) | Delivered / Read | MessageClicked(at) | InvalidStateForCommand |
| MarkAsBounced(at) | Sent | MessageBounced(at) | InvalidStateForCommand |
| Cancel | 非終端 state | MessageCancelled | InvalidStateForCommand (state 終端時) |

`MessageAttemptRecorded` の `nextStatus` には `Sent` / `TransientlyFailed` / `Failed` / `Exhausted` のいずれかが入る (`MessageState.afterAttempt` の純粋関数で決定される)。本 BC は events として `MessageAttemptRecorded` を発行し、購読側 (message-retry-schedule-subscriber 等) が `nextStatus` でフィルタする。

## evolve

論理モデル (`../../domains/message.md` §evolve) を参照する。各 evolve は対象 Message variant の `timeline` を `withUpdated(event.occurredAt)` する。

## initialState / isTerminal

- initialState: `NoMessage`
- isTerminal: `Rejected` / `Suppressed` / `OptedOut` / `Cancelled` / `Clicked` / `Bounced` / `Failed` / `Exhausted` のいずれか

これらの状態に到達した Message には以降コマンドを投げられない。

# 仕様 (Specification)

| 仕様名 | 役割 | 一次ソース |
|---|---|---|
| MessageReadyToSendSpec | Message が送信可能な状態かを判定 | `../../domains/message.md` §送信可能仕様 |
| RetryAllowedSpec | Message が再試行可能かを判定 | `../../domains/message.md` §リトライ可能仕様 |

# Shared Kernel 利用

| 利用箇所 | Shared Kernel 型 |
|---|---|
| MessageIdentifier の基底 | `Identifier` (`../_shared-kernel/identifier.md`) |
| timeline フィールド / DeliveryAttempt.attemptedAt / 各 state の Instant フィールド | `Instant` / `Timeline` (`../_shared-kernel/instant-and-timeline.md`) |
| channel フィールド / Sender / Address / Content variant の対応チャネル | `Channel` (`../_shared-kernel/channel.md`) |
| 入力検証 | `ValidationError` (`../_shared-kernel/validation-error.md`) |

# 関連

- 論理モデル: `../../domains/message.md` (一次ソース)
- ADR-009 §9-7: Delivery BC の 8 サービス定義
- ADR-010 §10-2: BC ごとモデル独立 (本 BC は論理モデル一致)
- ADR-001: Pure Event Sourcing + Outbox + Pub/Sub
