# 呼び出し元取得ユースケース

## 概要

通知基盤の運用者 (operator) が管理画面で Caller 一覧から特定の Caller を選択し、詳細画面に遷移する際に呼び出される read-only ユースケース。
識別子で単一取得し、Caller 集約の完全状態を返却する。`webhookSigningSecret` は完全マスクされた状態で返却される (平文取得は register-caller / edit-caller の Configure / Rotate 時のレスポンスに限定)。

## Bounded Context

CallerManagement BC (`../bounded-contexts/caller-management/`)。Operator 用 ReadModel 参照。

## 主アクター

通知基盤の運用者 (operator)。
operator 専用 IAM role (例: `roles/crier.admin`) を付与された Service Account を経由して呼び出す。

## トリガー

外部 HTTP API 呼び出し (例: `GET /admin/callers/{id}`)。
受付サービスの一般 API (`/dispatches` 等) とは別の admin endpoint として公開し、operator IAM role でのみアクセス可能とする。

## 入力

| フィールド名 | 論理名 | 型 | 保持数 | 備考 |
| - | - | - | - | - |
| callerIdentifier | 対象識別子 | CallerIdentifier | 1 | 管理画面の一覧から選択された Caller の識別子 |

### 入力検証ルール

- `callerIdentifier` は ULID 形式 (`CallerIdentifier` VO の不変条件に従う)

## 前提条件 (Precondition)

- 呼び出し元が operator IAM role (`roles/crier.admin` 等) を保持していること

## 主シナリオ (Main Flow)

### シーケンス図

```mermaid
sequenceDiagram
    actor Operator
    participant App as Application Service
    participant CallerRepo as CallerReadRepository

    Operator->>+App: get(callerIdentifier)
    App->>App: operator IAM 検証
    App->>CallerRepo: find(callerIdentifier)
    CallerRepo-->>App: Caller (0..1)
    Note over App: 結果が未指定 → 404 Not Found
    App->>App: webhookConfiguration.signingSecret をマスク
    App-->>-Operator: Caller (signingSecret マスク済み完全状態)
```

### 詳細ステップ

1. **Operator** が get API を呼び出す
2. **Application Service** が IAM 検証で operator role を確認
   - 失敗 → 代替: **認可失敗 (operator 権限なし)**
3. **Application Service** が入力検証を実行
   - 失敗 → 代替: **検証失敗**
4. **Application Service** が `CallerReadRepository.find(callerIdentifier)` で Caller を取得
   - 結果が未指定 → 代替: **未存在**
5. **Application Service** が Caller の `webhookConfiguration.signingSecret` を `WebhookSigningSecret.masked()` でマスクした表現に置換
6. **Application Service** が Operator に Caller の完全状態を返却

## 代替シナリオ (Alternative Flow)

### 認可失敗 (operator 権限なし)

- **発生条件**: ステップ 2 で IAM 検証失敗 (operator role 未保有 / token 無効)
- **動作**: 認可エラーを返却
- **結果**:
  - HTTP: 401 Unauthorized または 403 Forbidden
  - 発行イベント: なし

### 検証失敗

- **発生条件**: ステップ 3 で入力検証ルール違反 (ULID 形式不正)
- **動作**: 入力エラーを返却
- **結果**:
  - HTTP: 400 Bad Request
  - 出力: エラーコード + 違反フィールド一覧
  - 発行イベント: なし

### 未存在

- **発生条件**: ステップ 4 で `CallerReadRepository.find` が未指定 (該当 Caller なし) を返却
- **動作**: 存在しないものとして応答
- **結果**:
  - HTTP: 404 Not Found
  - 出力: エラーコード
  - 発行イベント: なし

## 事後条件 (Postcondition)

- システム状態に変化なし (read-only ユースケース)
- Operator には Caller の完全状態が返却されている (`signingSecret` はマスク済み)

## 出力

Caller 集約の完全状態。`CallerState` の variant に応じて保持フィールドが異なる (caller.md 参照)。

| フィールド名 | 論理名 | 型 | 保持数 | 備考 |
| - | - | - | - | - |
| callerIdentifier | 識別子 | CallerIdentifier | 1 | |
| serviceAccountEmail | サービスアカウントemail | ServiceAccountEmail | 1 | |
| phase | 状態フェーズ | CallerStatePhase | 1 | `Active` / `Suspended` / `Revoked` |
| webhook | Webhook 設定 | CallerWebhook | 1 | `Disabled` または `Enabled(WebhookConfiguration)`。`Enabled` の場合 `signingSecret` は `***` マスク |
| suspension | 一時停止情報 | Suspension | 0..1 | `phase = Suspended` のときのみ含まれる |
| revocation | 取消情報 | Revocation | 0..1 | `phase = Revoked` のときのみ含まれる |
| timeline | タイムライン | Timeline | 1 | createdAt / updatedAt |

> 注: `webhookSigningSecret` の平文値はサーバ内のみで保持され、本 UC のレスポンスでは `WebhookSigningSecret.masked()` の戻り値 (`***`) として返却される。平文取得は register-caller / edit-caller の Configure / Rotate サブシナリオの初回レスポンス 1 回限り。

## 関連集約

| 集約 | 役割 | アクセス方法 |
| - | - | - |
| Caller | 取得対象 | `CallerReadRepository.find` |

## 関連 Repository / EventStore / Port

| 種別 | 名前 | メソッド | 用途 |
| - | - | - | - |
| ReadRepository | `CallerReadRepository` | `find` | Caller の単一取得 |

EventStore および EventBus は本 UC では使用しない (read-only)。

## 発行ドメインイベント

なし (read-only ユースケース)。

## 関連仕様 (Specification)

なし。

## 備考

- 管理画面の一覧から詳細画面への遷移を想定したシンプルな単一取得 UC
- SA email や状態フェーズによる検索は `search-caller.md` を参照
- 編集操作 (Suspend / Revoke / Webhook 変更等) は `edit-caller.md` を参照
- operator IAM role の付与方針は ADR-001 後続の運用 ADR で確定する
