# 送信指示検証ユースケース

## 概要

受領済み MessageDispatch を検証フェーズに進め、Caller / Template の状態が受付時から変化していないこと、および Caller の rate limit / quota が許容範囲内であることを再確認する内部ユースケース。
受付サービスでの同期検証と Pub/Sub publish の間には latency が存在するため、その間に状態が変化した可能性 (Caller suspended、Template archived 等) を validate-dispatch で吸収する。
検証成功時は `Validating` 状態に遷移し、後続の expand-dispatch ユースケースが起動する。
検証失敗時は `Rejected` 状態に遷移し、Caller への webhook 通知が行われる。

## Bounded Context

Dispatch BC (`../bounded-contexts/dispatch/`)。dispatch-validation-expansion-service が実行。

## 主アクター

検証展開サービス (validation-expansion-service) Application Service。
内部 (ジョブ / オーケストレーション) ユースケース。

## トリガー

Pub/Sub `dispatch.high` / `dispatch.normal` / `dispatch.low` トピックの subscription 受信。
配送される message には `MessageDispatchReceived` event が含まれる。

### 予約配信時の取り扱い

Pub/Sub message を受信した時点で `event.schedule.scheduledAt` を判定し、未来時刻の場合は ackDeadline 延長または nack による再配送を行い、本ユースケースに進入しない。
この判定は consumer wrapper として本ユースケースの外側で実施される。

## 入力

| フィールド名 | 論理名 | 型 | 保持数 | 備考 |
| - | - | - | - | - |
| event | 受領イベント | MessageDispatchReceived | 1 | Pub/Sub message のペイロード |

### 入力検証ルール

特になし (event は EventStore で永続化済みのため、構造的検証は不要)。

## 前提条件 (Precondition)

- 対象 MessageDispatch が EventStore に存在し、`status = Received`
- Pub/Sub consumer wrapper による `schedule.scheduledAt` 判定が完了している (現在時刻以前)

## 主シナリオ (Main Flow)

### シーケンス図

```mermaid
sequenceDiagram
    participant App as Application Service
    participant CallerRepo as CallerReadRepository
    participant TemplateRepo as TemplateReadRepository
    participant Quota as RateLimitPolicy
    participant Store as MessageDispatchEventStore
    participant Dispatch as MessageDispatch (Decider)
    participant Bus as EventBus

    App->>Store: load(dispatchIdentifier)
    Store-->>App: events[]
    App->>Dispatch: evolve(events) → state
    Note over App,Dispatch: state.status != Received → 重複処理 (skip)

    App->>Dispatch: decide(StartValidating, state)
    Dispatch-->>App: [MessageDispatchValidationStarted]
    App->>Store: appends(dispatchIdentifier, events, expectedVersion)
    App->>Bus: publishes(events)

    Note over App,Quota: ここから検証フェーズ
    App->>CallerRepo: find(state.requestIdentity.caller)
    CallerRepo-->>App: Caller
    Note over App: Caller.status != Active → Reject

    opt template 指定時
        App->>TemplateRepo: find(state.template)
        TemplateRepo-->>App: Template
        Note over App: Template.status != Active → Reject
    end

    App->>Quota: checkLimit(caller)
    Quota-->>App: ok / exceeded
    Note over App: exceeded → Reject

    Note over App,Dispatch: 検証成功時は Validating 状態のまま終了 (expand-dispatch が連続起動)
```

### 詳細ステップ

1. **Application Service** が `MessageDispatchEventStore.load(dispatchIdentifier)` で events を取得
2. **Application Service** が events を `evolve` で fold し、現在 state を復元
3. **Application Service** が `state.status` を判定
   - `Received` 以外 → 代替: **重複処理 / 状態不整合**
4. **Application Service** が `MessageDispatch.decide(StartValidating, state)` を呼ぶ
   - 戻り値: `[MessageDispatchValidationStarted]`
5. **Application Service** が `MessageDispatchEventStore.appends(dispatchIdentifier, events, expectedVersion=events.length)` で永続化
6. **Application Service** が `EventBus.publishes(events)` で発行
7. **Application Service** が `CallerReadRepository.find(state.requestIdentity.caller)` を実行
   - `Caller.status != Active` → 代替: **Caller 状態無効**
8. **Application Service** が `state.template` 指定時 `TemplateReadRepository.find(state.template)` を実行
   - `Template.status != Active` → 代替: **Template 状態無効**
9. **Application Service** が `Caller` の `rate limit / quota` をチェック
   - 超過 → 代替: **rate limit / quota 超過**
10. すべての検証が成功した場合、`state.status = Validating` のまま処理を終了
    - 後続の expand-dispatch ユースケースが連続起動する (実装上は同一 Pub/Sub message ハンドラ内で連続実行)

## 代替シナリオ (Alternative Flow)

### 重複処理 / 状態不整合

- **発生条件**: ステップ 3 で `state.status` が `Received` 以外
- **動作**: 何もせず ack して終了 (Pub/Sub at-least-once delivery で発生する重複受信に備える)
- **結果**:
  - 発行イベント: なし
  - 永続化: なし

