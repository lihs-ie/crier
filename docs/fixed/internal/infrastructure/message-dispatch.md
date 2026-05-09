# メッセージ送信

# 対応集約

- メッセージ送信 (MessageDispatch)

# 利用する永続化ストアプラットフォーム

Firestore (Native mode)

Pure Event Sourcing + CQRS を採用するため、本集約は **EventStore (Write 側)** と **Read Model / projection (Read 側)** の 2 系統を Firestore 上に並置する。両者で同じ document を共有しない。

加えて、`requestIdentity` の「全 MessageDispatch にわたって一意」制約 (= 冪等性検査の根拠) を Firestore native の unique index 不在下で実現するため、**RequestIdentity インデックスコレクション** を Read Model と同じ Firestore 上に補助的に保有する。

`intendedAddresses` は 1..N の宛先を保持し、件数次第で Read Model document の Firestore 上限 (1 MiB) を圧迫しうるため、Read Model document 配下の **subcollection** に分離する。

# キー設計（キー設計が必要なプラットフォームの場合にのみ記載する）

ADR-001「通知基盤 crier のベースアーキテクチャ」で確定したコレクションパス設計に従う。

## EventStore (Write 側)

```
/aggregates/MessageDispatch/{messageDispatchIdentifier}/events/{seq}
```

- `aggregateType` セグメント: 集約名 `MessageDispatch` を固定値で使用
- `aggregateId` セグメント: `MessageDispatchIdentifier.value` (ULID 26 文字)
- `seq` セグメント: 0 始まりの append 順序を表す連番。document ID として 19 桁のゼロ埋め整数文字列を使用 (時系列順のクエリで自然順序ソートが可能)
- 楽観的並行制御: `expectedVersion` を events サブコレクションの現在の document 件数と Firestore トランザクション内で照合

## Read Model (Read 側)

```
/dispatches/{messageDispatchIdentifier}
```

- document ID: `MessageDispatchIdentifier.value` (ULID 26 文字)
- 各 MessageDispatchState variant (`Received` / `Validating` / `Expanding` / `Rejected` / `Expanded` / `Cancelled` / `Completed`) は同一 collection 配下に保存し、`state.phase` フィールドで variant を識別する
- `NoDispatch` は projection が存在しないため Read Model に到達しない (`MessageDispatchReceived` イベントを起点に projection 開始)

## intendedAddresses subcollection

```
/dispatches/{messageDispatchIdentifier}/intendedAddresses/{seq}
```

- 親 document: 上記 Read Model document
- `seq` セグメント: 0 始まりの宛先順序を表す連番。document ID として 19 桁のゼロ埋め整数文字列を使用 (intendedAddresses リストの順序を Firestore の自然順序ソートで再現可能とする)
- 1 document = 1 Address。Address の variant を `channel` および `kind` フィールドで識別する
- `Receive` 受領時に Read Model upsert と同じ Firestore トランザクション内で intendedAddresses を一括書き込みする

## RequestIdentity インデックス (一意制約用補助コレクション)

```
/dispatchRequestIdentityIndex/{compositeKey}
```

- `compositeKey` セグメントの構築規則:
  1. `caller` 部: `CallerIdentifier.value` (ULID 26 文字、固定長)
  2. 区切り: `__` (アンダースコア 2 文字)。`IdempotencyKey` の許容文字集合 (ASCII 印字可能 `U+0021`〜`U+007E`) には `_` も含まれるが、固定長 26 文字 + `__` + 残り、というパース規則によって caller と idempotencyKey の境界は一意に確定する
  3. `idempotencyKey` 部: `IdempotencyKey.value` をパーセントエンコード。Firestore document ID は `/` および先頭ピリオドを禁じるため、`/` を `%2F`、`.` を `%2E` (先頭位置のみ) に置換する。`%` 自体も `%25` として escape する (これら 3 文字以外は idempotencyKey の許容文字集合のままとする)
