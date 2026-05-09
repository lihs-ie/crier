# 呼び出し元検索ユースケース

## 概要

通知基盤の運用者 (operator) が管理画面で Caller 一覧を取得する際に呼び出される read-only ユースケース。
状態フェーズ・SA email ドメイン・ページング条件で絞り込み、複数の Caller を `Criteria` 指定で取得する。
各 Caller の `webhookSigningSecret` は完全マスクで返却される。

## Bounded Context

CallerManagement BC (`../bounded-contexts/caller-management/`)

## 主アクター

通知基盤の運用者 (operator)。
operator 専用 IAM role (`roles/crier.admin` 等) を付与された Service Account を経由して呼び出す。

## トリガー

外部 HTTP API 呼び出し (例: `POST /admin/callers/search` または `GET /admin/callers?phase=...&...`)。
受付サービスの一般 API とは別の admin endpoint。

## 入力

| フィールド名 | 論理名 | 型 | 保持数 | 備考 |
| - | - | - | - | - |
| criteria | 検索条件 | Criteria | 1 | caller.md の `Criteria` を参照 |

`criteria` のフィールド (caller.md より):

| フィールド名 | 論理名 | 型 | 保持数 | 備考 |
| - | - | - | - | - |
| phase | 状態フェーズ | CallerStatePhase | 0..N | 指定状態のいずれかに該当する Caller を絞る |
| serviceAccountEmailDomain | SA email ドメイン | 文字列 | 0..1 | `@` 以降のドメイン部一致 |
| limit | 取得上限 | 整数 | 0..1 | 結果件数の上限 |
| offset | 取得開始位置 | 整数 | 0..1 | ページング用 |

### 入力検証ルール

- `criteria.limit` (指定時) は 1 以上、実装上限 (例: 100) 以下
- `criteria.offset` (指定時) は 0 以上
- `criteria.phase` (指定時) のリストは空でない (最低 1 件)
- `criteria.serviceAccountEmailDomain` (指定時) は 1 文字以上

## 前提条件 (Precondition)

- 呼び出し元が operator IAM role (`roles/crier.admin` 等) を保持していること

## 主シナリオ (Main Flow)

### シーケンス図

```mermaid
sequenceDiagram
    actor Operator
    participant App as Application Service
    participant CallerRepo as CallerReadRepository

    Operator->>+App: search(criteria)
    App->>App: operator IAM 検証
    App->>App: 入力検証
    App->>CallerRepo: search(criteria)
    CallerRepo-->>App: callers (0..N), totalCount
    App->>App: 各 Caller の signingSecret をマスク
    App-->>-Operator: { callers, totalCount, hasMore }
```

### 詳細ステップ

1. **Operator** が search API を呼び出す
2. **Application Service** が IAM 検証で operator role を確認
   - 失敗 → 代替: **認可失敗 (operator 権限なし)**
3. **Application Service** が入力検証ルールをチェック
   - 失敗 → 代替: **検証失敗**
4. **Application Service** が `CallerReadRepository.search(criteria)` を実行
5. **Application Service** が各 Caller の `webhookConfiguration.signingSecret` を `WebhookSigningSecret.masked()` でマスクした表現に置換
6. **Application Service** が結果リスト + 総件数 + 後続データ有無を Operator に返却
   - `hasMore` は `(criteria.offset 既定値 0 を含む) + callers.length < totalCount` で算出

## 代替シナリオ (Alternative Flow)

### 認可失敗 (operator 権限なし)

- **発生条件**: ステップ 2 で IAM 検証失敗 (operator role 未保有 / token 無効)
- **動作**: 認可エラーを返却
- **結果**:
  - HTTP: 401 Unauthorized または 403 Forbidden
  - 発行イベント: なし

### 検証失敗

- **発生条件**: ステップ 3 で入力検証ルール違反 (limit/offset 不正、phase リスト空、serviceAccountEmailDomain 空文字列等)
- **動作**: 入力エラーを返却
- **結果**:
  - HTTP: 400 Bad Request
  - 出力: エラーコード + 違反フィールド一覧
  - 発行イベント: なし

## 事後条件 (Postcondition)

- システム状態に変化なし (read-only ユースケース)
- Operator には検索結果リスト + 総件数 + 後続データ有無が返却されている (各 Caller の `signingSecret` はマスク済み)

## 出力

| フィールド名 | 論理名 | 型 | 保持数 | 備考 |
| - | - | - | - | - |
| callers | 結果リスト | Caller | 0..N | 完全状態の配列 (get-caller と同じフィールド構成、`signingSecret` はマスク) |
| totalCount | 総件数 | 整数 | 1 | 0 以上。criteria のフィルタ適用後の総件数 (limit/offset を除いた値) |
| hasMore | 後続データ有無 | 真偽値 | 1 | `(offset 既定値 0 を含む) + callers.length < totalCount` のとき true |

## 関連集約

| 集約 | 役割 | アクセス方法 |
| - | - | - |
| Caller | 検索対象 | `CallerReadRepository.search` |

## 関連 Repository / EventStore / Port

| 種別 | 名前 | メソッド | 用途 |
| - | - | - | - |
| ReadRepository | `CallerReadRepository` | `search` | Caller 検索 |

EventStore および EventBus は本 UC では使用しない (read-only)。

## 発行ドメインイベント

なし (read-only ユースケース)。

## 関連仕様 (Specification)

なし。

## 備考

- 管理画面の一覧表示を想定。一覧から特定 Caller の詳細遷移は `get-caller.md` を参照
- 検索条件の追加 (例: 登録日時範囲、最終更新日時範囲) は将来の拡張ポイント。caller.md の `Criteria` 拡張とあわせて反映する
- 大量結果の取得時は `limit` を実装上限 (例: 100) で制約し、operator は offset で逐次取得する想定
