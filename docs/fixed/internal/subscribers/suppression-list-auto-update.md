# SuppressionListUpdater

## 概要

恒久的な配送失敗 (HardBounce) およびスパム報告 (SpamReport) を検出した際、当該宛先 (Address) を SuppressionList 集約に自動登録する内部 Subscriber。
これにより、同一宛先への以降の送信を抑止し、プロバイダ評判 (Sender Reputation) の悪化を防ぐ。

`MessageBounced` (Delivery BC) と `EmailSpamReported` (WebhookIngestion BC) の 2 系統を購読する (ADR-011 §11-1 ケース B により、WebhookIngestion BC handler 経由の旧経路から本 Subscriber 経由の新経路に統一済み)。

## 種別

内部 (集約間整合性)

## 購読イベント

| イベント | フィルタ条件 | 備考 |
| - | - | - |
| MessageBounced | なし (HardBounce 判定は handler 内で実施) | SoftBounce はスキップ、HardBounce のみ反映 |
| EmailSpamReported | なし | WebhookIngestion BC の正規化 events (`../bounded-contexts/webhook-ingestion/normalized-events.md` §EmailSpamReported)。受信時は無条件で SuppressionList へ `AddSuppressionEntry(reason=SpamReport)` を発行 |

## 入力 (Event Payload)

### MessageBounced (Delivery BC)

| フィールド名 | 論理名 | 型 | 備考 |
| - | - | - | - |
| eventIdentifier | イベント識別子 | EventIdentifier | 冪等性キー |
| messageIdentifier | メッセージ識別子 | MessageIdentifier | event.aggregateIdentifier |
| occurredAt | 発生時刻 | 日時 | |

> 注: MessageBounced event の payload には `address` や `errorCode` が直接含まれていないため、本 Subscriber は `MessageEventStore.load(messageIdentifier)` で Message 集約を復元し、`message.address` と `state.attempts.last().outcome.errorCode` から HardBounce 判定を行う。`state.attempts` は Bounced variant のフィールドであり、`message.address` は Message 集約のフィールドであるため、参照経路が異なる。

### EmailSpamReported (WebhookIngestion BC)

| フィールド名 | 論理名 | 型 | 備考 |
| - | - | - | - |
| eventIdentifier | イベント識別子 | EventIdentifier | 冪等性キー |
| messageIdentifier | メッセージ識別子 | MessageIdentifier | 0..1。元 Message 復元用 (任意) |
| callerIdentifier | 呼び出し元識別子 | CallerIdentifier | SuppressionList 鍵解決用。WebhookIngestion BC 側で `MessageEventStore.load` → `MessageDispatchEventStore.load` を経由して payload に乗せる |
| source | 送信元 (email) | EmailAddress | スパム報告対象の Email アドレス |
| at | 発生時刻 | 日時 | スパム報告確定時刻 |
| occurredAt | エンベロープ発生時刻 | 日時 | `at` と同値 |

## 副作用

### MessageBounced 受信時

- HardBounce 判定が true の場合、`SuppressionList` 集約に対して `AddSuppressionEntry(message.address, reason=SuppressionReason.HardBounce(providerErrorCode=lastAttempt.outcome.errorCode), source=SuppressionSource.Automatic, occurredAt=event.occurredAt)` コマンドを発行する。
- SoftBounce 判定の場合は何もしない (ack のみ)。
- `suppressionListIdentifier` は `SuppressionListIdentifier(caller=dispatch.caller, channel=message.channel)` で構成する (ADR-005 §2)。`caller` は `MessageDispatchEventStore.load(message.dispatch)` を経由して取得する。

### EmailSpamReported 受信時

- 無条件で `SuppressionList` 集約に対して `AddSuppressionEntry(event.source, reason=SuppressionReason.SpamReport, source=SuppressionSource.Automatic, occurredAt=event.at)` コマンドを発行する。
- `suppressionListIdentifier` は `SuppressionListIdentifier(caller=event.callerIdentifier, channel=Email)` で構成する (本 event は Email チャネル固定、`callerIdentifier` は WebhookIngestion BC payload に含まれる)。
- 既存 entry (同一 source) の場合は SuppressionList Decider が空イベント列を返し no-op (集約レベルの冪等性)。