- 本 collection の document が「特定 (caller, idempotencyKey) の組がいずれかの MessageDispatch に紐付いている」事実を表現する
- `Receive` コマンドの永続化は Firestore トランザクション内で「index document 作成 (作成不可なら一意制約違反として trap し、既存の MessageDispatch を返す) + EventStore append + Read Model upsert + intendedAddresses 一括書き込み」を atomic に実行することで一意性と冪等性を担保する
- `MessageDispatchReadRepository.findByRequestIdentity` は本 index document を 1 hop 引き、得られた `dispatch` から `/dispatches/{id}` を 1 hop 引く 2 段読みで実装する
- 終端到達 (`Completed` / `Rejected` / `Cancelled`) 後も index document は削除しない (idempotencyKey の再利用を許可しない)

# 制約

- **ユニーク**: `requestIdentity` (= `(caller, idempotencyKey)` の組) を全 MessageDispatch にわたって一意とする。`/dispatchRequestIdentityIndex/{compositeKey}` collection の document ID 一意性を Firestore トランザクション内で利用して保証する。
- **不変フィールド**: `identifier`、`requestIdentity`、`priority`、`payload`、`intendedAddresses`、`schedule` は `MessageDispatchReceived` イベント以降変更されない。Subscriber は append-only で更新する。
- **ReceivedFields のトップレベル保持**: `Received` 以降のすべての variant が共通で保持する ReceivedFields (identifier / requestIdentity / priority / payload / schedule / timeline) は Read Model document のトップレベルに展開し、variant 固有フィールド (Rejected の reason / Expanded・Cancelled の counters / Cancelled の cancellation) のみ `state.payload` 配下に格納する。`intendedAddresses` は subcollection に分離する。
- **counters の variant 切替**: `state.phase = Expanded` / `Cancelled` のとき `state.payload.counters` は ExpandedCounters の保存形態 (inFlight フィールドを含む) を取り、`state.phase = Completed` のときは CompletedCounters の保存形態 (inFlight フィールドを持たない) を取る。
- **counters 不変条件**: ExpandedCounters は `total = succeeded + failed + filtered + inFlight`、CompletedCounters は `total = succeeded + failed + filtered` を Subscriber 側で保証する。
- **timeline の伝播**: `timeline.createdAt` は `MessageDispatchReceived` 時点の値を維持し、それ以降のイベントでは `timeline.updatedAt` のみが更新される。
- **intendedAddresses の document size**: subcollection に分離することで親 document の Firestore 1 MiB 上限制約を緩和する。subcollection 自体の document 数に Firestore 制限はないため大量送信に耐える。

# マッピング

集約のドメインモデル表現と永続化ストア上の値のマッピング表を記載する。

EventStore 側はイベント列のマッピング、Read Model 側は集約スナップショットのマッピング、subcollection は intendedAddresses のマッピング、index 側は一意制約用 document のマッピングをそれぞれ並置する。共通部品 (`state.phase` + `state.payload` / `payload` (DispatchPayload) / `Address` / `Counters` / `Schedule` / `Cancellation` / `Timeline`) は末尾の「共通サブマッピング」節で 1 度だけ定義し、本表からそこを参照する。

## EventStore マッピング

events サブコレクション配下の 1 document = 1 MessageDispatchEvent。集約のスナップショット保存は行わず、`load` 時に全 events を `evolve` で復元する。

| 集約のフィールド | 永続化ストア上の保存形態 | 永続化ストア上の型 | 備考 |
| - | - | - | - |
| (シーケンス番号) | seq | 整数 | document ID。0 始まりの append 順序 |
| (集約バージョン) | version | 整数 | append 完了後の集約バージョン (= seq + 1) |
| MessageDispatchEvent variant 名 | type | 文字列 | `MessageDispatchReceived` / `MessageDispatchValidationStarted` / `MessageDispatchRejected` / `MessageDispatchExpansionStarted` / `MessageDispatchExpanded` / `MessageDispatchCancelled` / `MessageDispatchCounterUpdated` / `MessageDispatchCompleted` |
| イベント発生時刻 | occurredAt | タイムスタンプ | Firestore 標準のタイムスタンプ |
| イベント本体 | payload | マップ | variant ごとに保持フィールドが異なる。次表参照 |

