# 内部 ACL (受信 BC 翻訳ルール)

# コンテキスト

- 本ファイルは SuppressionAndOptOut BC が他 BC events を購読し、本 BC モデル (SuppressionList / OptOutList のコマンド) へ翻訳するルールを定義する。
- ADR-010 §10-4 / §10-5 の依存方向ルール `送信BC.events ← 受信BC.acl ← 受信BC.domain` に従う。
- 本 BC は 3 つの送信側 BC からの events を購読する: Delivery BC (`MessageBounced`)、CallerManagement BC (`CallerArchived`)、WebhookIngestion BC (`EmailSpamReported`)。
- 翻訳実装は ADR-009 §9-7 の Subscriber 3 種に分散する。

# 購読対象 events 一覧

| 送信側 BC | 元 event | 受信 Subscriber (本 BC 内) | 翻訳先 (本 BC コマンド) |
|---|---|---|---|
| Delivery BC | MessageBounced | suppression-list-auto-update-subscriber | `SuppressionList.AddSuppressionEntry(address, reason=HardBounce, source=Automatic, occurredAt)` |
| WebhookIngestion BC | EmailSpamReported | suppression-list-auto-update-subscriber | `SuppressionList.AddSuppressionEntry(address, reason=SpamReport, source=Automatic, occurredAt)` |
| CallerManagement BC | CallerArchived | suppression-list-archive-subscriber | `SuppressionList.ArchiveList` (当該 Caller 配下の Active な SuppressionList 各々に発行) |
| CallerManagement BC | CallerArchived | opt-out-list-archive-subscriber | `OptOutList.ArchiveList` (当該 Caller 配下の Active な OptOutList 各々に発行) |

# 翻訳ルール 1: Delivery BC `MessageBounced` → SuppressionList `AddSuppressionEntry`

## Subscriber

`suppression-list-auto-update-subscriber` (一次ソース: `../../subscribers/suppression-list-auto-update.md`)

## 元 event の構造 (Delivery BC `MessageBounced`)

| フィールド | 型 | 備考 |
|---|---|---|
| eventIdentifier | EventIdentifier | 冪等性キー |
| aggregateIdentifier | MessageIdentifier | 元 Message 集約の識別子 |
| occurredAt | Instant | バウンス確定時刻 |
| payload.at | Instant | エンドポイント到達失敗時刻 |

> 注: `MessageBounced` の payload には `address` / `errorCode` が直接含まれない。本 Subscriber は `MessageEventStore.load(messageIdentifier)` で Message 集約を復元し、`message.address` と `state.attempts.last().outcome.errorCode` を参照経路で引き当てる (詳細は `../../subscribers/suppression-list-auto-update.md`)。

## 翻訳手順

1. `MessageBounced.aggregateIdentifier` (= MessageIdentifier) を取得
2. `MessageEventStore.load(messageIdentifier)` で Message events を取得し evolve で集約復元 → `message.address` および `state.attempts.last().outcome.errorCode` を取得
3. `SuppressionPolicy.classifyBounce(message.address.channel, errorCode)` で HardBounce / SpamReport / SoftBounce を判定
   - SoftBounce → ack のみ、本 BC への翻訳なし (skip)
4. `MessageDispatchEventStore.load(message.dispatch)` で Dispatch events を取得し evolve で `dispatch.caller` (CallerIdentifier) を解決
5. `SuppressionListIdentifier(caller=dispatch.caller, channel=message.channel)` を構成
6. 判定結果に応じて以下のコマンドを発行:
   - HardBounce: `AddSuppressionEntry(address=message.address, reason=HardBounce(providerErrorCode=errorCode), source=Automatic, occurredAt=event.occurredAt)`
   - SpamReport: `AddSuppressionEntry(address=message.address, reason=SpamReport, source=Automatic, occurredAt=event.occurredAt)`
7. 集約 state に応じた events 列を `SuppressionListEventStore.appends` で永続化
   - state が `NoList` のとき: `[SuppressionListInitialized, SuppressionEntryAdded]`
   - state が `Active` のとき: `[SuppressionEntryAdded]` (entry 既存なら no-op で空イベント列)

## 翻訳テーブル (フィールド対応)

