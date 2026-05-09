# 送信指示展開ユースケース

## 概要

検証済みの MessageDispatch を `Expanding` 状態に遷移させ、`intendedAddresses` の全件に対して個別 Message 集約を生成する内部ユースケース。
Message 生成完了後に `Expanded` 状態に遷移する。
SuppressionList / OptOut の判定は個別 Message が初期化後の後続処理で行うため、本ユースケースは「Message を全件生成する」責務のみを持つ。

## Bounded Context

Dispatch BC (`../bounded-contexts/dispatch/`)。dispatch-validation-expansion-service が実行。

## 主アクター

検証展開サービス (validation-expansion-service) Application Service。
内部 (ジョブ / オーケストレーション) ユースケース。

## トリガー

validate-dispatch ユースケースの主シナリオ完了 (Validating 状態) を起点として連続実行される。
実装上は同一 Pub/Sub message の処理ハンドラ内で、validate-dispatch の続きとして連続実行する。

## 入力

| フィールド名 | 論理名 | 型 | 保持数 | 備考 |
| - | - | - | - | - |
| dispatchIdentifier | 送信指示 | MessageDispatchIdentifier | 1 | validate-dispatch から渡される |

### 入力検証ルール

特になし。

## 前提条件 (Precondition)

- 対象 MessageDispatch の `status = Validating`
- validate-dispatch が成功 (Rejected ではない) して Validating に遷移済み

## 主シナリオ (Main Flow)

### シーケンス図

```mermaid
sequenceDiagram
    participant App as Application Service
    participant Store as MessageDispatchEventStore
    participant Dispatch as MessageDispatch (Decider)
    participant MStore as MessageEventStore
    participant Message as Message (Decider)
    participant Bus as EventBus

    App->>Store: load(dispatchIdentifier)
    Store-->>App: events[]
    App->>Dispatch: evolve(events) → state
    Note over App,Dispatch: state.status != Validating → 重複処理 (skip)

    App->>Dispatch: decide(StartExpansion, state)
    Dispatch-->>App: [MessageDispatchExpansionStarted]
    App->>Store: appends(dispatchIdentifier, events, expectedVersion)
    App->>Bus: publishes(events)

    loop 各 intendedAddress
        App->>App: MessageIdentifier.generate()
        App->>Message: decide(Initialize(...), state=None)
        Message-->>App: [MessageInitialized(...)]
        App->>MStore: appends(messageIdentifier, [MessageInitialized], expectedVersion=0)
        App->>Bus: publishes([MessageInitialized])
    end

    App->>Dispatch: decide(CompleteExpansion(expandedCount=intendedCount), state)
    Dispatch-->>App: [MessageDispatchExpanded(expandedCount, intendedCount, resultStatus=Expanded)]
    App->>Store: appends(dispatchIdentifier, events, expectedVersion)
    App->>Bus: publishes(events)
```

### 詳細ステップ

1. **Application Service** が `MessageDispatchEventStore.load(dispatchIdentifier)` で events を取得
2. **Application Service** が events を `evolve` で fold し、現在 state を復元
3. **Application Service** が `state.status` を判定
   - `Validating` 以外 → 代替: **重複処理 / 状態不整合**
4. **Application Service** が `MessageDispatch.decide(StartExpansion, state)` を呼ぶ
   - 戻り値: `[MessageDispatchExpansionStarted]`
5. **Application Service** が `MessageDispatchEventStore.appends` で永続化、`EventBus.publishes` で発行
6. **Application Service** が `state.intendedAddresses` の各 address に対して以下を繰り返す:
   1. `MessageIdentifier.generate()` で新規識別子生成
   2. `Message.decide(Initialize(messageIdentifier, dispatchIdentifier, channel, sender, address, content, template, retryPolicy), state=None)` を呼ぶ
      - 戻り値: `[MessageInitialized(...)]`
      - `channel` は `address` の variant から決定 (Email なら `Email`、SMS なら `SMS`、…)
   3. `MessageEventStore.appends(messageIdentifier, [MessageInitialized], expectedVersion=0)` で永続化
   4. `EventBus.publishes([MessageInitialized])` で発行
7. **Application Service** が `MessageDispatch.decide(CompleteExpansion(expandedCount=intendedCount), state)` を呼ぶ
   - 戻り値: `[MessageDispatchExpanded(expandedCount, intendedCount, resultStatus=Expanded)]`
8. **Application Service** が `MessageDispatchEventStore.appends` で永続化、`EventBus.publishes` で発行

