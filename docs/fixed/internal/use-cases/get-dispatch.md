# 送信指示状態照会ユースケース

## 概要

呼び出し元アプリケーションが既存の送信指示 (MessageDispatch) の現在状態を識別子で照会するユースケース。
自身が発行した Dispatch のみ参照可能。

## Bounded Context

Dispatch BC (`../bounded-contexts/dispatch/`)。Caller 用 ReadModel 参照。

## 主アクター

外部 Caller アプリケーション (`CallerIdentifier` で識別される)。

## トリガー

外部 HTTP API 呼び出し (例: `GET /dispatches/{id}`)。

## 入力

| フィールド名 | 論理名 | 型 | 保持数 | 備考 |
| - | - | - | - | - |
| caller | 呼び出し元 | CallerIdentifier | 1 | 認証情報から導出 |
| dispatchIdentifier | 対象 | MessageDispatchIdentifier | 1 | |

### 入力検証ルール

- `dispatchIdentifier` は ULID 形式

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
    participant DispatchRepo as MessageDispatchReadRepository

    Caller->>+App: get(dispatchIdentifier)
    App->>CallerRepo: find(caller)
    CallerRepo-->>App: Caller (Active)
    App->>DispatchRepo: find(dispatchIdentifier)
    DispatchRepo-->>App: MessageDispatch
    Note over App: dispatch.requestIdentity.caller != caller<br/>→ 404 Not Found
    App-->>-Caller: MessageDispatch (完全状態)
```

### 詳細ステップ

1. **Caller** が照会 API を呼び出す
2. **Application Service** が `CallerReadRepository.find(caller)` を実行し Active 確認
   - 失敗 → 代替: **認可失敗**
3. **Application Service** が `MessageDispatchReadRepository.find(dispatchIdentifier)` を実行
   - 結果が None → 代替: **未存在 / 他 Caller 所有**
4. **Application Service** が `dispatch.requestIdentity.caller != caller` を判定
   - 不一致 → 代替: **未存在 / 他 Caller 所有** (404、情報漏洩防止)
5. **Application Service** が MessageDispatch の完全状態を Caller に返却

## 代替シナリオ (Alternative Flow)

### 認可失敗

- **発生条件**: ステップ 2 で Caller が未登録 / Suspended / Revoked
- **動作**: 認可エラーを返却
- **結果**:
  - HTTP: 401 Unauthorized または 403 Forbidden
  - 発行イベント: なし

### 未存在 / 他 Caller 所有

- **発生条件**: ステップ 3 で結果が None、もしくはステップ 4 で caller 不一致
- **動作**: 存在しないものとして応答 (情報漏洩防止)
- **結果**:
  - HTTP: 404 Not Found
  - 出力: エラーコード
  - 発行イベント: なし

## 事後条件 (Postcondition)

- システム状態に変化なし (read-only ユースケース)
- Caller には MessageDispatch の完全状態が返却されている

## 出力

MessageDispatch 集約の全フィールド (message-dispatch.md 参照)。

| フィールド名 | 論理名 | 型 | 保持数 | 備考 |
| - | - | - | - | - |
| identifier | 識別子 | MessageDispatchIdentifier | 1 | |
| requestIdentity | 依頼識別 | RequestIdentity | 1 | caller / idempotencyKey |
| template | テンプレート | TemplateIdentifier | 0..1 | |
| variableValues | 変数値 | TemplateVariableValue | 0..N | |
| intendedAddresses | 宛先 | Address | 1..N | |
| schedule | スケジュール | Schedule | 0..1 | |
| status | 状態 | DispatchStatus | 1 | |
| cancellation | キャンセル | Cancellation | 0..1 | status = Cancelled 時のみ |
| counters | 配信集計 | DispatchCounters | 1 | eventual consistency |
| timeline | タイムライン | Timeline | 1 | |

## 関連集約

| 集約 | 役割 | アクセス方法 |
| - | - | - |
| MessageDispatch | 照会対象 | `MessageDispatchReadRepository.find` |
| Caller | 認可参照 | `CallerReadRepository.find` |

## 関連 Repository / EventStore

| 種別 | 名前 | メソッド | 用途 |
| - | - | - | - |
| ReadRepository | `MessageDispatchReadRepository` | `find` | Dispatch 状態取得 |
| ReadRepository | `CallerReadRepository` | `find` | 認可参照 |

EventStore および EventBus は本 UC では使用しない (read-only)。

## 発行ドメインイベント

なし (read-only ユースケース)。

## 関連仕様 (Specification)

なし。
