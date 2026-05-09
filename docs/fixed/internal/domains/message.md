# コンテキスト

- メッセージ

# 集約

## メッセージ (Message)

呼び出し元アプリからの送信指示 (MessageDispatch) を展開して生成される個別の通知メッセージを表す集約。
1 件の Message は 1 つの宛先 (Address) に対する 1 つの配信単位を表す。

Message は **単一の集約** であり、チャネルごとの差分は値オブジェクト (`Sender` / `Address` / `Content`) の variant 型で吸収する。集約フィールドの `channel` がそのレコードの対応チャネルを示し、`sender` / `address` / `content` の variant は `channel` と整合する。

### フィールド

| フィールド名 | 論理名 | 型 | 保持数 | 備考 |
| - | - | - | - | - |
| identifier | 識別子 | MessageIdentifier | 1 | |
| dispatch | 送信指示 | MessageDispatchIdentifier | 1 | 派生元の MessageDispatch への参照 |
| channel | チャネル | Channel | 1 | Email / SMS / PushFCM / PushAPNs / LINE / Slack |
| sender | 送り主 | Sender | 1 | variant 型 VO。`channel` に対応する variant を保持する |
| address | 宛先 | Address | 1 | variant 型 VO。`channel` に対応する variant を保持する |
| content | コンテンツ | Content | 1 | variant 型 VO。レンダリング済みコンテンツ |
| template | テンプレート | TemplateIdentifier | 0..1 | |
| retryPolicy | リトライポリシー | RetryPolicy | 1 | 展開時にスナップショット |
| state | 状態 | MessageState | 1 | |
| timeline | タイムライン | Timeline | 1 | |

### 不変条件

- `dispatch` は必須。Message は MessageDispatch の展開を介してのみ生成される
- `channel` と `sender.channel` / `address.channel` / `content.channel` がすべて一致する (チャネル整合性)
- `template` が指定される場合、参照元 MessageDispatch の `payload.template` と一致 (boundary 検証)
- `retryPolicy` は Message 生成時に固定され、以降変更されない (snapshot)

### Decider

Message 集約は **Decider パターン** で表現される。`decide` (コマンドからイベントを決定) と `evolve` (イベントで状態を更新) の 2 つの純粋関数で構成され、**Pure Event Sourcing** で永続化される。

#### コマンド (MessageCommand)

| variant | 引数 | 意味 |
| - | - | - |
| Initialize | Message 集約の fields (identifier / dispatch / channel / sender / address / content / template? / retryPolicy / timeline。state は省略され Validated に固定) | Dispatch 展開時の生成 |
| Reject | reason: RejectionReason | 検証失敗で拒否 |
| Suppress | - | SuppressionList ヒット |
| OptOut | - | OptedOut 検出 |
| Throttle | - | レート制限 / QuietHours |
| Schedule | - | 予約配信時刻待ち (state.schedule が必要) |
| Enqueue | - | キューへ投入 |
| Retry | nextRetryAt: Instant | リトライ予約 |
| StartDispatching | - | プロバイダー API 呼び出し開始 |
| RecordAttempt | attempt: DeliveryAttempt | 配送試行を記録 |
| MarkAsDelivered | at: Instant | Webhook で Delivered 確認 |
| MarkAsRead | at: Instant | Webhook で Read 確認 |
| MarkAsClicked | at: Instant | Webhook で Clicked 確認 |
| MarkAsBounced | at: Instant | Webhook で Bounced 確認 |
| Cancel | - | 個別または Dispatch 連鎖キャンセル |

#### イベント (MessageEvent)

`events.md` の `MessageEvent` を参照。

#### decide

`decide` は受け取った MessageCommand と現在の MessageState から発生すべき MessageEvent のリストを決定する純粋関数。事前条件を満たさないコマンドが渡された場合は `MessageDecideError` を返す。

| コマンド | 事前条件 (MessageState variant) | 成功時イベント | 事前条件違反時 |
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
| RecordAttempt(attempt) | Dispatching / TransientlyFailed | MessageAttemptRecorded(attempt, nextStatus) | InvalidStateForCommand。nextStatus は `DeliveryStatus.afterAttempt` で算出 |
| MarkAsDelivered(at) | Sent | MessageDelivered(at) | InvalidStateForCommand |
| MarkAsRead(at) | Delivered | MessageRead(at) | InvalidStateForCommand |
| MarkAsClicked(at) | Delivered / Read | MessageClicked(at) | InvalidStateForCommand |
| MarkAsBounced(at) | Sent | MessageBounced(at) | InvalidStateForCommand |
| Cancel | 非終端 state | MessageCancelled | InvalidStateForCommand (state 終端時) |

#### evolve

`evolve` は MessageState とイベントから次の MessageState を決定する純粋関数。失敗ケースは持たない。

