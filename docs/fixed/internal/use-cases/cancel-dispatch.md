# 送信指示取消ユースケース

## 概要

呼び出し元アプリケーションが既存の送信指示 (MessageDispatch) をキャンセルするユースケース。
キャンセル成立時、配下の Message は `MessageCascadeCanceller` Subscriber 経由で連動キャンセルされる。

## Bounded Context

Dispatch BC (`../bounded-contexts/dispatch/`)

## 主アクター

外部 Caller アプリケーション (`CallerIdentifier` で識別される)。
自身が以前に発行した Dispatch のみキャンセル可能。

## トリガー

外部 HTTP API 呼び出し (例: `DELETE /dispatches/{id}` または `POST /dispatches/{id}/cancel`)。

## 入力

| フィールド名 | 論理名 | 型 | 保持数 | 備考 |
| - | - | - | - | - |
| caller | 呼び出し元 | CallerIdentifier | 1 | 認証情報から導出 |
| dispatchIdentifier | 取消対象 | MessageDispatchIdentifier | 1 | |
| reason | キャンセル理由 | 文字列 | 0..1 | 任意。Cancellation の不変条件に従う (1〜500 文字) |

### 入力検証ルール

- `dispatchIdentifier` は ULID 形式
- `reason` が指定される場合、1〜500 文字

## 前提条件 (Precondition)

- Caller が登録済みかつ Active 状態
- 認証情報が有効

## 主シナリオ (Main Flow)

### シーケンス図

```mermaid
sequenceDiagram
    actor Caller
    participant App as Application Service
    participant CallerRepo as CallerReadRepository
    participant Store as MessageDispatchEventStore
    participant Dispatch as MessageDispatch (Decider)
    participant Bus as EventBus

    Caller->>+App: cancel(dispatchIdentifier, reason)
    App->>CallerRepo: find(caller)
    CallerRepo-->>App: Caller (Active)
    App->>Store: load(dispatchIdentifier)
    Store-->>App: events[]
    App->>Dispatch: evolve(events) → state
    Note over App,Dispatch: state.requestIdentity.caller != caller<br/>→ 404 Not Found
    Note over App,Dispatch: state.status が終端 (Cancelled/Completed/Rejected)<br/>→ 代替シナリオ
    App->>Dispatch: decide(Cancel(reason), state)
    Dispatch-->>App: [MessageDispatchCancelled]
    App->>Store: appends(dispatchIdentifier, events, expectedVersion)
    App->>Bus: publishes(events)
    App-->>-Caller: { dispatchIdentifier, status: Cancelled }
```

### 詳細ステップ

1. **Caller** が cancel API を呼び出す
2. **Application Service** が `CallerReadRepository.find(caller)` を実行し Active 確認
   - 失敗 → 代替: **認可失敗**
3. **Application Service** が `MessageDispatchEventStore.load(dispatchIdentifier)` でイベント列を取得
   - 取得結果が空 → 代替: **未存在 / 他 Caller 所有**
4. **Application Service** が events を `evolve` で fold し、現在 state を復元
5. **Application Service** が `state.requestIdentity.caller != caller` を判定
   - 不一致 → 代替: **未存在 / 他 Caller 所有** (404、情報漏洩防止)
6. **Application Service** が `state.status` を判定
   - `Cancelled` → 代替: **重複キャンセル**
   - `Completed` または `Rejected` → 代替: **キャンセル不可**
   - 非終端 → 7 へ
7. **Application Service** が `MessageDispatch.decide(Cancel(reason), state)` を呼ぶ
   - 戻り値: `[MessageDispatchCancelled(reason)]`
8. **Application Service** が `MessageDispatchEventStore.appends(dispatchIdentifier, events, expectedVersion=events.length)` で永続化、`EventBus.publishes(events)` で発行、Caller に `{ dispatchIdentifier, status: Cancelled, isAlreadyCancelled: false }` を返却

## 代替シナリオ (Alternative Flow)

### 重複キャンセル

