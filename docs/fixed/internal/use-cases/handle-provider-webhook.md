# プロバイダ Webhook 処理ユースケース

## 概要

外部通知プロバイダ (SendGrid / Plivo 等) が発行する配信状態 Webhook を契機に、Message 集約に状態遷移を反映する内部ユースケース。
Pub/Sub の at-least-once 配信に伴う重複イベントは Decider の `canTransitionTo` 判定で no-op として吸収する。
バウンス系 (`Bounced` / `Undelivered` / `Failed`) は本 UC では `MarkAsBounced` のみを発行し、HardBounce 判定と SuppressionList 自動登録は SuppressionListUpdater Subscriber に委譲する。
SpamReport のように Message の状態遷移とは独立に SuppressionList 登録のみが必要なシグナルは、本 UC が直接 SuppressionList 集約に `AddSuppressionEntry` を発行する。

## Bounded Context

主: WebhookIngestion BC (`../bounded-contexts/webhook-ingestion/`)。外部プロバイダ Webhook の受信・署名検証・正規化を担当。

下流: Delivery BC (`../bounded-contexts/delivery/`) で Message 状態遷移 (Delivered / Bounced / Read / Clicked)、SpamReport 経由で SuppressionAndOptOut BC (`../bounded-contexts/suppression-and-opt-out/`) で SuppressionEntry 追加。

## 主アクター

チャネル別 Webhook ハンドラ (Email: `EmailWebhookHandler`、SMS: `SMSWebhookHandler`)。
内部 (個別 Webhook イベントの反映) ユースケース、HTTP 応答なし。

## トリガー

Pub/Sub `email-webhook-events` / `sms-webhook-events` トピックの subscription 受信。
配送される message には、署名検証済みの Webhook payload (1 イベント = 1 Pub/Sub message) が含まれる。

> 受信エンドポイント (`email-webhook-receiver` / `sms-webhook-receiver`) の署名検証 (ECDSA / HMAC-SHA256) と再生攻撃防止のタイムスタンプ判定はインフラ層の責務として ADR-003 §5 / ADR-004 §4 で確定済み。受信エンドポイントは検証成功後に payload を Pub/Sub にそのまま publish して即時 ack するため、本 UC は publish 後の subscriber として起動する。

## 入力

Pub/Sub message のペイロードは、署名検証済みの Webhook イベント 1 件分を以下の構造で保持する。

| フィールド名 | 論理名 | 型 | 保持数 | 備考 |
| - | - | - | - | - |
| messageIdentifier | メッセージ識別子 | MessageIdentifier | 0..1 | Email: `event[].custom_args.messageIdentifier`、SMS: Status Callback URL のクエリパラメータから抽出。送信時に必ず設定するため通常は存在 |
| providerMessage | プロバイダメッセージ識別子 | ProviderMessageIdentifier | 0..1 | Email: `sg_message_id`、SMS: `MessageSid`。messageIdentifier 不在時の補助突合用 |
| eventType | イベント種別 | (チャネル別 variant、後述) | 1 | チャネルごとの variant 表のいずれか |
| occurredAt | 発生時刻 | 日時 | 1 | Email: `event[].timestamp` (Unix epoch 秒) を変換、SMS: callback の timestamp |
| errorCode | エラーコード | 文字列 | 0..1 | バウンス系のとき設定。後続 Subscriber の HardBounce 判定で参照 |
| reason | 失敗理由 | 文字列 | 0..1 | プロバイダ固有の失敗説明 (Email: SMTP code、SMS: errorMessage 等) |

### Email チャネルの eventType (`acl/message/email.md` §2 参照)

| variant | 由来 (Webhook 上の表現) |
| - | - |
| Delivered | `event[].event = "delivered"` |
| Bounced | `event[].event = "bounce"` |
| SpamReport | `event[].event = "spamreport"` |
| Opened | `event[].event = "open"` |
| Clicked | `event[].event = "click"` |

### SMS チャネルの eventType (`acl/message/sms.md` §2 / ADR-004 §5 参照)

| variant | 由来 (Webhook 上の表現) |
| - | - |
| Delivered | `MessageStatus = "delivered"` |
| Undelivered | `MessageStatus = "undelivered"` |
| Failed | `MessageStatus = "failed"` |

