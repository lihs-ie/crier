# メッセージ

# 対応集約

- メッセージ (Message)

# 利用する永続化ストアプラットフォーム

Firestore (Native mode)

Pure Event Sourcing + CQRS を採用するため、本集約は **EventStore (Write 側)** と **Read Model / projection (Read 側)** の 2 系統を Firestore 上に並置する。両者で同じ document を共有しない。

# キー設計（キー設計が必要なプラットフォームの場合にのみ記載する）

ADR-001「通知基盤 crier のベースアーキテクチャ」で確定したコレクションパス設計を本集約でも採用する。Firestore は document ID をキーとして自然に持つため Redis 風の文字列キー設計は不要だが、collection パスの規約はドメイン横断で一意でなければならないため明示する。

## EventStore (Write 側)

```
/aggregates/Message/{messageIdentifier}/events/{seq}
```

- `aggregateType` セグメント: 集約名 `Message` を固定値で使用
- `aggregateId` セグメント: `MessageIdentifier.value` (ULID 26 文字)
- `seq` セグメント: 0 始まりの append 順序を表す連番。document ID として 19 桁のゼロ埋め整数文字列を使用 (時系列順のクエリで自然順序ソートが可能)
- 楽観的並行制御: `expectedVersion` を events サブコレクションの現在の document 件数と Firestore トランザクション内で照合

## Read Model (Read 側)

```
/messages/{messageIdentifier}
```

- document ID: `MessageIdentifier.value` (ULID 26 文字)
- Message 集約は単一 schema で保存し、最上位フィールド `channel` の値 (Email / SMS / PushFCM / PushAPNs / LINE / Slack) によりチャネル区分を識別する
- 検索 (`MessageReadRepository.search`) で必要な composite index は本ドキュメントで定義せず ADR-001 配下の Firestore index 設計 ADR に委ねる

# マッピング

集約のドメインモデル表現と永続化ストア上の値のマッピング表を記載する。

EventStore 側はイベント列のマッピング、Read Model 側は集約スナップショットのマッピングを別章として並置する。Read Model 側は単一 Message 集約のマッピング表を 1 つ示し、`channel` の値ごとに保存形態が異なる部分 (`sender` / `address` / `content` の variant) は備考欄でチャネル別に併記する。共通部品 (`state.payload` / `DeliveryAttempt` / `RetryPolicy` / `Timeline`) は重複を避けて末尾の「共通サブマッピング」節で 1 度だけ定義し、Read Model マッピング表からそこを参照する。

## EventStore マッピング

events サブコレクション配下の 1 document = 1 MessageEvent。集約のスナップショット保存は行わず、`load` 時に全 events を `evolve` で復元する。

| 集約のフィールド | 永続化ストア上の保存形態 | 永続化ストア上の型 | 備考 |
| - | - | - | - |
| (シーケンス番号) | seq | 整数 | document ID。0 始まりの append 順序 |
| (集約バージョン) | version | 整数 | append 完了後の集約バージョン (= seq + 1)。`expectedVersion` 検証は events サブコレクションの document 件数を用いる |
| MessageEvent variant 名 | type | 文字列 | `MessageInitialized` / `MessageRejected` / `MessageSuppressed` / `MessageOptedOut` / `MessageThrottled` / `MessageScheduled` / `MessageRetryScheduled` / `MessageEnqueued` / `MessageDispatchingStarted` / `MessageAttemptRecorded` / `MessageDelivered` / `MessageRead` / `MessageClicked` / `MessageBounced` / `MessageCancelled` |
| イベント発生時刻 | occurredAt | タイムスタンプ | Firestore 標準のタイムスタンプ |
| イベント本体 | payload | マップ | variant ごとに保持フィールドが異なる。`MessageInitialized` は集約初期化に必要なフィールド一式 (channel / dispatch / sender / address / content / template / retryPolicy)、`MessageAttemptRecorded` は attempt と nextStatus、`MessageScheduled` は scheduledAt、`MessageRetryScheduled` は nextRetryAt、`MessageRejected` は reason、`MessageDelivered` / `MessageRead` / `MessageClicked` / `MessageBounced` は at、その他は空 |