| イベント | state 遷移 |
| - | - |
| MessageInitialized(...) | NoMessage → Validated |
| MessageRejected(reason) | Validated → Rejected(reason) |
| MessageSuppressed | Validated → Suppressed |
| MessageOptedOut | Validated → OptedOut |
| MessageThrottled | Validated → Throttled |
| MessageScheduled(scheduledAt) | Validated / Throttled → Scheduled(scheduledAt) |
| MessageRetryScheduled(nextRetryAt) | TransientlyFailed(attempts) → RetryScheduled(attempts, nextRetryAt) |
| MessageEnqueued | Validated / Scheduled / Throttled / RetryScheduled → Queued |
| MessageDispatchingStarted | Queued → Dispatching |
| MessageAttemptRecorded(attempt, nextStatus) | nextStatus に応じて遷移先 variant が決まる (Sent / TransientlyFailed / Failed / Exhausted のいずれか)。attempts は対象 variant に追加される |
| MessageDelivered(at) | Sent(attempts) → Delivered(attempts, at) |
| MessageRead(at) | Delivered(attempts, deliveredAt) → Read(attempts, deliveredAt, at) |
| MessageClicked(at) | Delivered(attempts, deliveredAt) → Clicked(attempts, ClickConfirmation { deliveredAt, readAt = 未指定, clickedAt = at })、Read(attempts, deliveredAt, readAt) → Clicked(attempts, ClickConfirmation { deliveredAt, readAt, clickedAt = at }) |
| MessageBounced(at) | Sent(attempts) → Bounced(attempts, at) |
| MessageCancelled | 非終端 state → Cancelled |

すべての evolve は対象 Message variant の `timeline` を `withUpdated(event.occurredAt)` する。

#### initialState

`NoMessage`。`MessageInitialized` イベントが evolve されるまでこの値。

#### isTerminal

state variant が以下のいずれかのとき true:
- `Rejected`
- `Suppressed`
- `OptedOut`
- `Cancelled`
- `Clicked`
- `Bounced`
- `Failed`
- `Exhausted`

これらの状態に到達した Message には以降コマンドを投げられない。

# 値オブジェクト

## メッセージ識別子 (MessageIdentifier)

メッセージを一意に識別する値。

| フィールド名 | 論理名 | 型 | 保持数 | 備考 |
| - | - | - | - | - |
| value | 値 | ULID | 1 | |

### 振る舞い

| メソッド名 | 引数 | 戻り値 | 区分 | 事前条件 | 事後条件 | 説明 |
| - | - | - | - | - | - | - |
| generate | - | MessageIdentifier | ファクトリ | - | - | 新規 ULID で生成 (失敗しない) |
| from | value: 文字列 | MessageIdentifier | ファクトリ | - | - | ULID 形式検証付き。違反時は ValidationError を返す |
| equals | other: MessageIdentifier | 真偽値 | クエリ | - | - | 値の同一性 |

## チャネル (Channel)

通知チャネルを表す値。`Address` / `Sender` / `Content` の各 variant および `Message` の各 variant が暗黙的にこの Channel に対応する。
受信者の購読設定 (Subscription) などチャネル単位の概念で参照される。

以下のいずれかを取る:

| 物理名 | 論理名 | 備考 |
| - | - | - |
| Email | Eメール | |
| SMS | SMS | |
| PushFCM | Push通知 (FCM) | Firebase Cloud Messaging |
| PushAPNs | Push通知 (APNs) | Apple Push Notification service |
| LINE | LINE | LINE Messaging API |
| Slack | Slack | Slack Web API |

### 振る舞い

| メソッド名 | 引数 | 戻り値 | 区分 | 事前条件 | 事後条件 | 説明 |
| - | - | - | - | - | - | - |
| isPush | - | 真偽値 | クエリ | - | - | PushFCM または PushAPNs のとき true |

## 状態 (MessageState)

個別 Message の配信ライフサイクル状態を表す値。各 variant が固有のフィールドを持つことで「`Sent` 以降なのに attempts が空」「`Exhausted` なのに attempts が retryPolicy.maxAttempts に満たない」のような illegal state を構造的に排除する。

以下のいずれかを取る:

| variant | 保持フィールド | 区分 | 終端 | 備考 |
| - | - | - | - | - |
| NoMessage | - | - | | 集約イベント未発生 (`initialState`) |
| Validated | - | 受付 | | チャネル別の宛先形式検証を通過、初期状態 |
| Rejected | reason: RejectionReason | 受付 | ✓ | 宛先形式検証に失敗 |
| Suppressed | - | 配送前フィルタ | ✓ | サプレッションリストにヒット |
| OptedOut | - | 配送前フィルタ | ✓ | ユーザーが購読停止 |
| Throttled | - | 配送前フィルタ | | レート制限・QuietHours で保留中 |
| Scheduled | scheduledAt: Instant | スケジュール | | 予約送信時刻待ち |
| RetryScheduled | attempts: DeliveryAttempt (1..N), nextRetryAt: Instant | スケジュール | | TransientlyFailed 後、`RetryPolicy.nextRetryAt` で算出した時刻まで再試行待ち |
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