| 翻訳先コマンド引数 | 元 event / 補助参照 | 備考 |
|---|---|---|
| address | Message 集約の `message.address` (補助参照) | MessageBounced 自体には含まれず、`MessageEventStore.load` で復元した Message 集約から取得 |
| reason (HardBounce) | `state.attempts.last().outcome.errorCode` (補助参照) | `SuppressionPolicy.classifyBounce` で HardBounce 判定された場合、`HardBounce(providerErrorCode=errorCode)` を構成 |
| reason (SpamReport) | (errorCode 由来の判定) | `SuppressionPolicy.classifyBounce` で SpamReport 判定された場合、`SpamReport` を構成 |
| source | (固定) | `SuppressionSource.Automatic` |
| occurredAt | `MessageBounced.occurredAt` | 直接マッピング |
| listIdentifier.caller | `dispatch.caller` (補助参照、`MessageDispatchEventStore.load(message.dispatch)` 経由) | Message → Dispatch → Caller の解決チェーン |
| listIdentifier.channel | `message.channel` (補助参照) | Message 集約のフィールド |

## 失敗ケースと冪等性

- SoftBounce: 翻訳せず ack (副作用なし)。
- 既存 entry (同一 address): SuppressionList Decider が空イベント列を返し no-op (集約レベルの冪等性、`suppression-list.md` Decider テーブル参照)。
- `MessageEventStore.load` / `MessageDispatchEventStore.load` / `SuppressionListEventStore.appends` の I/O 失敗: nack して Pub/Sub の retry。
- `SuppressionPolicy` 判定不能 (未知 errorCode): デフォルトで SoftBounce 扱い、未知 errorCode を audit log に記録 (`../../subscribers/suppression-list-auto-update.md` の失敗時挙動参照)。

# 翻訳ルール 1-B: WebhookIngestion BC `EmailSpamReported` → SuppressionList `AddSuppressionEntry`

> ADR-011 §11-1 ケース B を根拠とする。`EmailSpamReported` を購読し SuppressionList コマンドを発行する責務は WebhookIngestion BC の handler ではなく本 BC の `suppression-list-auto-update-subscriber` が担う (ADR-010 §10-5 の依存方向ルール `送信BC.events ← 受信BC.acl ← 受信BC.domain` を遵守)。

## Subscriber

`suppression-list-auto-update-subscriber` (一次ソース: `../../subscribers/suppression-list-auto-update.md`)。`MessageBounced` (Delivery BC) と本 event の 2 系統を購読する。

## 元 event の構造 (WebhookIngestion BC `EmailSpamReported`)

| フィールド | 型 | 備考 |
|---|---|---|
| eventIdentifier | EventIdentifier | 冪等性キー |
| messageIdentifier | MessageIdentifier (0..1) | SendGrid `event[].custom_args` 由来 |
| callerIdentifier | CallerIdentifier | 本 event の payload で provided。SuppressionList 鍵解決のキー (`../webhook-ingestion/normalized-events.md` §EmailSpamReported を参照) |
| source | EmailAddress | スパム報告対象の Email アドレス。SuppressionList 登録時の対象 address |
| occurredAt | Instant | スパム報告確定時刻 |
| at | Instant | (envelope の `occurredAt` と同値) |

## 翻訳手順

1. `EmailSpamReported.callerIdentifier` を取得 (event payload に含まれる)
2. `SuppressionListIdentifier(caller=event.callerIdentifier, channel=Email)` を構成 (本 event は Email チャネル固定)
3. `SuppressionList.decide(AddSuppressionEntry(address=event.source, reason=SpamReport, source=Automatic, occurredAt=event.at), state)` を呼ぶ
4. 集約 state に応じた events 列を `SuppressionListEventStore.appends` で永続化
   - state が `NoList` のとき: `[SuppressionListInitialized, SuppressionEntryAdded]`
   - state が `Active` のとき: `[SuppressionEntryAdded]` (entry 既存なら no-op で空イベント列)
5. `EventBus.publishes(events)` で発行

## 翻訳テーブル (フィールド対応)