> 注: `MessageInitialized` の payload に格納する sender / address / content / channel の保存形式は、後述の Read Model 側 channel 別マッピングと同一スキーマを用いる (Read Model は本イベントを起点に projection されるため、両者で表現を分ける必然性がない)。

## Read Model マッピング

`/messages/{messageIdentifier}` 配下に集約スナップショットを保存する。Message 集約は単一構造で、`channel` フィールドの値ごとに `sender` / `address` / `content` のサブフィールド構成が異なる。これらチャネル別の差分は本表の備考欄および後続の「channel ごとの sender / address / content 差分」節で詳述する。

| 集約のフィールド | 永続化ストア上の保存形態 | 永続化ストア上の型 | 備考 |
| - | - | - | - |
| identifier.value | (document ID) | 文字列 | ULID。document ID として直接使用 |
| dispatch.value | dispatch | 文字列 | MessageDispatchIdentifier.value (ULID) |
| channel | channel | 文字列 | `Email` / `SMS` / `PushFCM` / `PushAPNs` / `LINE` / `Slack` のいずれか |
| sender | sender | マップ | チャネル別の sender variant をシリアライズ。サブフィールドは「channel ごとの sender / address / content 差分」 節を参照 |
| address | address | 文字列またはマップ | チャネル別の address variant をシリアライズ。Email / SMS / Push 系は `address` 直下に文字列として保存。LINE / Slack は `address.kind` + `address.value` のマップ。詳細は同節参照 |
| content | content | マップ | チャネル別の content variant をシリアライズ。サブフィールドは同節参照 |
| template.value | template | 文字列 | 0..1。TemplateIdentifier.value (ULID) |
| retryPolicy | retryPolicy | マップ | 共通サブマッピング §RetryPolicy 参照 |
| state | state | マップ | 共通サブマッピング §state.phase + state.payload 参照 |
| timeline | timeline | マップ | 共通サブマッピング §Timeline 参照 |

### channel ごとの sender / address / content 差分

`channel` の値に応じて、`sender` / `address` / `content` の保存形態は以下のように分岐する。

#### channel = `Email`

| 集約のフィールド | 永続化ストア上の保存形態 | 永続化ストア上の型 | 備考 |
| - | - | - | - |
| sender.emailAddress.value | sender.emailAddress | 文字列 | RFC 5321/5322 形式 |
| sender.displayName | sender.displayName | 文字列 | 0..1。From: ヘッダーの表示名 |
| sender.replyTo.value | sender.replyTo | 文字列 | 0..1。Reply-To: ヘッダー |
| address.value | address | 文字列 | EmailAddress.value |
| content.subject | content.subject | 文字列 | |
| content.htmlBody | content.htmlBody | 文字列 | 0..1 |
| content.plainBody | content.plainBody | 文字列 | 0..1 |
| content.preheader | content.preheader | 文字列 | 0..1 |

#### channel = `SMS`

| 集約のフィールド | 永続化ストア上の保存形態 | 永続化ストア上の型 | 備考 |
| - | - | - | - |
| sender.value | sender.value | 文字列 | SMSSender (英数字 / Long code (E.164) / Short code) |
| address.value | address | 文字列 | SMSPhoneNumber.value (E.164) |
| content.body | content.body | 文字列 | SMS 本文 |

#### channel = `PushFCM`

| 集約のフィールド | 永続化ストア上の保存形態 | 永続化ストア上の型 | 備考 |
| - | - | - | - |
| sender.displayName | sender.displayName | 文字列 | 0..1。アプリ名等の上書き |
| address.value | address | 文字列 | FCMRegistrationToken.value |
| content.title | content.title | 文字列 | 1..100 文字 |
| content.body | content.body | 文字列 | 1..500 文字 |
| content.imageURL | content.imageURL | 文字列 | 0..1。HTTPS URL |
| content.iconURL | content.iconURL | 文字列 | 0..1。HTTPS URL |
| content.clickAction | content.clickAction | 文字列 | 0..1。HTTPS URL (deep link) |

#### channel = `PushAPNs`