### Caller 状態無効

- **発生条件**: ステップ 7 で `Caller.status != Active` (Suspended / Revoked)
- **動作**: `MessageDispatch.decide(Reject(reason="caller_inactive"), state)` を呼び `[MessageDispatchRejected]` を発行
- **結果**:
  - 発行イベント: `MessageDispatchValidationStarted` (ステップ 4 で既に発行済み) + `MessageDispatchRejected(reason="caller_inactive")`
  - 永続化: あり

### Template 状態無効

- **発生条件**: ステップ 8 で `Template.status != Active` (Draft / Archived)
- **動作**: `MessageDispatch.decide(Reject(reason="template_inactive"), state)` を呼び `[MessageDispatchRejected]` を発行
- **結果**:
  - 発行イベント: `MessageDispatchValidationStarted` + `MessageDispatchRejected(reason="template_inactive")`
  - 永続化: あり

### rate limit / quota 超過

- **発生条件**: ステップ 9 で Caller の rate limit / quota が超過
- **動作**: `MessageDispatch.decide(Reject(reason="quota_exceeded"), state)` を呼び `[MessageDispatchRejected]` を発行
- **結果**:
  - 発行イベント: `MessageDispatchValidationStarted` + `MessageDispatchRejected(reason="quota_exceeded")`
  - 永続化: あり

## 事後条件 (Postcondition)

### 主シナリオ完了時

- MessageDispatch が `Validating` 状態に遷移し永続化
- `MessageDispatchValidationStarted` event が EventStore に append され EventBus で publish 済み
- 後続の expand-dispatch ユースケースが起動可能

### 代替シナリオ (Caller 状態無効 / Template 状態無効 / rate limit 超過) 完了時

- MessageDispatch が `Rejected` 状態に遷移し永続化
- `MessageDispatchValidationStarted` および `MessageDispatchRejected` event が EventStore に append 済み
- `CallerWebhookNotifier` Subscriber が Caller の Webhook URL に Reject 通知を送る (subscribers.md 参照)

### 代替シナリオ (重複処理) 完了時

- システム状態に変化なし

## 出力

なし (内部ユースケース、HTTP 応答なし)。

## 関連集約

| 集約 | 役割 | アクセス方法 |
| - | - | - |
| MessageDispatch | 主集約。`StartValidating` および `Reject` コマンドを発行 | `decide` + `evolve` (events を load して state 復元) |
| Caller | 認可参照 (Active 状態確認、rate limit / quota 取得) | `CallerReadRepository.find` |
| Template | 参照のみ (status 確認) | `TemplateReadRepository.find` |

> 注: MVP 段階では Caller 集約に `rateLimitPolicy` フィールドを持たせていない (`caller.md` 参照、register-caller UC 確定事項)。
> rate limit / quota チェックの実装は MVP では「システムワイド閾値 (Pub/Sub throughput / Firestore write quota / Cloud Run concurrency)」で代替し、Caller 単位のチェックは将来 `RateLimitPolicy` 値オブジェクトを Caller 集約に追加した時点で本ステップを詳細化する。
> 当面はステップ 9 を「予約済み (no-op)」として扱い、システムワイドな throughput 制御に委ねる。

## 関連 Repository / EventStore

| 種別 | 名前 | メソッド | 用途 |
| - | - | - | - |
| EventStore | `MessageDispatchEventStore` | `load`, `appends` | events 復元 + ValidationStarted / Rejected event 永続化 |
| ReadRepository | `CallerReadRepository` | `find` | Caller status / quota 取得 |
| ReadRepository | `TemplateReadRepository` | `find` | Template status 取得 |
| EventBus | (port) | `publishes` | ドメインイベント配信 |

## 発行ドメインイベント

### 主シナリオ

- `MessageDispatchValidationStarted(eventIdentifier, dispatchIdentifier, occurredAt, eventVersion=1)`

### 代替シナリオ (Caller 状態無効 / Template 状態無効 / rate limit 超過)

- `MessageDispatchValidationStarted(...)` (まず必ず発行)
- `MessageDispatchRejected(eventIdentifier, dispatchIdentifier, occurredAt, eventVersion=1, reason)`

### 購読する Subscriber

| Subscriber | MessageDispatchValidationStarted | MessageDispatchRejected | 処理内容 |
| - | - | - | - |
| AuditLogger | ✓ | ✓ | 監査ログ記録 |
| CallerWebhookNotifier | - | ✓ | Caller の Webhook URL に Reject 通知 |
| DispatchCounterUpdater | - | - | 本イベント未購読 |
| MessageCascadeCanceller | - | - | 本イベント未購読 |
| SuppressionListUpdater | - | - | 本イベント未購読 |

## 関連仕様 (Specification)

本ユースケース範囲では Specification は使用しない。
将来 `RateLimitSpec` / `QuotaSpec` が定義された段階で、`Caller` 集約と組み合わせて `isSatisfiedBy(caller, dispatch, now)` の形で判定できる。