`payload` の内訳 (event type ごとの保持フィールド):

| event type | payload 配下のフィールド | 備考 |
| - | - | - |
| MessageDispatchReceived | requestIdentity (`caller` + `idempotencyKey`)、priority、payload (共通サブマッピング §DispatchPayload)、intendedAddresses (Address tagged map の配列。Read Model の subcollection と同じスキーマを 1 イベントの array 形式に inline)、schedule (0..1) | event は履歴として完結している必要があるため subcollection 化せず array で保持する。1 MiB 上限を超える場合は MVP 外の課題として後続 ADR で扱う |
| MessageDispatchValidationStarted | (空) | |
| MessageDispatchRejected | reason | RejectionReason の物理表現 |
| MessageDispatchExpansionStarted | (空) | |
| MessageDispatchExpanded | intendedCount | 整数。展開対象の Message 数 |
| MessageDispatchCancelled | cancellation.cancelledAt (タイムスタンプ), cancellation.reason | CancellationReason の物理表現 |
| MessageDispatchCounterUpdated | counters | 共通サブマッピング §ExpandedCounters の保存形態を inline |
| MessageDispatchCompleted | (空) | |

## Read Model マッピング

`/dispatches/{messageDispatchIdentifier}` 配下に集約スナップショットを保存する。`state.phase` で variant を識別する。

| 集約のフィールド | 永続化ストア上の保存形態 | 永続化ストア上の型 | 備考 |
| - | - | - | - |
| identifier.value | (document ID) | 文字列 | ULID。document ID として直接使用 |
| requestIdentity.caller.value | requestIdentity.caller | 文字列 | CallerIdentifier.value (ULID) |
| requestIdentity.idempotencyKey.value | requestIdentity.idempotencyKey | 文字列 | IdempotencyKey.value (生の値、エンコード前) |
| priority | priority | 文字列 | DispatchPriority 物理名 (`High` / `Normal` / `Low`) |
| payload | payload | マップ | 共通サブマッピング §DispatchPayload 参照 |
| schedule | schedule | マップ | 0..1。共通サブマッピング §Schedule 参照 |
| intendedAddresses | (subcollection に分離) | (該当なし) | `/dispatches/{id}/intendedAddresses/{seq}` を参照 |
| state | state | マップ | 共通サブマッピング §state.phase + state.payload 参照 |
| timeline | timeline | マップ | 共通サブマッピング §Timeline 参照 |

## intendedAddresses subcollection マッピング

`/dispatches/{messageDispatchIdentifier}/intendedAddresses/{seq}` 配下の 1 document = 1 Address。

| 集約のフィールド | 永続化ストア上の保存形態 | 永続化ストア上の型 | 備考 |
| - | - | - | - |
| (順序) | (document ID) | 文字列 | 19 桁ゼロ埋め整数。intendedAddresses リスト内の順序を保持 |
| address (variant の channel) | channel | 文字列 | `Email` / `SMS` / `PushFCM` / `PushAPNs` / `LINE` / `Slack` |
| address (variant の kind) | kind | 文字列 | 共通サブマッピング §Address 参照。Email/SMS/PushFCM/PushAPNs では channel と一致した固定値、LINE/Slack では sub-variant 識別子を取る |
| address.value | value | 文字列 | Address variant の値部分。共通サブマッピング §Address 参照 |

## RequestIdentity インデックス マッピング

`/dispatchRequestIdentityIndex/{compositeKey}` 配下の 1 document = 「特定 (caller, idempotencyKey) の組がいずれかの MessageDispatch に紐付いている」事実。