| 集約のフィールド | 永続化ストア上の保存形態 | 永続化ストア上の型 | 備考 |
| - | - | - | - |
| sender.displayName | sender.displayName | 文字列 | 0..1。アプリ名等の上書き |
| address.value | address | 文字列 | APNsDeviceToken.value (64 文字小文字 16 進数) |
| content.title | content.title | 文字列 | 1..100 文字 |
| content.body | content.body | 文字列 | 1..500 文字 |
| content.imageURL | content.imageURL | 文字列 | 0..1。HTTPS URL |
| content.iconURL | content.iconURL | 文字列 | 0..1。HTTPS URL |
| content.clickAction | content.clickAction | 文字列 | 0..1。HTTPS URL |

#### channel = `LINE`

| 集約のフィールド | 永続化ストア上の保存形態 | 永続化ストア上の型 | 備考 |
| - | - | - | - |
| sender.displayName | sender.displayName | 文字列 | 0..1 |
| address.kind | address.kind | 文字列 | LineRecipient variant 識別子。`LineUser` / `LineGroup` / `LineRoom` |
| address.value | address.value | 文字列 | LINE 識別子の値部分。kind に応じて `^U[0-9a-f]{32}$` / `^C[0-9a-f]{32}$` / `^R[0-9a-f]{32}$` |
| content.text | content.text | 文字列 | 1..5000 文字 |

#### channel = `Slack`

| 集約のフィールド | 永続化ストア上の保存形態 | 永続化ストア上の型 | 備考 |
| - | - | - | - |
| sender.displayName | sender.displayName | 文字列 | 0..1。1..80 文字 |
| sender.iconURL | sender.iconURL | 文字列 | 0..1。HTTPS URL |
| sender.iconEmoji | sender.iconEmoji | 文字列 | 0..1。`^:[a-z0-9_+-]+:$` 形式 |
| address.kind | address.kind | 文字列 | SlackRecipient variant 識別子。`SlackPublicChannel` / `SlackPrivateChannel` / `SlackDirectMessage` / `SlackUser` |
| address.value | address.value | 文字列 | Slack 識別子の値部分。kind に応じて Slack の prefix 規則に従う |
| content.text | content.text | 文字列 | 1..40000 文字 |

## 共通サブマッピング

channel に依存せず、上記 6 variant の Read Model および EventStore の `MessageInitialized` payload で共通に使用する部品を定義する。

### state (`state.phase` + `state.payload`)

MessageState を tagged document 形式で保存する。`phase` で variant を識別し、variant 固有フィールドを `payload` 配下に格納する。検索 (Criteria.phase) は `state.phase` フィールドに対する where 句で実現する。

`state.phase` の取りうる値:

| 集約のフィールド | 永続化ストア上の保存形態 | 永続化ストア上の型 | 備考 |
| - | - | - | - |
| state (variant 識別子) | state.phase | 文字列 | DeliveryStatus 物理名のいずれか (`Validated` / `Rejected` / `Suppressed` / `OptedOut` / `Throttled` / `Scheduled` / `RetryScheduled` / `Cancelled` / `Queued` / `Dispatching` / `Sent` / `Delivered` / `Read` / `Clicked` / `TransientlyFailed` / `Bounced` / `Failed` / `Exhausted`)。`NoMessage` は Read Model に到達しない (集約イベント未発生のため projection が存在しない) |
| state (variant payload) | state.payload | マップ | variant 固有フィールド。phase ごとの内訳は次表 |

`state.payload` の内訳 (phase ごとの保持フィールド):

