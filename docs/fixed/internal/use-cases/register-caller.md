# 呼び出し元登録ユースケース

## 概要

通知基盤の運用者 (operator) が新規 Caller を登録するユースケース。
登録時に GCP Service Account email を Caller 集約に紐づけ、必要に応じて Webhook URL と署名 secret を設定する。
署名 secret はサーバ側で安全な乱数として自動生成し、HTTP レスポンスで 1 度だけ平文返却する (再表示・再取得は不可、忘失時は別 UC `rotate-webhook-secret` で再発行)。

## Bounded Context

CallerManagement BC (`../bounded-contexts/caller-management/`)

## 主アクター

通知基盤の運用者 (operator)。
operator 専用 IAM role (例: `roles/crier.admin`) を付与された Service Account を経由して register API を呼び出す。

> 注: Caller 自身は register-caller を呼べない (chicken-and-egg 回避)。Caller アプリケーションを新規追加する際は、operator が事前に当該アプリの Service Account email で Caller を登録しておく必要がある。

## トリガー

外部 HTTP API 呼び出し (例: `POST /admin/callers`)。
受付サービスの一般 API (`/dispatches` 等) とは別の admin endpoint として公開し、operator IAM role でのみアクセス可能とする。

## 入力

| フィールド名 | 論理名 | 型 | 保持数 | 備考 |
| - | - | - | - | - |
| serviceAccountEmail | サービスアカウントemail | ServiceAccountEmail | 1 | GCP Service Account email |
| webhookURL | Webhook URL | WebhookURL | 0..1 | 未指定なら CallerWebhookNotifier はスキップ |

> `webhookSigningSecret` は入力に含めない (サーバ側で自動生成)。`webhookURL` 指定時のみ secret も生成され、両者を `WebhookConfiguration` として束ねて Caller 集約に保持される。

### 入力検証ルール

- `serviceAccountEmail` は `ServiceAccountEmail` VO の不変条件に従う (GCP SA email 形式)
- `webhookURL` (指定時) は `WebhookURL` VO の不変条件に従う (HTTPS のみ、FQDN ホスト、2048 文字以下)

## 前提条件 (Precondition)

- 呼び出し元が operator IAM role (`roles/crier.admin` 等) を保持していること (Cloud Run の IAM 認証で検証済み)
- 入力の `serviceAccountEmail` で識別される Service Account が GCP 上に実在することは本 UC では検証しない (operator の責任)

## 主シナリオ (Main Flow)

### シーケンス図

```mermaid
sequenceDiagram
    actor Operator
    participant App as Application Service
    participant CallerRepo as CallerReadRepository
    participant SecretGen as SecretGenerator
    participant Caller as Caller (Decider)
    participant Store as CallerEventStore
    participant Bus as EventBus

    Operator->>+App: register(serviceAccountEmail, webhookURL)
    App->>App: 入力検証
    App->>CallerRepo: findByServiceAccountEmail(serviceAccountEmail)
    CallerRepo-->>App: None (重複なし)

    alt webhookURL 指定あり
        App->>SecretGen: generate()
        SecretGen-->>App: WebhookSigningSecret
        App->>App: WebhookConfiguration.from(webhookURL, secret)
    else
        Note over App: webhookConfiguration = null
    end

    App->>App: CallerIdentifier.generate()
    App->>Caller: decide(Register(identifier, serviceAccountEmail, webhookConfiguration), state=None)
    Caller-->>App: [CallerRegistered(serviceAccountEmail, webhookConfiguration)]
    App->>Store: appends(identifier, events, expectedVersion=0)
    App->>Bus: publishes(events)
    App-->>-Operator: { callerIdentifier, status: Active, webhookSigningSecret }
```

### 詳細ステップ

1. **Operator** が register API を呼び出す
2. **Application Service** が IAM 検証で operator role を確認
   - 失敗 → 代替: **認可失敗 (operator 権限なし)**
3. **Application Service** が入力検証を実行
   - 失敗 → 代替: **検証失敗**
4. **Application Service** が `CallerReadRepository.findByServiceAccountEmail(serviceAccountEmail)` で重複チェック
   - 既存あり → 代替: **SA email 重複**
5. **Application Service** が `webhookURL` の指定有無を判定
   - 指定あり:
     - `SecretGenerator.generate()` (`WebhookSigningSecret.generate` の委譲) で 32 byte の暗号学的乱数を base64url で生成
     - `WebhookConfiguration.from(webhookURL, signingSecret)` で複合 VO を構築
   - 指定なし: `webhookConfiguration = null`
6. **Application Service** が `CallerIdentifier.generate()` で識別子を生成
7. **Application Service** が `Caller.decide(Register(identifier, serviceAccountEmail, webhookConfiguration), state=None)` を呼ぶ
   - 戻り値: `[CallerRegistered(serviceAccountEmail, webhookConfiguration)]`
8. **Application Service** が `CallerEventStore.appends(identifier, [CallerRegistered], expectedVersion=0)` で永続化
9. **Application Service** が `EventBus.publishes([CallerRegistered])` で発行
10. **Application Service** が Operator に `{ callerIdentifier, status: Active, webhookSigningSecret }` を返却
    - `webhookSigningSecret` は webhookURL 指定時のみ含まれる (1 回限りの平文返却)

## 代替シナリオ (Alternative Flow)