| 集約のフィールド | 永続化ストア上の保存形態 | 永続化ストア上の型 | 備考 |
| - | - | - | - |
| (caller, idempotencyKey) の組 | (document ID) | 文字列 | キー設計 §RequestIdentity インデックスの構築規則に従う |
| requestIdentity.caller.value | caller | 文字列 | CallerIdentifier.value (ULID) |
| requestIdentity.idempotencyKey.value | idempotencyKey | 文字列 | IdempotencyKey.value (生の値、エンコード前)。document ID と冗長だが、document ID から逆引きして元値を復元するコストを回避するため両保持する |
| identifier.value | dispatch | 文字列 | 紐付く MessageDispatchIdentifier.value (ULID) |
| received.timeline.createdAt | linkedAt | タイムスタンプ | `MessageDispatchReceived` イベントの occurredAt |

## 共通サブマッピング

variant 横断で共通に使用する部品を以下に定義する。EventStore 側 payload と Read Model 側の双方から参照する。

### state (`state.phase` + `state.payload`)

MessageDispatchState を tagged document 形式で保存する。`phase` で variant を識別し、variant 固有フィールド (Received / Validating / Expanding には variant 固有フィールドが存在しない) を `payload` 配下に格納する。検索 (`Criteria.phase`) は `state.phase` フィールドに対する where 句で実現する。

`state.phase` の取りうる値:

| 集約のフィールド | 永続化ストア上の保存形態 | 永続化ストア上の型 | 備考 |
| - | - | - | - |
| state (variant 識別子) | state.phase | 文字列 | DispatchStatusPhase 物理名のいずれか (`Received` / `Validating` / `Expanding` / `Rejected` / `Expanded` / `Cancelled` / `Completed`)。`NoDispatch` は Read Model に到達しない |
| state (variant payload) | state.payload | マップ | variant 固有フィールド。phase ごとの内訳は次表 |

`state.payload` の内訳 (phase ごとの保持フィールド):

| state.phase | state.payload 配下のフィールド | 備考 |
| - | - | - |
| Received | (空) | ReceivedFields はトップレベルに保存される |
| Validating | (空) | |
| Expanding | (空) | |
| Rejected | reason | RejectionReason の物理表現 |
| Expanded | counters (ExpandedCounters の保存形態) | 共通サブマッピング §ExpandedCounters 参照 |
| Cancelled | counters (ExpandedCounters の保存形態), cancellation (`cancelledAt` + `reason`) | counters は共通サブマッピング §ExpandedCounters 参照、cancellation は §Cancellation 参照 |
| Completed | counters (CompletedCounters の保存形態) | 共通サブマッピング §CompletedCounters 参照 |

### payload (`payload.kind` + variant 固有フィールド)

DispatchPayload を tagged document 形式で保存する。`kind` で variant を識別する。

| 集約のフィールド | 永続化ストア上の保存形態 | 永続化ストア上の型 | 備考 |
| - | - | - | - |
| payload (variant 識別子) | payload.kind | 文字列 | `DirectContent` または `TemplateBound` |
| DirectContent.content | payload.content | マップ | DirectContent 時のみ。Content の variant tagged map (`payload.content.channel` + Email/SMS/Push/LINE/Slack の Content 構造をそのまま展開) |
| TemplateBound.template.value | payload.template | 文字列 | TemplateBound 時のみ。TemplateIdentifier.value (ULID) |
| TemplateBound.values | payload.values | 配列 | TemplateBound 時のみ。各要素は TemplateVariableValue のマップ (`name` + `value`) |

### Address (intendedAddresses 1 要素)

Address は variant 多数。1 要素を以下のフィールドで表現する (`channel` + `kind` + `value` の三段)。