> 注: API 受領直後の状態 (旧 `Accepted`) は MessageDispatch 側の `Received` 等に移譲されている。Message は MessageDispatch の展開後に `Validated` を初期状態として開始する。

### 振る舞い

集約 Message から委譲を受ける Side-Effect-Free Function を集中的に実装する重要 VO。

| メソッド名 | 引数 | 戻り値 | 区分 | 事前条件 | 事後条件 | 説明 |
| - | - | - | - | - | - | - |
| afterAttempt | attempt: DeliveryAttempt, attempts: DeliveryAttempt のリスト, retryPolicy: RetryPolicy | MessageState | クエリ (SEF) | - | - | 試行結果と試行回数から次状態を決定する純粋関数。attempt が成功なら Sent、一過性失敗で attempts.length + 1 < maxAttempts なら TransientlyFailed、一過性失敗で = maxAttempts なら Exhausted、永続失敗なら Failed |
| isTerminal | - | 真偽値 | クエリ | - | - | 終端状態 (✓ 印の variant) か |
| isFilter | - | 真偽値 | クエリ | - | - | 配送前フィルタ (Suppressed / OptedOut / Throttled) か |
| isSuccessful | - | 真偽値 | クエリ | - | - | Sent / Delivered / Read / Clicked のいずれか |
| isFailed | - | 真偽値 | クエリ | - | - | Bounced / Failed / Exhausted のいずれか |
| canTransitionTo | other: MessageState | 真偽値 | クエリ | - | - | 状態機械の遷移許容判定 |
| attempts | - | DeliveryAttempt | 0..N を返すクエリ | - | - | attempts を保持する variant のとき該当リスト、それ以外は空 |

## 状態フェーズ (DeliveryStatus)

`MessageState` の variant 名を識別する軽量 enum。検索条件・ログ・状態の文字列化など、フィールドを伴わない参照に用いる。

以下のいずれかを取る (variant 名と物理名は一致):

| 物理名 | 論理名 | 区分 | 終端 |
| - | - | - | - |
| Validated | 検証済み | 受付 | |
| Rejected | 検証失敗 | 受付 | ✓ |
| Suppressed | サプレッション | 配送前フィルタ | ✓ |
| OptedOut | 購読停止 | 配送前フィルタ | ✓ |
| Throttled | レート制限 | 配送前フィルタ | |
| Scheduled | 予約済み | スケジュール | |
| RetryScheduled | リトライ予約 | スケジュール | |
| Cancelled | キャンセル | スケジュール | ✓ |
| Queued | キュー投入済み | 配送実行 | |
| Dispatching | 配送中 | 配送実行 | |
| Sent | 送信済み | 配送実行 | |
| Delivered | 到達済み | 到達確認 | |
| Read | 既読 | 到達確認 | |
| Clicked | クリック済み | 到達確認 | ✓ |
| TransientlyFailed | 一過性失敗 | 失敗 | |
| Bounced | バウンス | 失敗 | ✓ |
| Failed | 永続失敗 | 失敗 | ✓ |
| Exhausted | リトライ上限到達 | 失敗 | ✓ |

## クリック確認 (ClickConfirmation)

Clicked variant の確認情報。クリック前に Delivered / Read のどちらを経由したかを保持する。

| フィールド名 | 論理名 | 型 | 保持数 | 備考 |
| - | - | - | - | - |
| deliveredAt | 到達時刻 | Instant | 1 | |
| readAt | 既読時刻 | Instant | 0..1 | Read を経由したかどうか |
| clickedAt | クリック時刻 | Instant | 1 | |

### 不変条件

- `deliveredAt <= clickedAt`
- `readAt` 指定時、`deliveredAt <= readAt <= clickedAt`

## 送り主 (Sender)

メッセージの送り主を表す値。チャネルごとに異なる構造を持つ variant 型 VO。Message 集約の `sender` フィールドはこの Sender variant を保持し、`channel = Email` のレコードは `EmailSenderVariant`、`channel = SMS` のレコードは `SMSSenderVariant`、…のように `channel` と整合する variant を取る。

以下のいずれかを取る:

| variant | 引数 | 対応チャネル |
| - | - | - |
| EmailSenderVariant | EmailSender | Email |
| SMSSenderVariant | SMSSender | SMS |
| PushSenderVariant | PushSender | PushFCM / PushAPNs |
| LineSenderVariant | LineSender | LINE |
| SlackSenderVariant | SlackSender | Slack |

### 振る舞い (共通)