- **発生条件**: ステップ 6 で `state.status = Cancelled`
- **動作**: 新規 Event は発行せず、既存の cancellation 情報を返却 (冪等)
- **結果**:
  - HTTP: 200 OK
  - 出力: `{ dispatchIdentifier, status: Cancelled, isAlreadyCancelled: true, cancellation: state.cancellation }`
  - 発行イベント: なし
  - 永続化: 変更なし

### キャンセル不可 (終端状態)

- **発生条件**: ステップ 6 で `state.status` が `Completed` または `Rejected`
- **動作**: キャンセル不能エラーを返却
- **結果**:
  - HTTP: 409 Conflict
  - 出力: エラーコード + 現在 status
  - 発行イベント: なし
  - 永続化: なし

### 認可失敗

- **発生条件**: ステップ 2 で Caller が未登録 / Suspended / Revoked
- **動作**: 認可エラー
- **結果**:
  - HTTP: 401 Unauthorized または 403 Forbidden
  - 発行イベント: なし
  - 永続化: なし

### 未存在 / 他 Caller 所有

- **発生条件**: ステップ 3 で events が空、もしくはステップ 5 で caller 不一致
- **動作**: 存在しないものとして応答 (情報漏洩防止)
- **結果**:
  - HTTP: 404 Not Found
  - 出力: エラーコード
  - 発行イベント: なし
  - 永続化: なし

## 事後条件 (Postcondition)

### 主シナリオ完了時

- MessageDispatch が `Cancelled` 状態に遷移し永続化
- `MessageDispatchCancelled` イベントが EventStore に append され EventBus で publish 済み
- 後続: `MessageCascadeCanceller` Subscriber が非同期で配下 Message に `Cancel` コマンドを伝搬する
- 後続: `CallerWebhookNotifier` Subscriber が Caller の Webhook URL に通知

### 代替シナリオ (重複キャンセル) 完了時

- 状態に変化なし、Caller には既存 cancellation を返却

### 代替シナリオ (キャンセル不可 / 認可失敗 / 未存在) 完了時

- システム状態に変化なし

## 出力

| フィールド名 | 論理名 | 型 | 保持数 | 備考 |
| - | - | - | - | - |
| dispatchIdentifier | 送信指示識別子 | MessageDispatchIdentifier | 1 | |
| status | 状態 | DispatchStatus | 1 | 主シナリオ時 = `Cancelled` |
| cancellation | キャンセル情報 | Cancellation | 1 | cancelledAt / reason |
| isAlreadyCancelled | 既キャンセルフラグ | 真偽値 | 1 | 重複キャンセル時 true、新規キャンセル時 false |

## 関連集約

| 集約 | 役割 | アクセス方法 |
| - | - | - |
| MessageDispatch | 主集約。`Cancel` コマンドを発行 | `decide` + `evolve` (events を load して state 復元 → Cancel 適用) |
| Caller | 認可参照 | `CallerReadRepository.find` |
| Message | (Subscriber 経由で) 連動キャンセル対象 | 本 UC では直接触れない。`MessageCascadeCanceller` が後続処理 |

## 関連 Repository / EventStore

| 種別 | 名前 | メソッド | 用途 |
| - | - | - | - |
| EventStore | `MessageDispatchEventStore` | `load`, `appends` | events 復元 + Cancel イベント永続化 |
| ReadRepository | `CallerReadRepository` | `find` | 認可参照 |
| EventBus | (port) | `publishes` | ドメインイベント配信 |

## 発行ドメインイベント

### 主シナリオ

- `MessageDispatchCancelled(eventIdentifier, dispatchIdentifier, occurredAt, eventVersion=1, reason)`

### 代替シナリオ

新規イベントは発行されない。

### 購読する Subscriber

| Subscriber | 受信 | 処理内容 |
| - | - | - |
| AuditLogger | ✓ | 監査ログ記録 |
| MessageCascadeCanceller | ✓ | 配下 Message を `MessageReadRepository.search` で取得し各々に `Cancel` コマンドを発行 |
| CallerWebhookNotifier | ✓ | Caller の Webhook URL に署名付き POST |
| DispatchCounterUpdater | - | 本イベント未購読 |
| SuppressionListUpdater | - | 本イベント未購読 |

## 関連仕様 (Specification)

本ユースケース範囲では Specification は使用しない (キャンセル可否は `state.status` で判定)。