| 集約のフィールド | 永続化ストア上の保存形態 | 永続化ストア上の型 | 備考 |
| - | - | - | - |
| address (channel 識別) | channel | 文字列 | `Email` / `SMS` / `PushFCM` / `PushAPNs` / `LINE` / `Slack` |
| address (variant 識別) | kind | 文字列 | Email/SMS/PushFCM/PushAPNs では channel と同一値。LINE では `LineUser` / `LineGroup` / `LineRoom`。Slack では `SlackPublicChannel` / `SlackPrivateChannel` / `SlackDirectMessage` / `SlackUser` |
| address.value | value | 文字列 | Address variant の値部分 (EmailAddress.value / SMSPhoneNumber.value / FCMRegistrationToken.value / APNsDeviceToken.value / LineUser等の.value / SlackUser等の.value のいずれか) |

### ExpandedCounters

`Expanded` および `Cancelled` の `state.payload.counters` に保存する集計値。

| 集約のフィールド | 永続化ストア上の保存形態 | 永続化ストア上の型 | 備考 |
| - | - | - | - |
| counters.total | counters.total | 整数 | 0 以上 |
| counters.succeeded | counters.succeeded | 整数 | 0 以上 |
| counters.failed | counters.failed | 整数 | 0 以上 |
| counters.filtered | counters.filtered | 整数 | 0 以上 |
| counters.inFlight | counters.inFlight | 整数 | 0 以上。Expanded / Cancelled でのみ存在 |
| counters.lastAggregatedAt | counters.lastAggregatedAt | タイムスタンプ | 最終集計時刻 |

### CompletedCounters

`Completed` の `state.payload.counters` に保存する集計値。`inFlight` フィールドを保存形態として持たないことで「`Completed` 状態なのに inFlight > 0」を表現不能とする。

| 集約のフィールド | 永続化ストア上の保存形態 | 永続化ストア上の型 | 備考 |
| - | - | - | - |
| counters.total | counters.total | 整数 | 0 以上 |
| counters.succeeded | counters.succeeded | 整数 | 0 以上 |
| counters.failed | counters.failed | 整数 | 0 以上 |
| counters.filtered | counters.filtered | 整数 | 0 以上 |
| counters.lastAggregatedAt | counters.lastAggregatedAt | タイムスタンプ | |

### Schedule

集約フィールド `schedule` (0..1) を以下のサブマップで保存する。フィールドが存在しない (= 即時送信) ときは `schedule` フィールド自体を持たない。

| 集約のフィールド | 永続化ストア上の保存形態 | 永続化ストア上の型 | 備考 |
| - | - | - | - |
| schedule.scheduledAt | schedule.scheduledAt | タイムスタンプ | 予約配信時刻 |

### Cancellation

`Cancelled` variant の `state.payload.cancellation` に保存する。

| 集約のフィールド | 永続化ストア上の保存形態 | 永続化ストア上の型 | 備考 |
| - | - | - | - |
| cancellation.cancelledAt | cancellation.cancelledAt | タイムスタンプ | `received.timeline.createdAt` 以降 |
| cancellation.reason | cancellation.reason | 文字列 | CancellationReason の物理表現 |

### Timeline

集約フィールド `timeline` を以下の形でマップとして保存する。

| 集約のフィールド | 永続化ストア上の保存形態 | 永続化ストア上の型 | 備考 |
| - | - | - | - |
| timeline.createdAt | timeline.createdAt | タイムスタンプ | Firestore 標準のタイムスタンプ。`MessageDispatchReceived` 発生時刻で確定し以降変更されない |
| timeline.updatedAt | timeline.updatedAt | タイムスタンプ | Firestore 標準のタイムスタンプ。最後に evolve された MessageDispatchEvent の occurredAt |

# 変更履歴

設計に修正が行われた時以下の情報を記載する

- 著者: lihs
- 最終更新: 2026 年 5 月 8 日
- 変更点: 初版作成 (MessageDispatch 集約の EventStore / Read Model / intendedAddresses subcollection / RequestIdentity index の 4 系統マッピングを定義)