| メソッド名 | 引数 | 戻り値 | 区分 | 事前条件 | 事後条件 | 説明 |
| - | - | - | - | - | - | - |
| channel | - | Channel | クエリ | - | - | variant が対応する Channel を返す |
| displayName | - | 文字列 | 0..1 を返すクエリ | - | - | チャネル横断で表示名を抽出 |

### Email 送り主 (EmailSender)

| フィールド名 | 論理名 | 型 | 保持数 | 備考 |
| - | - | - | - | - |
| emailAddress | メールアドレス | EmailAddress | 1 | From: ヘッダーに設定する送信元アドレス |
| displayName | 表示名 | 文字列 | 0..1 | From: ヘッダーの表示名 |
| replyTo | 返信先 | EmailAddress | 0..1 | Reply-To: ヘッダー、未指定の場合は `emailAddress` が使用される |

#### 不変条件

- `displayName` が指定される場合、1〜255 文字

### SMS 送り主 (SMSSender)

| フィールド名 | 論理名 | 型 | 保持数 | 備考 |
| - | - | - | - | - |
| value | 値 | 文字列 | 1 | SMS の送信元として表示される文字列 |

#### 不変条件

- 値は以下のいずれかの形式:
  - 英数字形式: 1〜11 文字、英数字 (大文字小文字) と空白
  - Long code 形式: E.164 形式の電話番号 (`^\+[1-9][0-9]{7,14}$`)
  - Short code 形式: 4〜6 桁の数字

### Push 送り主 (PushSender)

| フィールド名 | 論理名 | 型 | 保持数 | 備考 |
| - | - | - | - | - |
| displayName | 表示名 | 文字列 | 0..1 | 通知に表示するアプリ名等の上書き |

#### 不変条件

- `displayName` が指定される場合、1〜255 文字

### LINE 送り主 (LineSender)

| フィールド名 | 論理名 | 型 | 保持数 | 備考 |
| - | - | - | - | - |
| displayName | 表示名 | 文字列 | 0..1 | 通常は LINE Bot の設定で固定 |

#### 不変条件

- `displayName` が指定される場合、1〜255 文字

### Slack 送り主 (SlackSender)

| フィールド名 | 論理名 | 型 | 保持数 | 備考 |
| - | - | - | - | - |
| displayName | 表示名 | 文字列 | 0..1 | Slack Bot の username 上書き |
| iconURL | アイコンURL | 文字列 | 0..1 | Slack Bot のアイコン上書き |
| iconEmoji | アイコン絵文字 | 文字列 | 0..1 | `:emoji_name:` 形式でのアイコン上書き |

#### 不変条件

- `iconURL` と `iconEmoji` は同時に指定できない
- `displayName` が指定される場合、1〜80 文字 (Slack username 上限)
- `iconEmoji` が指定される場合、`^:[a-z0-9_+-]+:$` の形式
- `iconURL` が指定される場合、HTTPS URL 形式

## 宛先 (Address)

メッセージの宛先を表す値。チャネルごとに異なる構造を持つ variant 型 VO。Message 集約の `address` フィールドはこの Address variant を保持し、`channel` と整合する variant を取る (Email なら `EmailAddressVariant`、SMS なら `SMSPhoneNumberVariant`、…)。

以下のいずれかを取る:

| variant | 引数 | 対応チャネル |
| - | - | - |
| EmailAddressVariant | EmailAddress | Email |
| SMSPhoneNumberVariant | SMSPhoneNumber | SMS |
| FCMRegistrationTokenVariant | FCMRegistrationToken | PushFCM |
| APNsDeviceTokenVariant | APNsDeviceToken | PushAPNs |
| LineRecipientVariant | LineRecipient | LINE |
| SlackRecipientVariant | SlackRecipient | Slack |

### 振る舞い (共通)

| メソッド名 | 引数 | 戻り値 | 区分 | 事前条件 | 事後条件 | 説明 |
| - | - | - | - | - | - | - |
| channel | - | Channel | クエリ | - | - | variant が対応する Channel を返す |
| masked | - | 文字列 | クエリ | - | - | ログ・監査用に PII をマスクした文字列を返す (Email: `a***@e***.com`、Phone: `+81***1234`、Token: `***`) |
| equals | other: Address | 真偽値 | クエリ | - | - | 同型かつ value 一致で true |

各 variant の構造定義 (`EmailAddress` / `SMSPhoneNumber` / `FCMRegistrationToken` / `APNsDeviceToken` / `LineRecipient` / `SlackRecipient`) は従来通り。

### Email アドレス (EmailAddress)

| フィールド名 | 論理名 | 型 | 保持数 | 備考 |
| - | - | - | - | - |
| value | 値 | 文字列 | 1 | RFC 5321 / RFC 5322 に準拠したメールアドレス |

#### 不変条件

