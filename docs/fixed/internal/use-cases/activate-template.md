# テンプレート公開ユースケース

## 概要

呼び出し元アプリケーションが自身の `Draft` 状態の Template を `Active` に遷移させ、配信利用可能にするユースケース。
公開以降、`variables` の追加 / 削除 / 型変更はできない (互換性維持のため)。後で編集する場合は `RevertToDraft` (本 UC 範囲外) で `Draft` に戻す必要がある。

## Bounded Context

TemplateManagement BC (`../bounded-contexts/template-management/`)

## 主アクター

外部 Caller アプリケーション (`CallerIdentifier` で識別される)。
自身が所有 (owner) する Template のみ公開可能。

## トリガー

外部 HTTP API 呼び出し (例: `POST /templates/{id}/activate`)。

## 入力

| フィールド名 | 論理名 | 型 | 保持数 | 備考 |
| - | - | - | - | - |
| caller | 呼び出し元 | CallerIdentifier | 1 | 認証情報から導出 |
| templateIdentifier | 対象 | TemplateIdentifier | 1 | |

### 入力検証ルール

- `templateIdentifier` は ULID 形式

## 前提条件 (Precondition)

- Caller が登録済みかつ `Active` 状態
- 認証情報が有効

## 主シナリオ (Main Flow)

### シーケンス図

```mermaid
sequenceDiagram
    actor Caller
    participant App as Application Service
    participant CallerRepo as CallerReadRepository
    participant Store as TemplateEventStore
    participant Template as Template (Decider)
    participant Bus as EventBus

    Caller->>+App: activate(templateIdentifier)
    App->>CallerRepo: find(caller)
    CallerRepo-->>App: Caller (Active)
    App->>Store: load(templateIdentifier)
    Store-->>App: events[]
    App->>Template: evolve(events) → state
    Note over App,Template: state = None → 404 Not Found
    Note over App,Template: state.owner != caller → 404 Not Found
    Note over App,Template: state.status != Draft → 代替シナリオ
    App->>Template: decide(Activate, state)
    Template-->>App: [TemplateActivated]
    App->>Store: appends(templateIdentifier, events, expectedVersion)
    App->>Bus: publishes(events)
    App-->>-Caller: { templateIdentifier, status: Active }
```

### 詳細ステップ

1. **Caller** が activate API を呼び出す
2. **Application Service** が `CallerReadRepository.find(caller)` を実行し Active 確認
   - 失敗 → 代替: **認可失敗**
3. **Application Service** が `TemplateEventStore.load(templateIdentifier)` で events を取得
   - 結果が空 → 代替: **未存在 / 他 Caller 所有**
4. **Application Service** が events を `evolve` で fold し、現在 state を復元
5. **Application Service** が `state.owner != caller` を判定
   - 不一致 → 代替: **未存在 / 他 Caller 所有** (404、情報漏洩防止)
6. **Application Service** が `state.status` を判定
   - `Active` → 代替: **既公開 (重複)**
   - `Archived` → 代替: **公開不可 (Archived)**
   - `Draft` → 7 へ
7. **Application Service** が `Template.decide(Activate, state)` を呼ぶ
   - 戻り値: `[TemplateActivated]`
8. **Application Service** が `TemplateEventStore.appends(templateIdentifier, events, expectedVersion=events.length)` で永続化
9. **Application Service** が `EventBus.publishes(events)` で発行
10. **Application Service** が Caller に `{ templateIdentifier, status: Active }` を返却

## 代替シナリオ (Alternative Flow)

### 認可失敗

- **発生条件**: ステップ 2 で Caller が未登録 / Suspended / Revoked
- **動作**: 認可エラーを返却
- **結果**:
  - HTTP: 401 Unauthorized または 403 Forbidden
  - 発行イベント: なし
  - 永続化: なし

### 未存在 / 他 Caller 所有

- **発生条件**: ステップ 3 で events が空、もしくはステップ 5 で `state.owner != caller`
- **動作**: 存在しないものとして応答 (情報漏洩防止)
- **結果**:
  - HTTP: 404 Not Found
  - 出力: エラーコード
  - 発行イベント: なし
  - 永続化: なし

### 既公開 (重複)

- **発生条件**: ステップ 6 で `state.status = Active`
- **動作**: 新規 Event は発行せず、現在状態を返却 (冪等)
- **結果**:
  - HTTP: 200 OK
  - 出力: `{ templateIdentifier, status: Active, isAlreadyActive: true }`
  - 発行イベント: なし
  - 永続化: 変更なし

### 公開不可 (Archived)

- **発生条件**: ステップ 6 で `state.status = Archived`
- **動作**: 公開不能エラーを返却 (Archived は終端状態)
- **結果**:
  - HTTP: 409 Conflict
  - 出力: エラーコード + 現在 status
  - 発行イベント: なし
  - 永続化: なし

## 事後条件 (Postcondition)

### 主シナリオ完了時

- Template が `Active` 状態に遷移し永続化
- `TemplateActivated` event が EventStore に append され EventBus で publish 済み
- 後続: dispatch UC から `template` 指定で当該 Template を参照可能になる

### 代替シナリオ (既公開) 完了時

- 状態に変化なし、Caller には現在状態が冪等に返却される

### 代替シナリオ (認可失敗 / 未存在 / 公開不可) 完了時

- システム状態に変化なし

## 出力

| フィールド名 | 論理名 | 型 | 保持数 | 備考 |
| - | - | - | - | - |
| templateIdentifier | テンプレート識別子 | TemplateIdentifier | 1 | |
| status | 状態 | TemplateStatus | 1 | 主シナリオ時 = `Active` |
| isAlreadyActive | 既公開フラグ | 真偽値 | 1 | 重複時 true、新規公開時 false |

## 関連集約

| 集約 | 役割 | アクセス方法 |
| - | - | - |
| Template | 主集約。`Activate` コマンドを発行 | `decide` + `evolve` (events を load して state 復元 → Activate 適用) |
| Caller | 認可参照 | `CallerReadRepository.find` |

## 関連 Repository / EventStore

| 種別 | 名前 | メソッド | 用途 |
| - | - | - | - |
| EventStore | `TemplateEventStore` | `load`, `appends` | events 復元 + `TemplateActivated` event 永続化 |
| ReadRepository | `CallerReadRepository` | `find` | 認可参照 |
| EventBus | (port) | `publishes` | ドメインイベント配信 |

## 発行ドメインイベント

### 主シナリオ

- `TemplateActivated(eventIdentifier, templateIdentifier, occurredAt, eventVersion=1)`

### 代替シナリオ

新規イベントは発行されない。

### 購読する Subscriber

| Subscriber | 受信 | 処理内容 |
| - | - | - |
| AuditLogger | ✓ | 監査ログ記録 |
| MessageEnqueuer | - | 本イベント未購読 |
| MessageRetrier | - | 本イベント未購読 |
| DispatchCounterUpdater | - | 本イベント未購読 |
| CallerWebhookNotifier | - | 本イベント未購読 |
| MessageCascadeCanceller | - | 本イベント未購読 |
| SuppressionListUpdater | - | 本イベント未購読 |

## 関連仕様 (Specification)

本ユースケース範囲では Specification は使用しない (公開可否は `state.status = Draft` で判定、`TemplateStatus.canPublish()` の委譲)。