> 中間ステータス (`queued` / `sending` / `sent` 等) は受信エンドポイント側で破棄済みのため本 UC には到達しない (ADR-004 §5)。

### 入力検証ルール

- `messageIdentifier` または `providerMessage` のいずれかが存在すること (両方欠落なら破棄)
- `eventType` が当該チャネルの既知 variant に該当すること (未知 variant は破棄)
- Email の `Bounced` / SMS の `Undelivered` / `Failed` で `errorCode` が存在することは必須としない (プロバイダ実装によって省略され得る、未指定時は SoftBounce 既定として扱う)

## 前提条件 (Precondition)

- 対象 Message が EventStore に存在し、`messageIdentifier` で逆引き可能
- 当該ハンドラのチャネル (Email / SMS) と Message の `channel` が一致

## 主シナリオ (Main Flow): 状態反映

### シーケンス図

```mermaid
sequenceDiagram
    participant Handler as ProviderWebhookHandler
    participant MStore as MessageEventStore
    participant Message as Message (Decider)
    participant DispatchRead as MessageDispatchReadRepository
    participant SLStore as SuppressionListEventStore
    participant SuppressionList as SuppressionList (Decider)
    participant Bus as EventBus

    Handler->>Handler: payload を parse、messageIdentifier を抽出
    Handler->>MStore: load(messageIdentifier)
    MStore-->>Handler: events[]
    Handler->>Message: evolve(events) → state
    Note over Handler,Message: state.channel ≠ ハンドラのチャネル → 代替: チャネル不一致

    alt eventType ∈ {Delivered, Bounced, Undelivered, Failed, Opened, Clicked}
        Handler->>Message: decide(MarkAsDelivered/MarkAsBounced/MarkAsRead/MarkAsClicked, state)
        Message-->>Handler: [MessageDelivered | MessageBounced | MessageRead | MessageClicked]
        Note over Handler,Message: InvalidStateForCommand → 代替: 重複処理 / 状態不整合
        Handler->>MStore: appends(messageIdentifier, events, expectedVersion)
        Handler->>Bus: publishes(events)
    else eventType = SpamReport
        Handler->>DispatchRead: find(state.dispatch)
        DispatchRead-->>Handler: messageDispatch
        Handler->>SLStore: load((messageDispatch.caller, state.channel))
        SLStore-->>Handler: events[]
        Handler->>SuppressionList: evolve(events) → slState
        Handler->>SuppressionList: decide(AddSuppressionEntry(state.address, SpamReport, Automatic, occurredAt), slState)
        SuppressionList-->>Handler: [SuppressionListInitialized?, SuppressionEntryAdded]
        Handler->>SLStore: appends((caller, channel), events, expectedVersion)
        Handler->>Bus: publishes(events)
    end
```

### 詳細ステップ

1. **ProviderWebhookHandler** が Pub/Sub message を受信
2. **ProviderWebhookHandler** が payload を parse して `messageIdentifier` および `eventType` を抽出
   - `messageIdentifier` 不在 → 代替: **逆引き不能 (Unknown Message)**
   - `eventType` が当該チャネルの既知 variant に該当しない → 代替: **未知 variant**
3. **ProviderWebhookHandler** が `MessageEventStore.load(messageIdentifier)` で events を取得
   - 結果が空 (Message 不存在) → 代替: **逆引き不能 (Unknown Message)**
4. **ProviderWebhookHandler** が `evolve` で fold し、現在 state を復元
   - `state.channel` がハンドラのチャネルと不一致 → 代替: **チャネル不一致**
5. **ProviderWebhookHandler** が `eventType` に応じて分岐:
   - `Delivered` → `Message.decide(MarkAsDelivered(at=occurredAt), state)`
   - `Bounced` / `Undelivered` / `Failed` → `Message.decide(MarkAsBounced(at=occurredAt), state)`
   - `Opened` → `Message.decide(MarkAsRead(at=occurredAt), state)`
   - `Clicked` → `Message.decide(MarkAsClicked(at=occurredAt), state)`
   - `SpamReport` → ステップ 7 へ (Message へのコマンド発行はせず SuppressionList のみ更新)
   - decide が `InvalidStateForCommand` を返却 → 代替: **重複処理 / 状態不整合**