### 認可失敗 (operator 権限なし)

- **発生条件**: ステップ 2 で IAM 検証失敗 (operator role 未保有 / token 無効)
- **動作**: 認可エラーを返却
- **結果**:
  - HTTP: 401 Unauthorized または 403 Forbidden
  - 発行イベント: なし
  - 永続化: なし

### 検証失敗

- **発生条件**: ステップ 3 で入力検証ルール違反 (SA email 形式不正、webhookURL が HTTPS でない 等)
- **動作**: 入力エラー詳細を返却
- **結果**:
  - HTTP: 400 Bad Request
  - 出力: エラーコード + 違反フィールド一覧
  - 発行イベント: なし
  - 永続化: なし

### SA email 重複

- **発生条件**: ステップ 4 で `CallerReadRepository.findByServiceAccountEmail` が既存 Caller を返却
- **動作**: 重複エラーを返却
- **結果**:
  - HTTP: 409 Conflict
  - 出力: エラーコード + 既存 Caller の `callerIdentifier`
  - 発行イベント: なし
  - 永続化: なし

## 事後条件 (Postcondition)

### 主シナリオ完了時

- 新規 Caller が `Active` 状態で永続化されている (`CallerRegistered` event が EventStore に append 済み)
- `EventBus` 経由で `CallerRegistered` が発行され、`AuditLogger` が監査ログに記録 (secret は完全マスク)
- Operator には新規 `callerIdentifier` と (webhookURL 指定時のみ) `webhookSigningSecret` が返却されている
- 後続: Caller アプリケーションが SA token 経由で受付サービスを呼び出すと、`CallerReadRepository.findByServiceAccountEmail` で本 Caller が解決され、認可成功となる

### 代替シナリオ完了時

- システム状態に変化なし
- 永続化・イベント発行なし

## 出力

| フィールド名 | 論理名 | 型 | 保持数 | 備考 |
| - | - | - | - | - |
| callerIdentifier | 呼び出し元識別子 | CallerIdentifier | 1 | 新規 |
| status | 状態 | CallerStatus | 1 | `Active` 固定 |
| webhookSigningSecret | Webhook 署名 secret | WebhookSigningSecret | 0..1 | webhookURL 指定時のみ含まれる、平文返却は本 response 1 回のみ |

> 重要: `webhookSigningSecret` は本 response でのみ平文取得可能。Operator は速やかに secret store (例: 1Password / GCP Secret Manager) に保管し、Caller アプリケーションに引き渡す責務を持つ。後で取得することはできない (忘失時は `rotate-webhook-secret` UC で再発行)。

## 関連集約

| 集約 | 役割 | アクセス方法 |
| - | - | - |
| Caller | 主集約。新規生成して `Register` コマンドを発行 | `decide` + `evolve` (state=None から `CallerRegistered` を適用) |

## 関連 Repository / EventStore / Port

| 種別 | 名前 | メソッド | 用途 |
| - | - | - | - |
| EventStore | `CallerEventStore` | `appends` | `CallerRegistered` の永続化 |
| ReadRepository | `CallerReadRepository` | `findByServiceAccountEmail` | SA email 重複チェック |
| EventBus | (port) | `publishes` | ドメインイベント配信 |
| SecretGenerator | (port) | `generate` | `WebhookSigningSecret.generate` の Infrastructure 実装。CSPRNG による暗号学的乱数生成 |

## 発行ドメインイベント

### 主シナリオ

- `CallerRegistered(eventIdentifier, callerIdentifier, occurredAt, eventVersion=1, serviceAccountEmail, webhookConfiguration)`

### 代替シナリオ

新規イベントは発行されない。

### 購読する Subscriber

| Subscriber | 受信 | 処理内容 |
| - | - | - |
| AuditLogger | ✓ | 監査ログ記録 (`webhookSigningSecret` は完全マスク `***` 適用) |
| MessageEnqueuer | - | 本イベント未購読 |
| MessageRetrier | - | 本イベント未購読 |
| DispatchCounterUpdater | - | 本イベント未購読 |
| CallerWebhookNotifier | - | 本イベント未購読 (Caller 自身のライフサイクル変化は通知対象外) |
| MessageCascadeCanceller | - | 本イベント未購読 |
| SuppressionListUpdater | - | 本イベント未購読 |

## 関連仕様 (Specification)

本ユースケース範囲では Specification は使用しない。
将来 `RateLimitPolicy` / `QuotaPolicy` を Caller に追加した段階で、関連 Specification を導入する余地がある。

## 備考

- operator IAM role の付与は本 UC の前提条件であり、IAM 設定 (Terraform / gcloud) は本 UC の範囲外。詳細は ADR-001 後続の運用 ADR で確定する。
- `SecretGenerator` は ドメイン層の port として定義し、Infrastructure 層で `crypto.randomBytes(32).toString('base64url')` 相当の実装を持つ。
- `webhookSigningSecret` の永続化は Firestore 上で暗号化または KMS 経由で保管する想定 (実装詳細、別 ADR で確定)。EventStore に append される `CallerRegistered` event の `webhookSigningSecret` フィールドも同様に暗号化する。
- 本 UC では `displayName` / `rateLimitPolicy` / `allowedChannels` 等の追加フィールドは含めない (MVP 範囲外)。将来の拡張は別 ADR で扱う。