- 形式は `local-part@domain`
- ローカル部 (`local-part`): 1〜64 オクテット
- ドメイン部 (`domain`): 1〜255 オクテット、FQDN 形式 (少なくとも 1 つのドット区切りラベルを含む)
- 全体長: 254 オクテット以下
- ドメイン部のラベルは各 1〜63 オクテット、英数字とハイフンのみ (先頭・末尾はハイフン不可)

### SMS 電話番号 (SMSPhoneNumber)

| フィールド名 | 論理名 | 型 | 保持数 | 備考 |
| - | - | - | - | - |
| value | 値 | 文字列 | 1 | E.164 形式の国際電話番号 |

#### 不変条件

- 形式: `+` プレフィックス + 国番号 + 加入者番号 (`^\+[1-9][0-9]{7,14}$`)
- `+` 以降は数字のみ
- `+` を除いた桁数は 8〜15 桁
- 国番号は 1〜3 桁の有効な ITU-T E.164 割り当て番号

### FCM Registration Token (FCMRegistrationToken)

| フィールド名 | 論理名 | 型 | 保持数 | 備考 |
| - | - | - | - | - |
| value | 値 | 文字列 | 1 | FCM が発行する registration token |

#### 不変条件

- 空文字列不可
- 不透明な ASCII 文字列。英数字に加え `:`・`_`・`-` を含む。長さは固定ではなく、概ね 140〜300 文字
- 正規表現としての形式: `^[A-Za-z0-9_\-:]+$`
- 一度プロバイダー側で無効化されたトークンは再利用しない (Suppression 対象)

### APNs Device Token (APNsDeviceToken)

| フィールド名 | 論理名 | 型 | 保持数 | 備考 |
| - | - | - | - | - |
| value | 値 | 文字列 | 1 | APNs が発行する device token |

#### 不変条件

- 形式: 64 文字の小文字 16 進数文字列 (32 バイト) (`^[0-9a-f]{64}$`)
- 一度プロバイダー側で無効化されたトークン (Unregistered / BadDeviceToken) は再利用しない (Suppression 対象)

### LINE 宛先 (LineRecipient)

LINE Messaging API における宛先識別子。以下のいずれかを取る:

- `LineUserIdentifier`: 個別ユーザー
- `LineGroupIdentifier`: グループ
- `LineRoomIdentifier`: ルーム

識別子はメッセージング API のチャネル単位で発行されるため、別チャネルで取得した識別子は利用不可。

#### LINE ユーザー識別子 (LineUserIdentifier)

| フィールド名 | 論理名 | 型 | 保持数 | 備考 |
| - | - | - | - | - |
| value | 値 | 文字列 | 1 | |

##### 不変条件

- 正規表現 `^U[0-9a-f]{32}$`

#### LINE グループ識別子 (LineGroupIdentifier)

| フィールド名 | 論理名 | 型 | 保持数 | 備考 |
| - | - | - | - | - |
| value | 値 | 文字列 | 1 | |

##### 不変条件

- 正規表現 `^C[0-9a-f]{32}$`

#### LINE ルーム識別子 (LineRoomIdentifier)

| フィールド名 | 論理名 | 型 | 保持数 | 備考 |
| - | - | - | - | - |
| value | 値 | 文字列 | 1 | |

##### 不変条件

- 正規表現 `^R[0-9a-f]{32}$`

### Slack 宛先 (SlackRecipient)

Slack API における宛先識別子。以下のいずれかを取る:

- `SlackPublicChannelIdentifier`: パブリックチャンネル
- `SlackPrivateChannelIdentifier`: プライベートチャンネル
- `SlackDirectMessageIdentifier`: DM
- `SlackUserIdentifier`: 個別ユーザー

識別子は対象 Slack ワークスペース内でのみ有効。チャンネル名 (`#general` など) は将来リネームされる可能性があるため宛先として直接保持せず、必ず識別子に解決して保持する。

#### Slack パブリックチャンネル識別子 (SlackPublicChannelIdentifier)

| フィールド名 | 論理名 | 型 | 保持数 | 備考 |
| - | - | - | - | - |
| value | 値 | 文字列 | 1 | |

##### 不変条件

- 正規表現 `^C[A-Z0-9]{8,}$`

#### Slack プライベートチャンネル識別子 (SlackPrivateChannelIdentifier)

| フィールド名 | 論理名 | 型 | 保持数 | 備考 |
| - | - | - | - | - |
| value | 値 | 文字列 | 1 | |

##### 不変条件

- 正規表現 `^G[A-Z0-9]{8,}$`

#### Slack DM 識別子 (SlackDirectMessageIdentifier)

| フィールド名 | 論理名 | 型 | 保持数 | 備考 |
| - | - | - | - | - |
| value | 値 | 文字列 | 1 | |

##### 不変条件

- 正規表現 `^D[A-Z0-9]{8,}$`

#### Slack ユーザー識別子 (SlackUserIdentifier)

| フィールド名 | 論理名 | 型 | 保持数 | 備考 |
| - | - | - | - | - |
| value | 値 | 文字列 | 1 | |