6. **ProviderWebhookHandler** が `MessageEventStore.appends(messageIdentifier, events, expectedVersion)` で永続化、`EventBus.publishes(events)` で発行 → SpamReport 以外の variant ではここで終了
7. **ProviderWebhookHandler** が `MessageDispatchReadRepository.find(state.dispatch)` で MessageDispatch を取得し、`messageDispatch.caller` を解決
8. **ProviderWebhookHandler** が `SuppressionListIdentifier.from(caller, state.channel)` で識別子を構成し、`SuppressionListEventStore.load(identifier)` で events を取得
9. **ProviderWebhookHandler** が `evolve` で SuppressionList state を復元
10. **ProviderWebhookHandler** が `SuppressionList.decide(AddSuppressionEntry(state.address, SpamReport, Automatic, occurredAt), slState)` を呼ぶ
    - 戻り値: `[SuppressionListInitialized(caller, channel), SuppressionEntryAdded(address, SpamReport, Automatic)]` (NoList の場合)
    - 既存 Active state で同一 address のエントリが存在する場合は no-op (空のイベントリスト)
    - `ChannelMismatch` を返却 → 代替: **SuppressionList チャネル不一致**
11. **ProviderWebhookHandler** が `SuppressionListEventStore.appends(identifier, events, expectedVersion)` で永続化、`EventBus.publishes(events)` で発行

## 代替シナリオ (Alternative Flow)

### 重複処理 / 状態不整合 (InvalidStateForCommand)

- **発生条件**: ステップ 5 で `Message.decide` が `InvalidStateForCommand` を返却 (例: `Delivered` 状態で再度 `Delivered` イベント受信、`Bounced` 状態で `Read` イベント受信)
- **動作**: 何もせず ack して終了 (Pub/Sub の at-least-once 配信を吸収)
- **結果**:
  - 発行イベント: なし
  - 永続化: なし

> 注: 重複イベントは通常時の正常動作として扱う。Decider の `canTransitionTo` 仕様で同状態への再遷移は `false` と返り、`decide` 側で `InvalidStateForCommand` として拒否される (`domains/message.md` 参照)。

### 逆引き不能 (Unknown Message)

- **発生条件**: ステップ 2 で `messageIdentifier` が payload に存在しない、またはステップ 3 で `MessageEventStore.load` の結果が空
- **動作**: ack して終了
- **結果**:
  - 発行イベント: なし
  - 永続化: なし
  - 後続: AuditLogger が当該 Pub/Sub message を `unknown_message_webhook` として監査ログに記録 (運用調査用)

> 注: `providerMessage` のみが存在し `messageIdentifier` が不在の場合の `ProviderMessageIdentifier` 経由の逆引き経路は本 UC では扱わない。送信時の `custom_args.messageIdentifier` 設定 (`acl/message/email.md` §1) および StatusCallback URL のクエリ埋込 (`acl/message/sms.md` §1) を必須運用として担保する。

### チャネル不一致 (Channel Mismatch)

- **発生条件**: ステップ 4 で `state.channel` がハンドラのチャネルと不一致 (例: `EmailWebhookHandler` が `channel = SMS` の Message を受け取った)
- **動作**: ack して終了
- **結果**:
  - 発行イベント: なし
  - 永続化: なし
  - 後続: AuditLogger が `channel_mismatch` として監査ログに記録、即時アラート対象 (受信エンドポイント側のルーティング異常を示唆)

### 未知 variant (Unknown Variant)

- **発生条件**: ステップ 2 で `eventType` がチャネルの既知 variant に該当しない (プロバイダが将来追加した未対応 event)
- **動作**: ack して終了
- **結果**:
  - 発行イベント: なし
  - 永続化: なし
  - 後続: AuditLogger が `unknown_variant` として監査ログに記録、運用フィードバックで variant 表を更新する判断材料とする

### SuppressionList チャネル不一致 (SuppressionList ChannelMismatch、SpamReport 経路のみ)