## 主シナリオ

### シーケンス図

```mermaid
sequenceDiagram
    participant Sub as SuppressionListUpdater
    participant MStore as MessageEventStore
    participant DStore as MessageDispatchEventStore
    participant Policy as SuppressionPolicy
    participant SList as SuppressionList (Decider)
    participant SStore as SuppressionListEventStore
    participant Bus as EventBus

    Sub->>MStore: load(event.messageIdentifier)
    MStore-->>Sub: events[]
    Sub->>Sub: evolve(events) → message (state を含む集約全体)
    Sub->>Sub: lastAttempt = state.attempts.last()
    Sub->>Policy: classifyBounce(message.address.channel, lastAttempt.outcome.errorCode)
    Policy-->>Sub: HardBounce / SoftBounce

    alt HardBounce
        Sub->>DStore: load(message.dispatch)
        DStore-->>Sub: dispatchEvents[]
        Sub->>Sub: evolve(dispatchEvents) → dispatch (caller を含む)
        Sub->>Sub: suppressionListIdentifier = (dispatch.caller, message.channel)
        Sub->>SList: decide(AddSuppressionEntry(message.address, HardBounce(errorCode), Automatic, event.occurredAt), suppressionState)
        SList-->>Sub: [SuppressionListInitialized(...)?, SuppressionEntryAdded(...)]
        Sub->>SStore: appends(suppressionListIdentifier, events, expectedVersion)
        Sub->>Bus: publishes(events)
    else SoftBounce
        Note over Sub: ack のみ、永続化なし
    end
```

### 詳細ステップ

1. Pub/Sub message を受信
2. `MessageEventStore.load(event.messageIdentifier)` で Message events を取得
3. evolve で Message 集約 (state を含む) を復元
4. `lastAttempt = state.attempts.last()` を取得 (MessageBounced 時点で最終 attempt が Bounced variant の attempts に保存されている)
5. `SuppressionPolicy.classifyBounce(message.address.channel, lastAttempt.outcome.errorCode)` で HardBounce / SoftBounce を判定
   - SoftBounce → 代替: **SoftBounce (スキップ)**
6. `MessageDispatchEventStore.load(message.dispatch)` で MessageDispatch events を取得し evolve で `dispatch.caller` (CallerIdentifier) を復元
7. `suppressionListIdentifier = SuppressionListIdentifier(caller=dispatch.caller, channel=message.channel)` を構成 (ADR-005 §2)
8. `SuppressionList.decide(AddSuppressionEntry(message.address, HardBounce(errorCode=lastAttempt.outcome.errorCode), Automatic, event.occurredAt), suppressionState)` を呼ぶ
   - 戻り値: 集約が `NoList` のとき `[SuppressionListInitialized, SuppressionEntryAdded]`、`Active` のとき `[SuppressionEntryAdded]`
   - 既存エントリがある場合は重複登録を回避 (Decider 内で判定、空イベント列を返す)
9. `SuppressionListEventStore.appends(suppressionListIdentifier, events, expectedVersion)` で永続化
10. `EventBus.publishes(events)` で発行

> 注: SuppressionList 集約の定義は `domains/suppression-list.md` を参照。本 Subscriber はインターフェースとして `MessageEventStore` / `MessageDispatchEventStore` / `SuppressionListEventStore` と `SuppressionList` 集約に依存する。

## 代替シナリオ

### SoftBounce (スキップ)

- **発生条件**: ステップ 5 で `SuppressionPolicy.classifyBounce` が SoftBounce を返した
- **動作**: ack して終了
- **結果**: 永続化なし、副作用なし

### 重複エントリ (既登録)

- **発生条件**: ステップ 8 で `SuppressionList` 集約に同一 `message.address` のエントリが既に存在
- **動作**: Decider が空イベント列を返す → 永続化スキップ → ack
- **結果**: 副作用なし (冪等性確保)