##### 不変条件

- 正規表現 `^[UW][A-Z0-9]{8,}$` (`U`: 通常ユーザー、`W`: Slack Connect ユーザー)

##### MVP外

- **Multi-Party DM (MPIM)**: 形式上は `^G[A-Z0-9]{8,}$` で `SlackPrivateChannelIdentifier` と区別不能。MVP では非サポート。

## コンテンツ (Content)

メッセージのコンテンツを表す値。チャネルごとに異なる構造を持つ variant 型 VO。Message 集約の `content` フィールドはこの Content variant を保持し、`channel` と整合する variant を取る (Email なら `EmailContentVariant`、SMS なら `SMSContentVariant`、…)。

以下のいずれかを取る:

| variant | 引数 | 対応チャネル |
| - | - | - |
| EmailContentVariant | EmailContent | Email |
| SMSContentVariant | SMSContent | SMS |
| PushContentVariant | PushContent | PushFCM / PushAPNs |
| LineContentVariant | LineContent | LINE |
| SlackContentVariant | SlackContent | Slack |

### 振る舞い (共通)

| メソッド名 | 引数 | 戻り値 | 区分 | 事前条件 | 事後条件 | 説明 |
| - | - | - | - | - | - | - |
| channel | - | Channel | クエリ | - | - | variant が対応する Channel を返す |
| bodyLength | - | 整数 | クエリ | - | - | 本文の文字数 (variant ごとの主要本文フィールド)。0 以上 |

`SMSContent` 限定の追加操作:

| メソッド名 | 引数 | 戻り値 | 区分 | 事前条件 | 事後条件 | 説明 |
| - | - | - | - | - | - | - |
| estimateSegments | - | 整数 | クエリ | - | - | concatenated SMS の segments 数を推定 (1 以上) |

### Email コンテンツ (EmailContent)

| フィールド名 | 論理名 | 型 | 保持数 | 備考 |
| - | - | - | - | - |
| subject | 件名 | 文字列 | 1 | |
| htmlBody | HTML 本文 | 文字列 | 0..1 | |
| plainBody | プレーン本文 | 文字列 | 0..1 | |
| preheader | プリヘッダー | 文字列 | 0..1 | 受信箱で件名隣に表示されるプレビュー文 |

#### 不変条件

- `htmlBody` または `plainBody` のいずれか、または両方が指定される (両方 null は不可)
- `subject` は 1〜998 オクテット (RFC 5322 における 1 行の最大長)
- `htmlBody` / `plainBody` は指定される場合 1 文字以上
- `preheader` は指定される場合 1〜200 文字

### SMS コンテンツ (SMSContent)

| フィールド名 | 論理名 | 型 | 保持数 | 備考 |
| - | - | - | - | - |
| body | 本文 | 文字列 | 1 | |

#### 不変条件

- 1 文字以上
- 上限はプロバイダーポリシーに従う (典型的に concatenated SMS で GSM-7: 1530 文字 / UCS-2: 670 文字、10 segments まで許容)

### Push コンテンツ (PushContent)

| フィールド名 | 論理名 | 型 | 保持数 | 備考 |
| - | - | - | - | - |
| title | タイトル | 文字列 | 1 | |
| body | 本文 | 文字列 | 1 | |
| imageURL | 画像URL | 文字列 | 0..1 | リッチ通知用 |
| iconURL | アイコンURL | 文字列 | 0..1 | |
| clickAction | クリックアクション | 文字列 | 0..1 | タップ時の deep link URL |

#### 不変条件

- `title` は 1〜100 文字
- `body` は 1〜500 文字
- `imageURL` / `iconURL` / `clickAction` は指定される場合、HTTPS URL 形式

### LINE コンテンツ (LineContent)

| フィールド名 | 論理名 | 型 | 保持数 | 備考 |
| - | - | - | - | - |
| text | 本文 | 文字列 | 1 | |

#### 不変条件

- 1〜5000 文字 (LINE Messaging API テキストメッセージの上限)

### Slack コンテンツ (SlackContent)

| フィールド名 | 論理名 | 型 | 保持数 | 備考 |
| - | - | - | - | - |
| text | 本文 | 文字列 | 1 | |

#### 不変条件

- 1〜40000 文字 (`chat.postMessage` の上限)

## 配信試行 (DeliveryAttempt)

個別 Message に対する 1 回の配送試行を表す値。

| フィールド名 | 論理名 | 型 | 保持数 | 備考 |
| - | - | - | - | - |
| attemptNumber | 試行番号 | 整数 | 1 | 1 から始まる連番 |
| attemptedAt | 試行時刻 | Instant | 1 | プロバイダー API 呼び出し時刻 |
| outcome | 結果 | AttemptOutcome | 1 | 成功または失敗のいずれか |

### 不変条件

- `attemptNumber` は 1 以上