- **発生条件**: ステップ 10 で `SuppressionList.decide` が `ChannelMismatch` を返却 (`SuppressionListIdentifier.channel` と `address.channel` が不一致)
- **動作**: ack して終了。ステップ 6 の Message 状態遷移は既に永続化済みのため副作用なし
- **結果**:
  - 発行イベント: なし (SuppressionList 側)
  - 永続化: なし (SuppressionList 側)
  - 後続: AuditLogger が即時アラート対象 (Message と SuppressionList の channel 整合崩れを示唆する設計矛盾)

### バウンス系の HardBounce 判定 (Subscriber 委譲)

- **発生条件**: ステップ 5 で `Bounced` / `Undelivered` / `Failed` variant に対する `MarkAsBounced` を発行
- **動作**: 本 UC は `MessageBounced(at)` を発行するのみ。HardBounce / SoftBounce の分類および SuppressionList への自動登録は **本 UC の責務外**
- **結果**:
  - 発行イベント: `MessageBounced(at)`
  - 後続: `SuppressionListUpdater` Subscriber が `MessageBounced` を購読し、`SuppressionPolicy.classifyBounce(channel, errorCode)` で HardBounce 判定を行ったうえで `AddSuppressionEntry(reason=HardBounce(errorCode), source=Automatic)` を発行する (`subscribers/suppression-list-auto-update.md` 参照)

## 事後条件 (Postcondition)

### 主シナリオ完了時 (Delivered / Bounced / Read / Clicked)

- Message が対応する状態 (Delivered / Bounced / Read / Clicked) に遷移し永続化
- 該当する `MessageDelivered` / `MessageBounced` / `MessageRead` / `MessageClicked` event が EventStore に append され EventBus で publish 済み
- 後続:
  - `AuditLogger` が監査ログに記録
  - Bounced の場合: `SuppressionListUpdater` が HardBounce 判定で SuppressionList に自動登録、`DispatchCounterUpdater` が失敗カウンターを更新、`CallerWebhookNotifier` が Caller の Webhook URL に失敗通知
  - Delivered の場合: `DispatchCounterUpdater` が到達確認カウンターを更新、`CallerWebhookNotifier` が Caller の Webhook URL に到達通知
  - Read / Clicked の場合: `CallerWebhookNotifier` が Caller の Webhook URL に閲覧通知

### 主シナリオ完了時 (SpamReport)

- Message 状態は変更されない (Delivered / Read / Clicked などの直前状態を維持)
- SuppressionList が `Active` 状態で当該 entry を保持
- `SuppressionEntryAdded(address, reason=SpamReport, source=Automatic)` event (NoList → Active 遷移時は先行する `SuppressionListInitialized(caller, channel)`) が EventStore に append され EventBus で publish 済み
- 後続:
  - `AuditLogger` が監査ログに記録

### 代替シナリオ (重複処理 / 逆引き不能 / チャネル不一致 / 未知 variant / SuppressionList チャネル不一致) 完了時

- システム状態に変化なし (重複処理を除き AuditLogger が監査ログに記録)

## 出力

なし (内部ユースケース、HTTP 応答なし)。

## 関連集約

| 集約 | 役割 | アクセス方法 |
| - | - | - |
| Message | 主集約。`MarkAsDelivered` / `MarkAsBounced` / `MarkAsRead` / `MarkAsClicked` を発行 | `decide` + `evolve` |
| SuppressionList | SpamReport 経路で `AddSuppressionEntry` を発行 | `decide` + `evolve` |
| MessageDispatch | SpamReport 経路で `caller` 解決の中継として参照のみ | ReadRepository |

## 関連 Repository / EventStore

| 種別 | 名前 | メソッド | 用途 |
| - | - | - | - |
| EventStore | `MessageEventStore` | `load`, `appends` | Message events 復元 + 状態遷移 event 永続化 |
| EventStore | `SuppressionListEventStore` | `load`, `appends` | SpamReport 経路の SuppressionList events 復元 + 永続化 |
| ReadRepository | `MessageDispatchReadRepository` | `find` | SpamReport 経路の caller 解決中継 |
| EventBus | (port) | `publishes` | ドメインイベント配信 |