> 注: ステップ 6 における `content` は、`state.template` が指定される場合は Template から `state.variableValues` を bind して生成、`state.content` が直接指定される場合はそれを使用する。content 生成ロジックの詳細は別 doc で定義。

## 代替シナリオ (Alternative Flow)

### 重複処理 / 状態不整合

- **発生条件**: ステップ 3 で `state.status` が `Validating` 以外
- **動作**: 何もせず ack して終了
- **結果**:
  - 発行イベント: なし
  - 永続化: なし

### 部分的 Message 生成失敗 (再試行で吸収)

- **発生条件**: ステップ 6 で `MessageEventStore.appends` が一部の Message に対して失敗 (Firestore append エラー、ネットワーク中断 等)
- **動作**: 部分生成済みの Message は EventStore に残るが、本ユースケースは ack せず Pub/Sub の retry に委ねる
- **再実行時の挙動**: ステップ 6 の各 Message generate は冪等ではないため、再実行時は `MessageEventStore.appends(messageIdentifier, events, expectedVersion=0)` の expectedVersion チェックが効く範囲で重複生成を回避する。実装上は「未生成の address のみ生成」する idempotent な実装とする (例: dispatch.identifier + address のハッシュから messageIdentifier を導出するなど)。
- **結果**:
  - 発行イベント: 部分発行 (再送時に重複の可能性あり、Decider は冪等性を保証する)
  - 永続化: 部分永続化 (再送で完了する)

> 注: PartiallyExpanded 状態は本設計では使用しない。技術的失敗は Pub/Sub retry で完了するか、最終的に DLQ に退避して運用対応とする。

## 事後条件 (Postcondition)

### 主シナリオ完了時

- MessageDispatch が `Expanded` 状態に遷移し永続化
- `intendedAddresses` の全件に対して Message 集約が生成され、各 Message は `Validated` 初期状態 (MessageInitialized event 1 件) で永続化
- 各 Message の SuppressionList / OptOut 判定は個別 Message の後続処理で実施される (本 UC の範囲外)
- DispatchCounter は eventual consistency で `total = intendedCount, inFlight = total` に更新される (DispatchCounterUpdater Subscriber 経由)

## 出力

なし (内部ユースケース)。

## 関連集約

| 集約 | 役割 | アクセス方法 |
| - | - | - |
| MessageDispatch | 主集約。`StartExpansion` および `CompleteExpansion` コマンドを発行 | `decide` + `evolve` |
| Message | 副集約。各 address について `Initialize` コマンドで生成 | `decide` + `evolve` (state=None から MessageInitialized を適用) |

## 関連 Repository / EventStore

| 種別 | 名前 | メソッド | 用途 |
| - | - | - | - |
| EventStore | `MessageDispatchEventStore` | `load`, `appends` | events 復元 + ExpansionStarted / Expanded event 永続化 |
| EventStore | `MessageEventStore` | `appends` | 各 Message の MessageInitialized 永続化 |
| EventBus | (port) | `publishes` | ドメインイベント配信 |

## 発行ドメインイベント

### 主シナリオ

- `MessageDispatchExpansionStarted(eventIdentifier, dispatchIdentifier, occurredAt, eventVersion=1)`
- 各 address について `MessageInitialized(eventIdentifier, messageIdentifier, occurredAt, eventVersion=1, dispatchIdentifier, channel, sender, address, content, template, retryPolicy)` (intendedCount 件)
- `MessageDispatchExpanded(eventIdentifier, dispatchIdentifier, occurredAt, eventVersion=1, expandedCount, intendedCount, resultStatus=Expanded)`

### 購読する Subscriber

| Subscriber | MessageDispatchExpansionStarted | MessageInitialized | MessageDispatchExpanded | 処理内容 |
| - | - | - | - | - |
| AuditLogger | ✓ | ✓ | ✓ | 監査ログ記録 |
| CallerWebhookNotifier | - | - | ✓ | Caller への Expanded 通知 |
| DispatchCounterUpdater | - | - | - | 本イベント未購読 (後続の Message 終端 event が対象) |
| MessageCascadeCanceller | - | - | - | 本イベント未購読 |
| SuppressionListUpdater | - | - | - | 本イベント未購読 |

## 関連仕様 (Specification)

本ユースケース範囲では Specification は使用しない。

> 関連: `DispatchReadyToExpandSpec` は dispatch の status と schedule を判定する Specification だが、本 UC の前提条件 (status = Validating、schedule 判定済み) はすでに満たされているため使用しない。
