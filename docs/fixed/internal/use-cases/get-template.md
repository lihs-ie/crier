# テンプレート取得ユースケース

## 概要

呼び出し元アプリケーションが自身が所有する Template を取得する read-only ユースケース。
2 つのキー種別 (識別子 / 名前) で取得可能で、いずれも Caller スコープに限定される (他 Caller 所有の Template は 404 として応答)。

## Bounded Context

TemplateManagement BC (`../bounded-contexts/template-management/`)

## 主アクター

外部 Caller アプリケーション (`CallerIdentifier` で識別される)。

## トリガー

外部 HTTP API 呼び出し:

- 識別子で取得: `GET /templates/{id}` → 内部的に `TemplateReadRepository.find(identifier)` を利用
- 名前で取得: `GET /templates?name={name}` → 内部的に `TemplateReadRepository.findByName(caller, name)` を利用

## 入力

主アクターは以下のいずれかを指定する (排他):

### キー種別 1: 識別子 (find)

| フィールド名 | 論理名 | 型 | 保持数 | 備考 |
| - | - | - | - | - |
| caller | 呼び出し元 | CallerIdentifier | 1 | 認証情報から導出 |
| templateIdentifier | 対象 | TemplateIdentifier | 1 | |

### キー種別 2: 名前 (findByName)

| フィールド名 | 論理名 | 型 | 保持数 | 備考 |
| - | - | - | - | - |
| caller | 呼び出し元 | CallerIdentifier | 1 | 認証情報から導出 |
| name | 名前 | TemplateName | 1 | semantic key |

### 入力検証ルール

- `templateIdentifier` (指定時) は ULID 形式
- `name` (指定時) は `TemplateName` VO の不変条件に従う
- `templateIdentifier` と `name` のいずれか一方のみ指定 (両方指定または両方欠落は 400 Bad Request)

## 前提条件 (Precondition)

- Caller が登録済みかつ `Active` 状態
- 認証情報が有効

## 主シナリオ (Main Flow)

### キー種別 1: 識別子 (find) のシーケンス図

```mermaid
sequenceDiagram
    actor Caller
    participant App as Application Service
    participant CallerRepo as CallerReadRepository
    participant TemplateRepo as TemplateReadRepository

    Caller->>+App: get(templateIdentifier)
    App->>CallerRepo: find(caller)
    CallerRepo-->>App: Caller (Active)
    App->>TemplateRepo: find(templateIdentifier)
    TemplateRepo-->>App: Template
    Note over App: template.owner != caller<br/>→ 404 Not Found
    App-->>-Caller: Template (完全状態)
```

### キー種別 2: 名前 (findByName) のシーケンス図

```mermaid
sequenceDiagram
    actor Caller
    participant App as Application Service
    participant CallerRepo as CallerReadRepository
    participant TemplateRepo as TemplateReadRepository

    Caller->>+App: get(name)
    App->>CallerRepo: find(caller)
    CallerRepo-->>App: Caller (Active)
    App->>TemplateRepo: findByName(caller, name)
    TemplateRepo-->>App: Template
    App-->>-Caller: Template (完全状態)
```

### 詳細ステップ (キー種別共通)

1. **Caller** が照会 API を呼び出す (識別子 or 名前)
2. **Application Service** が `CallerReadRepository.find(caller)` を実行し Active 確認
   - 失敗 → 代替: **認可失敗**
3. **Application Service** が入力検証を実行
   - 失敗 (両方指定 / 両方欠落 / 形式不正) → 代替: **検証失敗**
4. **Application Service** がキー種別に応じて Repository を呼び出す:
   - 識別子指定時: `TemplateReadRepository.find(templateIdentifier)`
     - 結果が None → 代替: **未存在**
     - 結果あり、`template.owner != caller` → 代替: **未存在 / 他 Caller 所有**
   - 名前指定時: `TemplateReadRepository.findByName(caller, name)`
     - 結果が None → 代替: **未存在**
     - 結果は (caller, name) スコープで返却されるため、所有者チェックは不要
5. **Application Service** が Template の完全状態を Caller に返却

## 代替シナリオ (Alternative Flow)

### 認可失敗

- **発生条件**: ステップ 2 で Caller が未登録 / Suspended / Revoked
- **動作**: 認可エラーを返却
- **結果**:
  - HTTP: 401 Unauthorized または 403 Forbidden
  - 発行イベント: なし

### 検証失敗

- **発生条件**: ステップ 3 で識別子と名前の両方指定 / 両方欠落、もしくは個別の形式不正
- **動作**: 検証エラーを返却
- **結果**:
  - HTTP: 400 Bad Request
  - 出力: エラーコード + 違反フィールド一覧

### 未存在

- **発生条件**: ステップ 4 で Repository が None を返却
- **動作**: 存在しないものとして応答
- **結果**:
  - HTTP: 404 Not Found
  - 出力: エラーコード

### 未存在 / 他 Caller 所有 (識別子指定時のみ)

- **発生条件**: ステップ 4 で `template.owner != caller`
- **動作**: 存在しないものとして応答 (情報漏洩防止)
- **結果**:
  - HTTP: 404 Not Found
  - 出力: エラーコード

> 注: findByName は引数に caller を含むため、他 Caller 所有のレコードは Repository 層で除外される。識別子指定時のみアプリケーション層で所有者チェックを行う。

## 事後条件 (Postcondition)

- システム状態に変化なし (read-only ユースケース)
- Caller には Template の完全状態が返却されている

## 出力

Template 集約の全フィールド (template.md 参照):

| フィールド名 | 論理名 | 型 | 保持数 | 備考 |
| - | - | - | - | - |
| identifier | 識別子 | TemplateIdentifier | 1 | |
| owner | 所有者 | CallerIdentifier | 1 | 取得した Caller と一致 |
| name | 名前 | TemplateName | 1 | |
| status | 状態 | TemplateStatus | 1 | Draft / Active / Archived |
| variables | 変数 | TemplateVariable | 0..N | |
| content | コンテンツ | Content | 1 | |
| timeline | タイムライン | Timeline | 1 | |

## 関連集約

| 集約 | 役割 | アクセス方法 |
| - | - | - |
| Template | 照会対象 | `TemplateReadRepository.find` または `findByName` |
| Caller | 認可参照 | `CallerReadRepository.find` |

## 関連 Repository / EventStore

| 種別 | 名前 | メソッド | 用途 |
| - | - | - | - |
| ReadRepository | `TemplateReadRepository` | `find` / `findByName` | Template 状態取得 |
| ReadRepository | `CallerReadRepository` | `find` | 認可参照 |

EventStore および EventBus は本 UC では使用しない (read-only)。

## 発行ドメインイベント

なし (read-only ユースケース)。

## 関連仕様 (Specification)

なし。