## 発行ドメインイベント

### Email チャネル (variant 別)

| eventType | 発行ドメインイベント | Message 状態遷移 | SuppressionList 副作用 |
| - | - | - | - |
| Delivered | `MessageDelivered(at)` | Sent → Delivered | なし |
| Bounced | `MessageBounced(at)` | Sent → Bounced (終端) | SuppressionListUpdater が後続で `SuppressionEntryAdded(reason=HardBounce(errorCode), source=Automatic)` を発行 (本 UC 範囲外) |
| SpamReport | `SuppressionEntryAdded(address, reason=SpamReport, source=Automatic)` (NoList 時は先行 `SuppressionListInitialized(caller, channel)`) | 変化なし | 本 UC が直接発行 |
| Opened | `MessageRead(at)` | Delivered → Read | なし |
| Clicked | `MessageClicked(at)` | Delivered → Clicked / Read → Clicked (終端) | なし |

### SMS チャネル (variant 別)

| eventType | 発行ドメインイベント | Message 状態遷移 | SuppressionList 副作用 |
| - | - | - | - |
| Delivered | `MessageDelivered(at)` | Sent → Delivered | なし |
| Undelivered | `MessageBounced(at)` | Sent → Bounced (終端) | SuppressionListUpdater が後続で HardBounce 判定 (本 UC 範囲外) |
| Failed | `MessageBounced(at)` | Sent → Bounced (終端) | 同上 |

> 注: SMS には Open / Click / SpamReport に相当するイベントが存在しない (`acl/message/sms.md` §2 参照)。

### 購読する Subscriber

| Subscriber | MessageDelivered | MessageBounced | MessageRead | MessageClicked | SuppressionListInitialized / SuppressionEntryAdded |
| - | - | - | - | - | - |
| AuditLogger | ✓ | ✓ | ✓ | ✓ | ✓ |
| DispatchCounterUpdater | ✓ | ✓ | - | - | - |
| CallerWebhookNotifier | ✓ | ✓ | ✓ | ✓ | - |
| SuppressionListUpdater | - | ✓ (HardBounce 判定) | - | - | - |

## 関連仕様 (Specification)

- 重複イベント吸収: `MessageState.canTransitionTo` (`domains/message.md` 参照) が `Delivered → Delivered` のような同状態への再遷移を `false` と返し、Decider 側で `InvalidStateForCommand` として拒否する。本 UC はこれを no-op 扱いで ack する。
- HardBounce 判定の責務境界: `SuppressionPolicy.classifyBounce(channel, errorCode)` の呼び出しは本 UC では行わない。`MessageBounced` イベントを購読した `SuppressionListUpdater` が判定 → `AddSuppressionEntry(reason=HardBounce(errorCode), source=Automatic)` を発行する (`subscribers/suppression-list-auto-update.md` 参照)。
- 受信エンドポイントの責務境界: 公開 Cloud Run の署名検証 (Email: ECDSA、SMS: HMAC-SHA256) と再生攻撃防止のタイムスタンプ判定はインフラ層の責務。本 UC は署名検証済み payload のみを Pub/Sub 経由で受信する前提 (ADR-003 §5 / ADR-004 §4)。

## 範囲外 (本 UC では扱わない)

- LINE / Slack / Push チャネルの Webhook 反映: 当該チャネルの送信プロバイダおよび Webhook 仕様を確定する後続 ADR 起票時に、本 UC へ variant 表を追加する想定。`acl/message/line.md` / `slack.md` / `push.md` には参考となるマッピング表が既に存在する。
- LINE `unfollow` / Slack `app_uninstalled` / `tokens_revoked` 等の SuppressionList 直接登録: SpamReport と同形のシナリオとしてチャネル ADR 確定時に追加する。
- バウンス分類 (HardBounce / SoftBounce) の判定: `SuppressionListUpdater` Subscriber に集約 (本 UC は `MarkAsBounced` のみ発行)。
- 受信エンドポイントの実装詳細 (ingress 設定、署名検証コード、Pub/Sub publish): ADR-003 §5 / ADR-004 §4 で確定済み。