| 翻訳先コマンド引数 | 元 event 由来 | 備考 |
|---|---|---|
| address | `EmailSpamReported.source` | EmailAddress (スパム報告対象) |
| reason | (固定) | `SuppressionReason.SpamReport` |
| source | (固定) | `SuppressionSource.Automatic` |
| occurredAt | `EmailSpamReported.at` | 直接マッピング |
| listIdentifier.caller | `EmailSpamReported.callerIdentifier` | 直接マッピング |
| listIdentifier.channel | (固定 Email) | 本 event は Email 経路 |

## 失敗ケースと冪等性

- `eventIdentifier` を冪等性キーとして扱う。
- 既存 entry (同一 source) は SuppressionList Decider が空イベント列を返し no-op (集約レベルの冪等性、`suppression-list.md` Decider テーブル参照)。
- `SuppressionListEventStore.appends` の I/O 失敗: nack して Pub/Sub の retry。
- `callerIdentifier` 解決失敗 (WebhookIngestion BC payload 欠損): DLQ 退避 + 警告ログ (本 BC は WebhookIngestion BC の payload schema に依存し、欠損は破壊的変更とみなす)。

# 翻訳ルール 2: CallerManagement BC `CallerArchived` → SuppressionList `ArchiveList`

## Subscriber

`suppression-list-archive-subscriber` (一次ソース: `../../subscribers/suppression-list-archive.md`)

## 元 event の構造 (CallerManagement BC `CallerArchived`)

| フィールド | 型 | 備考 |
|---|---|---|
| eventIdentifier | EventIdentifier | 冪等性キー |
| aggregateIdentifier | CallerIdentifier | アーカイブされた Caller 集約の識別子 |
| occurredAt | Instant | アーカイブ確定時刻 |
| payload.source | ArchiveSource | RequestedByCaller / OperatorOverride / SystemAutomatic (ADR-006)。本 Subscriber は参照しない (3 経路すべてに対して同一の連鎖を実行) |

## 翻訳手順

1. `CallerArchived.aggregateIdentifier` (= CallerIdentifier) を取得 (本 BC の `caller-snapshot.md` の Caller snapshot に対応)
2. `SuppressionListReadRepository.search(Criteria { caller=callerIdentifier, phase=Active })` で当該 Caller 配下の Active な SuppressionList を列挙 (最大 6 件 = Channel 種類数)
3. 取得した各 SuppressionList について以下を繰り返す:
   1. `SuppressionListEventStore.load(list.identifier)` で events 取得 → `evolve` で state 復元
   2. state が `Active` 以外なら skip (eventual consistency による Read Model と EventStore のずれを吸収)
   3. `SuppressionList.decide(ArchiveList, state)` を呼び `[SuppressionListArchived]` を取得
   4. `SuppressionListEventStore.appends(list.identifier, events, expectedVersion=events.length)` で永続化
   5. `EventBus.publishes(events)` で発行

## 翻訳テーブル (フィールド対応)

| 翻訳先 | 元 event 由来 | 備考 |
|---|---|---|
| listIdentifier (列挙キー) | `CallerArchived.aggregateIdentifier` (= CallerIdentifier) | `Criteria.caller` に渡し、SuppressionListReadRepository.search で列挙 |
| ArchiveList コマンド | (引数なし) | 各 SuppressionList に対して個別に発行 |
| occurredAt (本 BC events) | `CallerArchived.occurredAt` を継承する形で `SuppressionListArchived.occurredAt` に伝播 | UTC で保持 |

## 失敗ケースと冪等性

- `eventIdentifier` を冪等性キーとして扱う (`CallerArchived` の重複配送に対応)。
- 個別 SuppressionList が既に `Archived` (Read Model 遅延等で search 結果に紛れ込んだ場合): state 判定で skip。Decider 側の事前条件 (`InvalidStateForCommand`) でも防御的に reject される。
- `expectedVersion` 競合 (並列で他 Subscriber や UC が同集約を更新): 最新 events を再 load → state 判定 → 再評価 (楽観的同時実行制御)。
- 部分的失敗 (6 件中の一部失敗): nack → Pub/Sub retry。冪等性により再実行で正しく完了する。

# 翻訳ルール 3: CallerManagement BC `CallerArchived` → OptOutList `ArchiveList`

## Subscriber

`opt-out-list-archive-subscriber` (一次ソース: `../../subscribers/opt-out-list-archive.md`)

## 元 event の構造

