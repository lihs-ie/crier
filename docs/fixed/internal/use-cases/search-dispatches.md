# 送信指示検索ユースケース

## 概要

呼び出し元アプリケーションが自身の発行した送信指示 (MessageDispatch) を検索条件 (`Criteria`) で複数取得するユースケース。
caller フィルタが強制適用され、自身の Dispatch のみ取得可能。

## Bounded Context

Dispatch BC (`../bounded-contexts/dispatch/`)

## 主アクター

外部 Caller アプリケーション (`CallerIdentifier` で識別される)。

## トリガー

外部 HTTP API 呼び出し (例: `GET /dispatches?status=...&...` または `POST /dispatches/search`)。

## 入力

| フィールド名 | 論理名 | 型 | 保持数 | 備考 |
| - | - | - | - | - |
| caller | 呼び出し元 | CallerIdentifier | 1 | 認証情報から導出 |
| criteria | 検索条件 | Criteria | 1 | message-dispatch.md の `Criteria` 参照 |

### 入力検証ルール

- `criteria.limit` (指定時) は 1 以上、実装上限 (例: 100) 以下
- `criteria.offset` (指定時) は 0 以上
- `criteria.receivedFrom` と `criteria.receivedUntil` の両方が指定される場合、`receivedFrom <= receivedUntil`
- `criteria.status` が指定される場合、リストは空でない
- `criteria.caller` が指定される場合、認証 caller と一致 (不一致は **caller 不一致** 代替シナリオへ)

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

    Caller->>+App: search(criteria)
    App->>CallerRepo: find(caller)
    CallerRepo-->>App: Caller (Active)
    App->>App: criteria.caller を認証 caller に強制注入 / 一致確認
    App->>DispatchRepo: search(criteria)
    DispatchRepo-->>App: MessageDispatch[], totalCount
    App-->>-Caller: { dispatches, totalCount, hasMore }
```

### 詳細ステップ

1. **Caller** が検索 API を呼び出す
2. **Application Service** が `CallerReadRepository.find(caller)` を実行し Active 確認
   - 失敗 → 代替: **認可失敗**
3. **Application Service** が `criteria.caller` を判定
   - 未指定 → 認証 caller を強制注入 (`criteria.caller = caller`)
   - 指定済みかつ認証 caller と一致 → そのまま続行
   - 指定済みかつ認証 caller と不一致 → 代替: **caller 不一致**
4. **Application Service** が入力検証ルールをチェック
   - 失敗 → 代替: **検証失敗**
5. **Application Service** が `MessageDispatchReadRepository.search(criteria)` を実行
6. **Application Service** が結果リスト + 総件数 + 後続データ有無を Caller に返却

## 代替シナリオ (Alternative Flow)

### 認可失敗

- **発生条件**: ステップ 2 で Caller が未登録 / Suspended / Revoked
- **動作**: 認可エラー
- **結果**:
  - HTTP: 401 Unauthorized または 403 Forbidden
  - 発行イベント: なし

### caller 不一致

- **発生条件**: ステップ 3 で `criteria.caller` が認証 caller と異なる
- **動作**: 他 Caller の Dispatch 検索を意図したものとして拒否
- **結果**:
  - HTTP: 403 Forbidden
  - 出力: エラーコード
  - 発行イベント: なし

### 検証失敗

- **発生条件**: ステップ 4 で入力検証ルール違反 (limit/offset 不正、receivedFrom/Until 矛盾、status リスト空など)
- **動作**: 入力エラーを返却
- **結果**:
  - HTTP: 400 Bad Request
  - 出力: エラーコード + 違反フィールド一覧
  - 発行イベント: なし

## 事後条件 (Postcondition)

- システム状態に変化なし (read-only ユースケース)
- Caller には検索結果リスト + 総件数 + 後続データ有無が返却されている

## 出力

| フィールド名 | 論理名 | 型 | 保持数 | 備考 |
| - | - | - | - | - |
| dispatches | 結果リスト | MessageDispatch | 0..N | 完全状態の配列 (get-dispatch と同じフィールド) |
| totalCount | 総件数 | 整数 | 1 | criteria のフィルタ適用後の総件数 (limit/offset を除いた値) |
| hasMore | 後続データ有無 | 真偽値 | 1 | `offset + dispatches.length < totalCount` のとき true |

## 関連集約

| 集約 | 役割 | アクセス方法 |
| - | - | - |
| MessageDispatch | 検索対象 | `MessageDispatchReadRepository.search` |
| Caller | 認可参照 | `CallerReadRepository.find` |

## 関連 Repository / EventStore

| 種別 | 名前 | メソッド | 用途 |
| - | - | - | - |
| ReadRepository | `MessageDispatchReadRepository` | `search` | Dispatch 検索 |
| ReadRepository | `CallerReadRepository` | `find` | 認可参照 |

EventStore および EventBus は本 UC では使用しない (read-only)。

## 発行ドメインイベント

なし (read-only ユースケース)。

## 関連仕様 (Specification)

なし。
