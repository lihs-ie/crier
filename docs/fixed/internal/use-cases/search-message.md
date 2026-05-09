# メッセージ検索ユースケース

## 概要

通知基盤の運用者 (operator) が管理画面で Message 一覧を取得する際に呼び出される read-only ユースケース。
状態フェーズ・チャネル・タイムライン範囲・呼び出し元/送信指示識別子・ページング条件で絞り込み、複数の Message を `Criteria` 指定で取得する。
operator は全 Caller を横断して検索可能 (`criteria.caller` を未指定にすると全件対象)。
各 Message の `address` および `content` は **マスクせず生のまま** 返却される。PII 保護の責務は admin endpoint の operator IAM 制限に一元化する。

## Bounded Context

Delivery BC (`../bounded-contexts/delivery/`)

## 主アクター

通知基盤の運用者 (operator)。
operator 専用 IAM role (`roles/crier.admin` 等) を付与された Service Account を経由して呼び出す。

## トリガー

外部 HTTP API 呼び出し (例: `POST /admin/messages/search` または `GET /admin/messages?phase=...&channel=...&...`)。
受付サービスの一般 API (`/dispatches` 等) とは別の admin endpoint として公開し、operator IAM role でのみアクセス可能とする。

## 入力

| フィールド名 | 論理名 | 型 | 保持数 | 備考 |
| - | - | - | - | - |
| criteria | 検索条件 | Criteria | 1 | message.md の `Criteria` を参照 |

`criteria` のフィールド (message.md より):

| フィールド名 | 論理名 | 型 | 保持数 | 備考 |
| - | - | - | - | - |
| caller | 呼び出し元 | CallerIdentifier | 0..1 | この Caller に紐づく Dispatch から派生した Message を絞る。未指定で全 Caller 横断検索 |
| dispatch | 送信指示 | MessageDispatchIdentifier | 0..1 | 特定 Dispatch 配下の Message に絞る |
| phase | 状態フェーズ | DeliveryStatus | 0..N | 指定状態のいずれかに該当する Message を絞る |
| channel | チャネル | Channel | 0..N | 指定チャネルのいずれかに該当する Message を絞る |
| occurredFrom | 開始時刻 | 日時 | 0..1 | `timeline.createdAt` がこの時刻以降 |
| occurredUntil | 終了時刻 | 日時 | 0..1 | `timeline.createdAt` がこの時刻以前 |
| limit | 取得上限 | 整数 | 0..1 | 結果件数の上限 |
| offset | 取得開始位置 | 整数 | 0..1 | ページング用 |

### 入力検証ルール

- `criteria.limit` (指定時) は 1 以上、実装上限 (例: 100) 以下
- `criteria.offset` (指定時) は 0 以上
- `criteria.phase` (指定時) のリストは空でない (最低 1 件)
- `criteria.channel` (指定時) のリストは空でない (最低 1 件)
- `criteria.occurredFrom` と `criteria.occurredUntil` の両方が指定される場合、`occurredFrom <= occurredUntil`

## 前提条件 (Precondition)

- 呼び出し元が operator IAM role (`roles/crier.admin` 等) を保持していること

## 主シナリオ (Main Flow)

### シーケンス図

```mermaid
sequenceDiagram
    actor Operator
    participant App as Application Service
    participant MessageRepo as MessageReadRepository

    Operator->>+App: search(criteria)
    App->>App: operator IAM 検証
    App->>App: 入力検証
    App->>MessageRepo: search(criteria)
    MessageRepo-->>App: messages (0..N), totalCount
    App-->>-Operator: { messages, totalCount, hasMore }
```

### 詳細ステップ

1. **Operator** が search API を呼び出す
2. **Application Service** が IAM 検証で operator role を確認
   - 失敗 → 代替: **認可失敗 (operator 権限なし)**
3. **Application Service** が入力検証ルールをチェック
   - 失敗 → 代替: **検証失敗**
4. **Application Service** が `MessageReadRepository.search(criteria)` を実行
5. **Application Service** が結果リスト + 総件数 + 後続データ有無を Operator に返却
   - 各 Message の `address` および `content` は変換せずそのまま返却 (PII マスクなし)
   - `hasMore` は `(criteria.offset 既定値 0 を含む) + messages.length < totalCount` で算出

## 代替シナリオ (Alternative Flow)

### 認可失敗 (operator 権限なし)

- **発生条件**: ステップ 2 で IAM 検証失敗 (operator role 未保有 / token 無効)
- **動作**: 認可エラーを返却
- **結果**:
  - HTTP: 401 Unauthorized または 403 Forbidden
  - 発行イベント: なし

### 検証失敗

- **発生条件**: ステップ 3 で入力検証ルール違反 (limit/offset 不正、phase または channel リスト空、`occurredFrom > occurredUntil` 等)
- **動作**: 入力エラーを返却
- **結果**:
  - HTTP: 400 Bad Request
  - 出力: エラーコード + 違反フィールド一覧
  - 発行イベント: なし

## 事後条件 (Postcondition)

- システム状態に変化なし (read-only ユースケース)
- Operator には検索結果リスト + 総件数 + 後続データ有無が返却されている (各 Message は `address` / `content` を含む完全状態)
- AuditLogger は operator による search 実行を監査ログに記録する (`subscribers/audit-log-record.md` 参照)

## 出力

| フィールド名 | 論理名 | 型 | 保持数 | 備考 |
| - | - | - | - | - |
| messages | 結果リスト | Message | 0..N | 完全状態の配列 (get-message と同じフィールド構成、`address` / `content` はマスクせず生のまま) |
| totalCount | 総件数 | 整数 | 1 | 0 以上。criteria のフィルタ適用後の総件数 (limit/offset を除いた値) |
| hasMore | 後続データ有無 | 真偽値 | 1 | `(offset 既定値 0 を含む) + messages.length < totalCount` のとき true |

## 関連集約

| 集約 | 役割 | アクセス方法 |
| - | - | - |
| Message | 検索対象 | `MessageReadRepository.search` |

## 関連 Repository / EventStore / Port

| 種別 | 名前 | メソッド | 用途 |
| - | - | - | - |
| ReadRepository | `MessageReadRepository` | `search` | Message 検索 |

EventStore および EventBus は本 UC では使用しない (read-only)。

## 発行ドメインイベント

なし (read-only ユースケース)。

## 関連仕様 (Specification)

なし。

## 備考

- 管理画面の一覧表示を想定。一覧から特定 Message の詳細遷移は `get-message.md` を参照
- **PII 保護の境界**: 本 UC は `address` (受信者メールアドレス・電話番号・デバイストークン等) および `content` (メール本文・通知本文) を生で返却する。受信者 PII の保護は admin endpoint への operator IAM 制限が唯一の壁となるため、admin endpoint の IAM 設定および認証経路は ADR-001 後続の運用 ADR で厳格に確定する責務を負う
- Caller 自身が自身配下の Message を検索する経路は本 UC の対象外。将来必要となった場合は別 UC として `criteria.caller` を認証 caller に強制注入する形で起票する (search-dispatches.md と同パターン)
- 検索条件の追加 (例: `address` 部分一致、`providerMessage` 逆引き、`errorCode` フィルタ) は将来の拡張ポイント。`message.md` の `Criteria` 拡張とあわせて反映する
- 大量結果の取得時は `limit` を実装上限 (例: 100) で制約し、operator は offset で逐次取得する想定
- operator IAM role の付与方針は ADR-001 後続の運用 ADR で確定する