### 振る舞い

| メソッド名 | 引数 | 戻り値 | 区分 | 事前条件 | 事後条件 | 説明 |
| - | - | - | - | - | - | - |
| success | attemptNumber: 整数, attemptedAt: Instant, providerMessage: ProviderMessageIdentifier | DeliveryAttempt | ファクトリ | attemptNumber >= 1 | outcome = SuccessOutcome | 成功した試行を生成 |
| transientFailure | attemptNumber: 整数, attemptedAt: Instant, errorCode: 文字列, errorMessage: 文字列?, nextRetryAt: Instant | DeliveryAttempt | ファクトリ | attemptNumber >= 1, nextRetryAt >= attemptedAt | outcome = FailureOutcome (isTransient = true) | リトライ対象の失敗試行を生成 |
| permanentFailure | attemptNumber: 整数, attemptedAt: Instant, errorCode: 文字列, errorMessage: 文字列? | DeliveryAttempt | ファクトリ | attemptNumber >= 1 | outcome = FailureOutcome (isTransient = false) | 永続的な失敗試行を生成 |
| isSuccessful | - | 真偽値 | クエリ | - | - | outcome が SuccessOutcome か |
| isTransientlyFailed | - | 真偽値 | クエリ | - | - | outcome が FailureOutcome かつ isTransient が true |
| providerMessageIdentifier | - | ProviderMessageIdentifier | 0..1 を返すクエリ | - | - | SuccessOutcome のときその providerMessage、それ以外は未指定 |

## 試行結果 (AttemptOutcome)

配信試行の結果を表す値。以下のいずれかを取る:

| variant | 引数 | 意味 |
| - | - | - |
| SuccessOutcome | providerMessage: ProviderMessageIdentifier | プロバイダーが受領 |
| FailureOutcome | errorCode: 文字列, errorMessage: 文字列 (0..1), isTransient: 真偽値, nextRetryAt: Instant (0..1) | プロバイダー API がエラーを返却、もしくはタイムアウト |

### 不変条件 (FailureOutcome)

- `nextRetryAt` は `isTransient = true` の場合のみ設定可能
- `nextRetryAt` が設定される場合、所属する `DeliveryAttempt.attemptedAt` 以降の時刻

### 振る舞い (共通)

| メソッド名 | 引数 | 戻り値 | 区分 | 事前条件 | 事後条件 | 説明 |
| - | - | - | - | - | - | - |
| isSuccess | - | 真偽値 | クエリ | - | - | SuccessOutcome variant か |

## リトライポリシー (RetryPolicy)

Message に対する再試行戦略を表す値。Message 生成時にスナップショットとして固定される。

| フィールド名 | 論理名 | 型 | 保持数 | 備考 |
| - | - | - | - | - |
| maxAttempts | 最大試行回数 | 整数 | 1 | 1 以上 |
| backoffStrategy | バックオフ戦略 | BackoffStrategy | 1 | |
| initialDelay | 初回遅延 | 期間 | 1 | 0 以上 |
| maxDelay | 最大遅延 | 期間 | 1 | initialDelay 以上 |
| jitter | ジッタ有効 | 真偽値 | 1 | true ならランダム揺らぎを加算 |

### 不変条件

- `maxAttempts` は 1 以上
- `initialDelay` は 0 以上
- `maxDelay` は `initialDelay` 以上
- `backoffStrategy = Fixed` の場合、`maxDelay = initialDelay` で一定

### 振る舞い

| メソッド名 | 引数 | 戻り値 | 区分 | 事前条件 | 事後条件 | 説明 |
| - | - | - | - | - | - | - |
| nextRetryAt | currentAttempt: 整数, lastAttemptAt: Instant | Instant | クエリ (SEF) | 1 <= currentAttempt < maxAttempts | - | 次回試行時刻を計算 |
| isExhausted | currentAttempt: 整数 | 真偽値 | クエリ (SEF) | - | - | `currentAttempt >= maxAttempts` |
| equals | other: RetryPolicy | 真偽値 | クエリ | - | - | 全フィールドの同一性 |

## バックオフ戦略 (BackoffStrategy)

リトライ間の待機時間の増加パターンを表す値。以下のいずれかを取る:

| 物理名 | 論理名 | 備考 |
| - | - | - |
| Exponential | 指数バックオフ | `delay = min(initialDelay * 2^(attempt-1), maxDelay)` |
| Linear | 線形バックオフ | `delay = min(initialDelay * attempt, maxDelay)` |
| Fixed | 固定間隔 | 常に `initialDelay` |

## プロバイダー名 (ProviderName)

通知プロバイダーを表す値。以下のいずれかを取る:

