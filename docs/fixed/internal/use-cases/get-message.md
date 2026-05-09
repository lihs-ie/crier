# メッセージ取得ユースケース

## 概要

通知基盤の運用者 (operator) が管理画面で Message 一覧から特定の Message を選択し、詳細画面に遷移する際に呼び出される read-only ユースケース。
識別子で単一取得し、Message 集約の完全状態を返却する。
`address` および `content` は **マスクせず生のまま** 返却される。PII 保護の責務は admin endpoint の operator IAM 制限に一元化する。

## Bounded Context

Delivery BC (`../bounded-contexts/delivery/`)。Operator 用 ReadModel 参照。

## 主アクター

通知基盤の運用者 (operator)。
operator 専用 IAM role (`roles/crier.admin` 等) を付与された Service Account を経由して呼び出す。

## トリガー

外部 HTTP API 呼び出し (例: `GET /admin/messages/{id}`)。
受付サービスの一般 API (`/dispatches` 等) とは別の admin endpoint として公開し、operator IAM role でのみアクセス可能とする。

## 入力

| フィールド名 | 論理名 | 型 | 保持数 | 備考 |
| - | - | - | - | - |
| messageIdentifier | 対象識別子 | MessageIdentifier | 1 | 管理画面の一覧から選択された Message の識別子 |

### 入力検証ルール

- `messageIdentifier` は ULID 形式 (`MessageIdentifier` VO の不変条件に従う)

## 前提条件 (Precondition)

- 呼び出し元が operator IAM role (`roles/crier.admin` 等) を保持していること

## 主シナリオ (Main Flow)

### シーケンス図

```mermaid
sequenceDiagram
    actor Operator
    participant App as Application Service
    participant MessageRepo as MessageReadRepository

    Operator->>+App: get(messageIdentifier)
    App->>App: operator IAM 検証
    App->>MessageRepo: find(messageIdentifier)
    MessageRepo-->>App: Message (0..1)
    Note over App: 結果が未指定 → 404 Not Found
    App-->>-Operator: Message (完全状態、address/content は生のまま)
```

### 詳細ステップ

1. **Operator** が get API を呼び出す
2. **Application Service** が IAM 検証で operator role を確認
   - 失敗 → 代替: **認可失敗 (operator 権限なし)**
3. **Application Service** が入力検証を実行
   - 失敗 → 代替: **検証失敗**
4. **Application Service** が `MessageReadRepository.find(messageIdentifier)` で Message を取得
   - 結果が未指定 → 代替: **未存在**
5. **Application Service** が Operator に Message の完全状態を返却
   - `address` および `content` は変換せずそのまま返却 (PII マスクなし)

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

- **発生条件**: ステップ 4 で `MessageReadRepository.find` が未指定 (該当 Message なし) を返却
- **動作**: 存在しないものとして応答
- **結果**:
  - HTTP: 404 Not Found
  - 出力: エラーコード
  - 発行イベント: なし

## 事後条件 (Postcondition)

- システム状態に変化なし (read-only ユースケース)
- Operator には Message の完全状態が返却されている (`address` / `content` は生のまま)
- AuditLogger は operator による get 実行を監査ログに記録する (`subscribers/audit-log-record.md` 参照)

## 出力

Message 集約の完全状態。`MessageState` の variant に応じて保持フィールドが異なる (`message.md` 参照)。

| フィールド名 | 論理名 | 型 | 保持数 | 備考 |
| - | - | - | - | - |
| identifier | 識別子 | MessageIdentifier | 1 | |
| dispatch | 送信指示 | MessageDispatchIdentifier | 1 | 派生元の MessageDispatch への参照 |
| channel | チャネル | Channel | 1 | Email / SMS / PushFCM / PushAPNs / LINE / Slack |
| sender | 送り主 | Sender | 1 | `channel` に対応する variant を保持 |
| address | 宛先 | Address | 1 | `channel` に対応する variant を保持。マスクせず生のまま |
| content | コンテンツ | Content | 1 | `channel` に対応する variant を保持。本文も生のまま |
| template | テンプレート | TemplateIdentifier | 0..1 | 派生元の Template への参照 |
| retryPolicy | リトライポリシー | RetryPolicy | 1 | Message 生成時のスナップショット |
| state | 状態 | MessageState | 1 | variant に応じた追加フィールドを含む (下表) |
| timeline | タイムライン | Timeline | 1 | createdAt / updatedAt |

### `state` の variant 別追加フィールド

| variant | 追加フィールド |
| - | - |
| Validated | - |
| Rejected | reason: RejectionReason |
| Suppressed | - |
| OptedOut | - |
| Throttled | - |
| Scheduled | scheduledAt: 日時 |
| RetryScheduled | attempts: DeliveryAttempt (1..N), nextRetryAt: 日時 |
| Cancelled | - |
| Queued | - |
| Dispatching | - |
| Sent | attempts: DeliveryAttempt (1..N) |
| Delivered | attempts: DeliveryAttempt (1..N), deliveredAt: 日時 |
| Read | attempts: DeliveryAttempt (1..N), deliveredAt: 日時, readAt: 日時 |
| Clicked | attempts: DeliveryAttempt (1..N), confirmation: ClickConfirmation |
| TransientlyFailed | attempts: DeliveryAttempt (1..N) |
| Bounced | attempts: DeliveryAttempt (1..N), bouncedAt: 日時 |
| Failed | attempts: DeliveryAttempt (1..N) |
| Exhausted | attempts: DeliveryAttempt (1..N) |

> 注: `attempts` の各 `DeliveryAttempt` には `attemptNumber` / `attemptedAt` / `outcome` (SuccessOutcome では `providerMessage`、FailureOutcome では `errorCode` / `errorMessage` / `isTransient` / `nextRetryAt`) が含まれる (`message.md` 参照)。障害調査・配信状態追跡で operator が参照する主たる情報源となる。

## 関連集約

| 集約 | 役割 | アクセス方法 |
| - | - | - |
| Message | 取得対象 | `MessageReadRepository.find` |

## 関連 Repository / EventStore / Port

| 種別 | 名前 | メソッド | 用途 |
| - | - | - | - |
| ReadRepository | `MessageReadRepository` | `find` | Message の単一取得 |

EventStore および EventBus は本 UC では使用しない (read-only)。

## 発行ドメインイベント

なし (read-only ユースケース)。

## 関連仕様 (Specification)

なし。

## 備考

- 管理画面の一覧から詳細画面への遷移を想定したシンプルな単一取得 UC
- 一覧取得は `search-message.md` を参照
- **PII 保護の境界**: 本 UC は `address` (受信者メールアドレス・電話番号・デバイストークン等) および `content` (メール本文・通知本文) を生で返却する。障害調査・配送状態追跡で operator が必要とする情報を提供する一方、受信者 PII の保護は admin endpoint への operator IAM 制限が唯一の壁となる。admin endpoint の IAM 設定および認証経路は ADR-001 後続の運用 ADR で厳格に確定する責務を負う
- Caller 自身が自身配下の Message を単一取得する経路は本 UC の対象外。将来必要となった場合は別 UC として認証 caller の所有確認を加える形で起票する (get-dispatch.md と同パターン)
- operator IAM role の付与方針は ADR-001 後続の運用 ADR で確定する