| state.phase | state.payload 配下のフィールド | 型 | 備考 |
| - | - | - | - |
| Validated | (空) | マップ | フィールドなし |
| Rejected | reason | 文字列 | RejectionReason の物理表現 |
| Suppressed | (空) | マップ | フィールドなし |
| OptedOut | (空) | マップ | フィールドなし |
| Throttled | (空) | マップ | フィールドなし |
| Scheduled | scheduledAt | タイムスタンプ | 予約配信時刻 |
| RetryScheduled | attempts (DeliveryAttempt 配列), nextRetryAt (タイムスタンプ) | マップ | attempts は §DeliveryAttempt 参照 |
| Cancelled | (空) | マップ | フィールドなし |
| Queued | (空) | マップ | フィールドなし |
| Dispatching | (空) | マップ | フィールドなし |
| Sent | attempts | DeliveryAttempt 配列 | §DeliveryAttempt 参照 |
| Delivered | attempts (DeliveryAttempt 配列), deliveredAt (タイムスタンプ) | マップ | |
| Read | attempts (DeliveryAttempt 配列), deliveredAt (タイムスタンプ), readAt (タイムスタンプ) | マップ | |
| Clicked | attempts (DeliveryAttempt 配列), confirmation.deliveredAt (タイムスタンプ), confirmation.readAt (タイムスタンプ, 0..1), confirmation.clickedAt (タイムスタンプ) | マップ | confirmation は ClickConfirmation のマッピング |
| TransientlyFailed | attempts | DeliveryAttempt 配列 | |
| Bounced | attempts (DeliveryAttempt 配列), bouncedAt (タイムスタンプ) | マップ | |
| Failed | attempts | DeliveryAttempt 配列 | |
| Exhausted | attempts | DeliveryAttempt 配列 | attempts.length = retryPolicy.maxAttempts |

### DeliveryAttempt

`state.payload.attempts` は DeliveryAttempt の配列として保存する。試行回数は retryPolicy.maxAttempts で上限が定まり、典型的に 1〜10 件程度に収まるため Firestore の array of map で素直に表現する (subcollection 化はしない)。配列要素は以下の構造を取る。

| 集約のフィールド | 永続化ストア上の保存形態 | 永続化ストア上の型 | 備考 |
| - | - | - | - |
| attemptNumber | attemptNumber | 整数 | 1 始まりの連番 |
| attemptedAt | attemptedAt | タイムスタンプ | プロバイダー API 呼び出し時刻 |
| outcome (variant 識別子) | outcome.kind | 文字列 | `Success` または `Failure` |
| outcome.providerMessage.provider (Success 時のみ) | outcome.providerMessage.provider | 文字列 | ProviderName 物理名 (`SendGrid` / `Plivo` / `FCM` / `APNs` / `LineMessagingAPI` / `Slack`) |
| outcome.providerMessage.value (Success 時のみ) | outcome.providerMessage.value | 文字列 | プロバイダー固有形式 |
| outcome.errorCode (Failure 時のみ) | outcome.errorCode | 文字列 | |
| outcome.errorMessage (Failure 時のみ) | outcome.errorMessage | 文字列 | 0..1 |
| outcome.isTransient (Failure 時のみ) | outcome.isTransient | 真偽値 | リトライ対象か |
| outcome.nextRetryAt (Failure かつ isTransient = true のときのみ) | outcome.nextRetryAt | タイムスタンプ | 0..1。次回試行時刻 |

### RetryPolicy

集約フィールド `retryPolicy` を以下の形でマップとして保存する。Message 生成時にスナップショットされ以降変更されない。

| 集約のフィールド | 永続化ストア上の保存形態 | 永続化ストア上の型 | 備考 |
| - | - | - | - |
| retryPolicy.maxAttempts | retryPolicy.maxAttempts | 整数 | 1 以上 |
| retryPolicy.backoffStrategy | retryPolicy.backoffStrategy | 文字列 | `Exponential` / `Linear` / `Fixed` |
| retryPolicy.initialDelay | retryPolicy.initialDelaySeconds | 整数 | 秒単位。0 以上 |
| retryPolicy.maxDelay | retryPolicy.maxDelaySeconds | 整数 | 秒単位。initialDelaySeconds 以上 |
| retryPolicy.jitter | retryPolicy.jitter | 真偽値 | |

### Timeline

集約フィールド `timeline` を以下の形でマップとして保存する。

| 集約のフィールド | 永続化ストア上の保存形態 | 永続化ストア上の型 | 備考 |
| - | - | - | - |
| timeline.createdAt | timeline.createdAt | タイムスタンプ | Firestore 標準のタイムスタンプ |
| timeline.updatedAt | timeline.updatedAt | タイムスタンプ | Firestore 標準のタイムスタンプ |

# 変更履歴

設計に修正が行われた時以下の情報を記載する

- 著者: lihs
- 最終更新: 2026 年 5 月 8 日
- 変更点: 初版作成 (Message 集約の EventStore および Read Model マッピングを定義)