翻訳ルール 2 と同一 (`CallerArchived` の同一 event を別 Subscriber が独立購読する)。

## 翻訳手順

1. `CallerArchived.aggregateIdentifier` (= CallerIdentifier) を取得
2. `OptOutListReadRepository.search(Criteria { caller=callerIdentifier, phase=Active })` で当該 Caller 配下の Active な OptOutList を列挙 (最大 6 件)
3. 取得した各 OptOutList について以下を繰り返す:
   1. `OptOutListEventStore.load(list.identifier)` で events 取得 → `evolve` で state 復元
   2. state が `Active` 以外なら skip
   3. `OptOutList.decide(ArchiveList, state)` を呼び `[OptOutListArchived]` を取得
   4. `OptOutListEventStore.appends(list.identifier, events, expectedVersion=events.length)` で永続化
   5. `EventBus.publishes(events)` で発行

## 翻訳テーブル (フィールド対応)

| 翻訳先 | 元 event 由来 | 備考 |
|---|---|---|
| listIdentifier (列挙キー) | `CallerArchived.aggregateIdentifier` (= CallerIdentifier) | `Criteria.caller` に渡し、OptOutListReadRepository.search で列挙 |
| ArchiveList コマンド | (引数なし) | 各 OptOutList に対して個別に発行 |
| occurredAt (本 BC events) | `CallerArchived.occurredAt` を継承する形で `OptOutListArchived.occurredAt` に伝播 | UTC で保持 |

## 失敗ケースと冪等性

翻訳ルール 2 と対称 (SuppressionList を OptOutList に置き換えた構造)。

# Subscriber 配置と独立性

- `suppression-list-archive-subscriber` と `opt-out-list-archive-subscriber` は、同一の `CallerArchived` event を独立に購読する 2 つの Subscriber である。両者は ADR-009 §9-7 でそれぞれ別サービスとして配置される (Cloud Run 単位で独立)。
- 一方の Subscriber が失敗しても他方の処理に影響しない (独立配信のため)。
- `suppression-list-auto-update-subscriber` は Delivery BC events 系統の独立 Subscriber で、CallerArchived の購読には関与しない。

# 翻訳の境界

本 ACL は **送信側 events のスキーマ** に依存し、**送信側 BC の集約状態** には依存しない。

| 依存可 | 依存不可 |
|---|---|
| `MessageBounced.aggregateIdentifier` (MessageIdentifier) | Message 集約の `state` フィールド構造 (受信側で `MessageEventStore.load` 経由で復元する場合のみ、Delivery BC の Published Language に従う必要あり) |
| `CallerArchived.aggregateIdentifier` (CallerIdentifier) | Caller 集約の `state` (Active / Archived) フィールド構造 |
| `CallerArchived.occurredAt` | CallerManagement BC が ReadModel に保持する Caller の中間表現 |

> 補足: `suppression-list-auto-update-subscriber` は Delivery BC の Message 集約を `MessageEventStore.load` で復元するため、Delivery BC の集約構造に間接的に依存する。これは ADR-009 §9-7 で確定した「Subscriber は他 BC の EventStore に直接アクセスする」設計に基づく。送信側 BC が events スキーマを変更した場合は本 ACL のテストで検出する (ADR-010 §10-4)。

# 関連

- ADR-009 §9-7: 本 BC の Subscriber 3 種 (`suppression-list-auto-update-subscriber` / `suppression-list-archive-subscriber` / `opt-out-list-archive-subscriber`) のサービス配置
- ADR-010 §10-4: Published Language + 受信 BC ACL
- ADR-010 §10-5: 依存方向ルール
- ADR-011 §11-1 ケース B: WebhookIngestion BC `EmailSpamReported` → SuppressionAndOptOut BC 内 Subscriber 経由翻訳の根拠
- 一次ソース Subscriber: `../../subscribers/suppression-list-auto-update.md` / `../../subscribers/suppression-list-archive.md` / `../../subscribers/opt-out-list-archive.md`
- 元 BC events: Delivery BC `events.md` (MessageBounced) / CallerManagement BC `events.md` (CallerArchived) / WebhookIngestion BC `normalized-events.md` (EmailSpamReported)
- 本 BC 集約: `suppression-list.md` / `opt-out-list.md`
- 本 BC events: `events.md`