| 物理名 | 論理名 | チャネル | 備考 |
| - | - | - | - |
| SendGrid | SendGrid | Email | |
| Plivo | Plivo | SMS | ADR-004 で確定 |
| FCM | Firebase Cloud Messaging | PushFCM | |
| APNs | Apple Push Notification service | PushAPNs | |
| LineMessagingAPI | LINE Messaging API | LINE | |
| Slack | Slack Web API | Slack | |

## プロバイダーメッセージ識別子 (ProviderMessageIdentifier)

各通知プロバイダーが発行する追跡用識別子。
Webhook イベント受信時に Message との突合キーとして用いる。

| フィールド名 | 論理名 | 型 | 保持数 | 備考 |
| - | - | - | - | - |
| provider | プロバイダー | ProviderName | 1 | どのプロバイダー由来の識別子か |
| value | 値 | 文字列 | 1 | プロバイダー固有の形式 |

### 不変条件

- `value` は 1 文字以上 (空文字列不可)
- `value` の形式は `provider` ごとに異なる (構造的検証はプロバイダーアダプタ層で行う)

### 振る舞い

| メソッド名 | 引数 | 戻り値 | 区分 | 事前条件 | 事後条件 | 説明 |
| - | - | - | - | - | - | - |
| equals | other: ProviderMessageIdentifier | 真偽値 | クエリ | - | - | provider と value の同一性 |
| matchesProvider | provider: ProviderName | 真偽値 | クエリ | - | - | 自身のプロバイダーと一致するか |

## 検索条件 (Criteria)

`MessageReadRepository.search` の引数として用いる検索条件を表す値オブジェクト。
指定されないフィールドはフィルタなし扱い (= 全件マッチ)。

| フィールド名 | 論理名 | 型 | 保持数 | 備考 |
| - | - | - | - | - |
| caller | 呼び出し元 | CallerIdentifier | 0..1 | この Caller に紐づく Dispatch から派生した Message を絞る |
| dispatch | 送信指示 | MessageDispatchIdentifier | 0..1 | 特定 Dispatch 配下の Message に絞る |
| phase | 状態フェーズ | DeliveryStatus | 0..N | 指定状態のいずれかに該当する Message を絞る |
| channel | チャネル | Channel | 0..N | 指定チャネルのいずれかに該当する Message を絞る |
| occurredFrom | 開始時刻 | Instant | 0..1 | `timeline.createdAt` がこの時刻以降 |
| occurredUntil | 終了時刻 | Instant | 0..1 | `timeline.createdAt` がこの時刻以前 |
| limit | 取得上限 | 整数 | 0..1 | 結果件数の上限 |
| offset | 取得開始位置 | 整数 | 0..1 | ページング用 |

### 不変条件

- `limit` が指定される場合、1 以上
- `offset` が指定される場合、0 以上
- `occurredFrom` と `occurredUntil` の両方が指定される場合、`occurredFrom <= occurredUntil`
- `phase` / `channel` のリストは空でない (指定する場合、最低 1 件)

### 振る舞い

| メソッド名 | 引数 | 戻り値 | 区分 | 事前条件 | 事後条件 | 説明 |
| - | - | - | - | - | - | - |
| empty | - | Criteria | ファクトリ | - | - | 全フィールドが未指定の Criteria |
| isEmpty | - | 真偽値 | クエリ | - | - | 全フィールドが未指定か |

## decide エラー (MessageDecideError)

`Message.decide` が事前条件違反で失敗した際に返すエラー。以下のいずれかを取る:

| variant | 引数 | 意味 |
| - | - | - |
| InvalidStateForCommand | currentPhase: DeliveryStatus, command: MessageCommand | 現状態でこのコマンドは適用不能 |
| AlreadyInitialized | - | NoMessage 以外で Initialize を要求 |

# 仕様 (Specification)

## 送信可能仕様 (MessageReadyToSendSpec)

Message が送信可能な状態かを判定する述語。

| メソッド名 | 引数 | 戻り値 | 区分 | 事前条件 | 事後条件 | 説明 |
| - | - | - | - | - | - | - |
| isSatisfiedBy | state: MessageState, now: Instant | 真偽値 | クエリ | - | - | state が `Validated` / `Scheduled` / `Throttled` / `RetryScheduled` のいずれかで、当該 variant の schedule または nextRetryAt が現在時刻 (now) 以前 |

## リトライ可能仕様 (RetryAllowedSpec)

Message が再試行可能かを判定する述語。

| メソッド名 | 引数 | 戻り値 | 区分 | 事前条件 | 事後条件 | 説明 |
| - | - | - | - | - | - | - |
| isSatisfiedBy | state: MessageState, retryPolicy: RetryPolicy | 真偽値 | クエリ | - | - | `state` が `TransientlyFailed` variant かつ `state.attempts.length < retryPolicy.maxAttempts` |

> 注: `SuppressionSpec` / `OptOutSpec` / `RateLimitSpec` などは Subscription / SuppressionList / RateLimitPolicy 集約が定義された段階で追加 (本ドキュメント範囲外)。
