# テンプレート作成ユースケース

## 概要

呼び出し元アプリケーションが新規テンプレートを作成するユースケース。
作成時の状態は `Draft`。Template は Caller スコープで所有され、`TemplateName` は同一 Caller 内で一意。
作成成功後に `activate-template` UC で `Active` に遷移させて初めて配信に利用できる。

## Bounded Context

TemplateManagement BC (`../bounded-contexts/template-management/`)

## 主アクター

外部 Caller アプリケーション (`CallerIdentifier` で識別される)。

## トリガー

外部 HTTP API 呼び出し (例: `POST /templates`)。
具体的な API スキーマは別 ADR で定義する。

## 入力

| フィールド名 | 論理名 | 型 | 保持数 | 備考 |
| - | - | - | - | - |
| caller | 呼び出し元 | CallerIdentifier | 1 | 認証情報から導出 |
| name | 名前 | TemplateName | 1 | semantic key、Caller 内で一意 |
| content | コンテンツ | Content | 1 | チャネル別 variant のいずれか |
| variables | 変数 | TemplateVariable | 0..N | 変数宣言 |

### 入力検証ルール

- `name` は `TemplateName` VO の不変条件に従う (1〜100 文字、kebab-case 形式)
- `content` は `Content` の variant ごとの不変条件に従う
- `variables` 内に同一の変数名 (`TemplateVariable.name`) が 2 つ以上存在しない
- `variables` の各要素は `TemplateVariable` VO の不変条件に従う (変数名形式、required と defaultValue の排他、defaultValue の型整合)
- `content` 内で参照される変数 (placeholder) は、すべて `variables` で宣言されている

## 前提条件 (Precondition)

- Caller が登録済みかつ `Active` 状態
- 認証情報が有効 (期限内、IAM 検証済み)

## 主シナリオ (Main Flow)

### シーケンス図

```mermaid
sequenceDiagram
    actor Caller
    participant App as Application Service
    participant CallerRepo as CallerReadRepository
    participant TemplateRepo as TemplateReadRepository
    participant Template as Template (Decider)
    participant Store as TemplateEventStore
    participant Bus as EventBus

    Caller->>+App: create(caller, name, content, variables)
    App->>CallerRepo: find(caller)
    CallerRepo-->>App: Caller (Active)
    App->>App: 入力検証
    App->>TemplateRepo: findByName(caller, name)
    TemplateRepo-->>App: None (重複なし)
    App->>App: TemplateIdentifier.generate()
    App->>Template: decide(Create(identifier, owner=caller, name, content, variables), state=None)
    Template-->>App: [TemplateCreated(owner, name, content, variables)]
    App->>Store: appends(identifier, events, expectedVersion=0)
    App->>Bus: publishes(events)
    App-->>-Caller: { templateIdentifier, status: Draft }
```

### 詳細ステップ

1. **Caller** が create API を呼び出す
2. **Application Service** が `CallerReadRepository.find(caller)` を実行し Active 確認
   - 失敗 → 代替: **認可失敗**
3. **Application Service** が入力検証を実行
   - 失敗 → 代替: **検証失敗**
4. **Application Service** が `TemplateReadRepository.findByName(caller, name)` で重複チェック
   - 既存あり → 代替: **名前重複**
5. **Application Service** が `TemplateIdentifier.generate()` で識別子を生成
6. **Application Service** が `Template.decide(Create(identifier, owner=caller, name, content, variables), state=None)` を呼ぶ
   - 戻り値: `[TemplateCreated(owner, name, content, variables)]`
7. **Application Service** が `TemplateEventStore.appends(identifier, [TemplateCreated], expectedVersion=0)` で永続化
8. **Application Service** が `EventBus.publishes([TemplateCreated])` で発行
9. **Application Service** が Caller に `{ templateIdentifier, status: Draft }` を返却

## 代替シナリオ (Alternative Flow)

### 認可失敗

- **発生条件**: ステップ 2 で Caller が未登録 / Suspended / Revoked
- **動作**: 認可エラーを返却
- **結果**:
  - HTTP: 401 Unauthorized または 403 Forbidden
  - 発行イベント: なし
  - 永続化: なし

### 検証失敗

- **発生条件**: ステップ 3 で入力検証ルール違反 (TemplateName 形式、TemplateVariable 不変条件、placeholder 未宣言 等)
- **動作**: 入力エラー詳細を返却
- **結果**:
  - HTTP: 400 Bad Request
  - 出力: エラーコード + 違反フィールド一覧
  - 発行イベント: なし
  - 永続化: なし

### 名前重複

- **発生条件**: ステップ 4 で `TemplateReadRepository.findByName(caller, name)` が既存 Template を返した
- **動作**: 重複エラーを返却
- **結果**:
  - HTTP: 409 Conflict
  - 出力: エラーコード + 重複した既存 Template の `templateIdentifier`
  - 発行イベント: なし
  - 永続化: なし

## 事後条件 (Postcondition)

### 主シナリオ完了時

- 新規 Template が `Draft` 状態で永続化されている (`TemplateCreated` event が EventStore に append 済み)
- `EventBus` 経由で `TemplateCreated` が発行され、`AuditLogger` が監査ログに記録している
- Caller には新規 `templateIdentifier` が返却されている
- 後続: `activate-template` UC で Active 遷移させることで配信利用可能になる

### 代替シナリオ完了時

- システム状態に変化なし
- 永続化・イベント発行なし

## 出力

| フィールド名 | 論理名 | 型 | 保持数 | 備考 |
| - | - | - | - | - |
| templateIdentifier | テンプレート識別子 | TemplateIdentifier | 1 | 新規 |
| status | 状態 | TemplateStatus | 1 | `Draft` 固定 |

## 関連集約

| 集約 | 役割 | アクセス方法 |
| - | - | - |
| Template | 主集約。新規生成して `Create` コマンドを発行 | `decide` + `evolve` (state=None から `TemplateCreated` を適用) |
| Caller | 認可参照 (Active 状態確認) | `CallerReadRepository.find` |

## 関連 Repository / EventStore

| 種別 | 名前 | メソッド | 用途 |
| - | - | - | - |
| EventStore | `TemplateEventStore` | `appends` | `TemplateCreated` の永続化 |
| ReadRepository | `TemplateReadRepository` | `findByName` | (caller, name) スコープでの重複チェック |
| ReadRepository | `CallerReadRepository` | `find` | 認可参照 |
| EventBus | (port) | `publishes` | ドメインイベント配信 |

## 発行ドメインイベント

### 主シナリオ

- `TemplateCreated(eventIdentifier, templateIdentifier, occurredAt, eventVersion=1, owner, name, content, variables)`

### 代替シナリオ

新規イベントは発行されない。

### 購読する Subscriber

| Subscriber | 受信 | 処理内容 |
| - | - | - |
| AuditLogger | ✓ | 監査ログに記録 (PII マスキング適用、Content 本文は集計のみ) |
| MessageEnqueuer | - | 本イベント未購読 |
| MessageRetrier | - | 本イベント未購読 |
| DispatchCounterUpdater | - | 本イベント未購読 |
| CallerWebhookNotifier | - | 本イベント未購読 |
| MessageCascadeCanceller | - | 本イベント未購読 |
| SuppressionListUpdater | - | 本イベント未購読 |

## 関連仕様 (Specification)

本ユースケース範囲では Specification は使用しない (検証は入力検証ルールと VO の不変条件で完結)。