### Firestore append エラー

- **発生条件**: ステップ 9 で append に失敗
- **動作**: nack して Pub/Sub の retry に委ねる
- **結果**: 試行上限内なら後続 retry で永続化、超過時は DLQ

## 冪等性

- `eventIdentifier` を冪等性キーとして扱う。
- SuppressionList 集約側で「同一 address の重複エントリ追加は no-op」とする実装により、event の重複配送に対しても安全。
- HMAC-style の dedup ではなく、ドメインモデル (集約) のレベルで冪等性を保証する。

## 失敗時挙動

| 失敗種別 | 対応 |
| - | - |
| Firestore load / append エラー (一時的) | Pub/Sub の自動 retry |
| 永続失敗 (DLQ 退避) | オペレータ通知 (重要度: 中、抑止漏れにより同一宛先への再送が発生し、プロバイダ評判が悪化するリスク) |
| SuppressionPolicy 判定エラー (errorCode 未知) | デフォルトで SoftBounce 扱い (保守的に許容)。未知 errorCode を audit log に記録し、運用フィードバックで Policy を更新 |

## 関連集約 / Repository / Port

| 種別 | 名前 | メソッド | 用途 |
| - | - | - | - |
| EventStore | `MessageEventStore` | `load` | address と errorCode と dispatch 識別子の取得 |
| EventStore | `MessageDispatchEventStore` | `load` | message.dispatch から caller (CallerIdentifier) を解決 |
| EventStore | `SuppressionListEventStore` | `appends` (および load) | SuppressionList 集約への登録 |
| ValueObject | `SuppressionPolicy` | `classifyBounce` | errorCode から HardBounce / SoftBounce 判定 |
| EventBus | (port) | `publishes` | ドメインイベント配信 |

## 発行ドメインイベント

### 主シナリオ (HardBounce、初回)

集約が `NoList` 状態の場合、以下を順に発行:

- `SuppressionListInitialized(eventIdentifier, suppressionListIdentifier, occurredAt, eventVersion=1, caller=dispatch.caller, channel=message.channel)`
- `SuppressionEntryAdded(eventIdentifier, suppressionListIdentifier, occurredAt, eventVersion=1, address=message.address, reason=HardBounce(errorCode=lastAttempt.outcome.errorCode), source=Automatic)`

### 主シナリオ (HardBounce、既存集約への追加)

集約が `Active` 状態の場合、以下のみ発行:

- `SuppressionEntryAdded(eventIdentifier, suppressionListIdentifier, occurredAt, eventVersion=1, address=message.address, reason=HardBounce(errorCode=lastAttempt.outcome.errorCode), source=Automatic)`

### 代替シナリオ (SoftBounce / 重複エントリ)

- なし

## 備考

- `SuppressionPolicy` 値オブジェクトの classifyBounce 判定ロジックは、各プロバイダ (SendGrid / Plivo / FCM / APNs / LINE / Slack) ごとの errorCode マッピングに基づく。詳細は別 ADR / domain doc で確定する。
- MVP では errorCode の文字列マッチング (例: SendGrid の `5.1.1`, `5.1.10` などを HardBounce とする) で実装する。
- SuppressionList 集約のスコープは ADR-005 で Caller スコープ確定済み。`suppressionListIdentifier` は MessageBounced 経路で `(dispatch.caller, message.channel)`、EmailSpamReported 経路で `(event.callerIdentifier, Email)` で解決する。
- HardBounce 判定の精度向上は運用フィードバックで継続的に改善する。
- 本 Subscriber は 2 系統の subscription (filter `MessageBounced`、filter `EmailSpamReported`) を保持する。実装上は同一 Cloud Run サービスに 2 ハンドラを配置する想定。
- EmailSpamReported 系統は ADR-011 §11-1 ケース B により WebhookIngestion BC handler の旧経路 (handler が直接 SuppressionList コマンドを発行) から本 Subscriber 経由の経路に統一済み。
