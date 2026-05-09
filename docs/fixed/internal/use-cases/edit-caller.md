# 呼び出し元編集ユースケース

## 概要

通知基盤の運用者 (operator) が既存 Caller のライフサイクル変更や Webhook 設定変更を行うユースケース。
caller.md の Decider に定義された 6 コマンド (Suspend / Resume / Revoke / ConfigureWebhook / ClearWebhook / RotateWebhookSecret) をサブシナリオとして包含する。
`Register` は `register-caller.md` で別途扱う。

`ConfigureWebhook` および `RotateWebhookSecret` 時の `webhookSigningSecret` はサーバ側で生成し、レスポンスで 1 度だけ平文返却する (再表示・再取得は不可、忘失時は `RotateWebhookSecret` で再発行)。

## Bounded Context

CallerManagement BC (`../bounded-contexts/caller-management/`)

## 主アクター

通知基盤の運用者 (operator)。
operator 専用 IAM role (例: `roles/crier.admin`) を付与された Service Account を経由して呼び出す。

## トリガー

外部 HTTP API 呼び出し (例: `POST /admin/callers/{id}/edit`)。
リクエストボディに編集コマンドの variant を含める。

## 入力

| フィールド名 | 論理名 | 型 | 保持数 | 備考 |
| - | - | - | - | - |
| callerIdentifier | 対象識別子 | CallerIdentifier | 1 | 編集対象の Caller |
| command | 編集コマンド | EditCallerCommand | 1 | 下記 variant のいずれか |

### EditCallerCommand

以下のいずれかを取る:

| variant | 引数 | 対応する CallerCommand | 備考 |
| - | - | - | - |
| SuspendCommand | reason: 文字列 (0..1) | `Suspend(reason)` | reason 指定時は 1〜500 文字 |
| ResumeCommand | - | `Resume` | |
| RevokeCommand | - | `Revoke` | |
| ConfigureWebhookCommand | url: WebhookURL | `ConfigureWebhook(WebhookConfiguration { url, signingSecret })` | `signingSecret` はサーバ生成 |
| ClearWebhookCommand | - | `ClearWebhook` | |
| RotateWebhookSecretCommand | - | `RotateWebhookSecret(newSecret)` | `newSecret` はサーバ生成 |

### 入力検証ルール

- `callerIdentifier` は ULID 形式 (`CallerIdentifier` VO の不変条件に従う)
- `SuspendCommand.reason` (指定時) は 1〜500 文字
- `ConfigureWebhookCommand.url` は `WebhookURL` VO の不変条件に従う (HTTPS のみ、FQDN ホスト、2048 文字以下)

## 前提条件 (Precondition)

- 呼び出し元が operator IAM role (`roles/crier.admin` 等) を保持していること
- 対象 Caller が EventStore に存在し、state が `NoCaller` 以外

## 主シナリオ (Main Flow)

### 共通の前段

すべてのサブシナリオに先行する共通処理:

```mermaid
sequenceDiagram
    actor Operator
    participant App as Application Service
    participant Store as CallerEventStore
    participant Caller as Caller (Decider)

    Operator->>+App: edit(callerIdentifier, command)
    App->>App: operator IAM 検証
    App->>App: 入力検証
    App->>Store: load(callerIdentifier)
    Store-->>App: events (0..N)
    App->>Caller: evolve(events) → state
    Note over App,Caller: state = NoCaller → 404 Not Found
    Note over App,Caller: command の variant に応じてサブシナリオへ分岐
```

#### 共通ステップ

1. **Operator** が edit API を呼び出す (callerIdentifier + command を指定)
2. **Application Service** が IAM 検証で operator role を確認
   - 失敗 → 代替: **認可失敗 (operator 権限なし)**
3. **Application Service** が入力検証を実行
   - 失敗 → 代替: **検証失敗**
4. **Application Service** が `CallerEventStore.load(callerIdentifier)` で events を取得
5. **Application Service** が events を `evolve` で fold し、現在 state を復元
6. **Application Service** が `state` を判定
   - `NoCaller` → 代替: **未存在**
7. **Application Service** が `command` の variant に応じて該当サブシナリオへ分岐 (下記)

各サブシナリオは「サブ前段」(コマンド固有の前処理) → `decide` 呼び出し → `EventStore.appends` + `EventBus.publishes` → レスポンス返却の流れ。

### Suspend サブシナリオ

`SuspendCommand(reason)` を受領。Active な Caller を一時停止する。

#### サブステップ

1. **Application Service** が `Caller.decide(Suspend(reason), state)` を呼ぶ
   - state が Active 以外 → 代替: **state 不整合**
2. 戻り値: `[CallerSuspended(reason)]`
3. **Application Service** が `CallerEventStore.appends(callerIdentifier, [CallerSuspended], expectedVersion=events.length)` で永続化
4. **Application Service** が `EventBus.publishes([CallerSuspended])` で発行
5. **Application Service** が Operator に `{ callerIdentifier, phase: Suspended }` を返却

### Resume サブシナリオ

`ResumeCommand` を受領。Suspended な Caller を Active に戻す。

#### サブステップ

1. **Application Service** が `Caller.decide(Resume, state)` を呼ぶ
   - state が Suspended 以外 → 代替: **state 不整合**
2. 戻り値: `[CallerResumed]`
3. EventStore.appends + EventBus.publishes
4. Operator に `{ callerIdentifier, phase: Active }` を返却

### Revoke サブシナリオ

`RevokeCommand` を受領。Caller を永久取消する。

#### サブステップ

1. **Application Service** が `Caller.decide(Revoke, state)` を呼ぶ
   - state が Active / Suspended 以外 (= 既に Revoked) → 代替: **state 不整合**
2. 戻り値: `[CallerRevoked]`
3. EventStore.appends + EventBus.publishes
4. Operator に `{ callerIdentifier, phase: Revoked }` を返却

### ConfigureWebhook サブシナリオ

`ConfigureWebhookCommand(url)` を受領。Active な Caller の Webhook 設定を新規追加または上書きする。

#### サブステップ

1. **Application Service** が state を判定
   - Active 以外 → 代替: **state 不整合**
2. **Application Service** が `WebhookSigningSecret.generate()` で 32 byte の暗号学的乱数を base64url 表現で生成
3. **Application Service** が `WebhookConfiguration.from(url, signingSecret)` で複合 VO を構築
4. **Application Service** が `Caller.decide(ConfigureWebhook(configuration), state)` を呼ぶ
5. 戻り値: `[CallerWebhookConfigured(configuration)]`
6. EventStore.appends + EventBus.publishes
7. Operator に `{ callerIdentifier, phase: Active, webhookSigningSecret }` を返却 (signingSecret は本レスポンス 1 回限りの平文返却)

### ClearWebhook サブシナリオ

`ClearWebhookCommand` を受領。Active な Caller の Webhook 設定を解除する。

#### サブステップ

1. **Application Service** が `Caller.decide(ClearWebhook, state)` を呼ぶ
   - state が Active 以外 → 代替: **state 不整合**
   - state が Active かつ webhook = Disabled → 代替: **Webhook 未設定**
2. 戻り値: `[CallerWebhookCleared]`
3. EventStore.appends + EventBus.publishes
4. Operator に `{ callerIdentifier, phase: Active }` を返却

### RotateWebhookSecret サブシナリオ

`RotateWebhookSecretCommand` を受領。Active な Caller の Webhook 署名 secret のみを差し替える (URL は維持)。

#### サブステップ

1. **Application Service** が state を判定
   - Active 以外 → 代替: **state 不整合**
   - Active かつ webhook = Disabled → 代替: **Webhook 未設定**
2. **Application Service** が `WebhookSigningSecret.generate()` で新 secret を生成
3. **Application Service** が `Caller.decide(RotateWebhookSecret(newSecret), state)` を呼ぶ
4. 戻り値: `[CallerWebhookSecretRotated(newSecret)]`
5. EventStore.appends + EventBus.publishes
6. Operator に `{ callerIdentifier, phase: Active, webhookSigningSecret: newSecret }` を返却 (本レスポンス 1 回限りの平文返却)

## 代替シナリオ (Alternative Flow)

### 認可失敗 (operator 権限なし)

- **発生条件**: 共通ステップ 2 で IAM 検証失敗
- **動作**: 認可エラーを返却
- **結果**:
  - HTTP: 401 Unauthorized または 403 Forbidden
  - 発行イベント: なし
  - 永続化: なし

### 検証失敗

- **発生条件**: 共通ステップ 3 で入力検証ルール違反 (callerIdentifier 形式不正、Suspend.reason 範囲外、ConfigureWebhook.url 形式不正等)
- **動作**: 入力エラーを返却
- **結果**:
  - HTTP: 400 Bad Request
  - 出力: エラーコード + 違反フィールド一覧
  - 発行イベント: なし
  - 永続化: なし

### 未存在

- **発生条件**: 共通ステップ 6 で `state = NoCaller` (該当 Caller の events が EventStore に存在しない)
- **動作**: 存在しないものとして応答
- **結果**:
  - HTTP: 404 Not Found
  - 発行イベント: なし
  - 永続化: なし

### state 不整合 (InvalidStateForCommand)

- **発生条件**: いずれかのサブシナリオで `Caller.decide` が `CallerDecideError.InvalidStateForCommand` を返却 (現在の state phase でこのコマンドは適用不能)
- **動作**: state 不整合エラーを返却
- **結果**:
  - HTTP: 409 Conflict
  - 出力: エラーコード + 現在 phase + 要求コマンド名
  - 発行イベント: なし
  - 永続化: なし

### Webhook 未設定 (WebhookNotConfigured)

- **発生条件**: ClearWebhook / RotateWebhookSecret サブシナリオで Active かつ webhook = Disabled (`Caller.decide` が `CallerDecideError.WebhookNotConfigured` を返却)
- **動作**: Webhook 未設定エラーを返却
- **結果**:
  - HTTP: 409 Conflict
  - 出力: エラーコード
  - 発行イベント: なし
  - 永続化: なし

### expectedVersion 競合

- **発生条件**: いずれかのサブシナリオで `CallerEventStore.appends` が `AppendError.ConcurrencyConflict` を返却 (他の operator が同時編集中)
- **動作**: 競合エラーを返却
- **結果**:
  - HTTP: 409 Conflict
  - 出力: エラーコード (operator は再取得 → 再編集を試みる)
  - 発行イベント: なし
  - 永続化: なし

## 事後条件 (Postcondition)

### 主シナリオ完了時 (全サブシナリオ共通)

- Caller が編集後の state に遷移し永続化されている (該当 CallerEvent が EventStore に append 済み)
- `EventBus` 経由で該当 event が発行され、`AuditLogger` が監査ログに記録 (`signingSecret` は完全マスク)
- Operator にはサブシナリオ別のレスポンスが返却されている

### サブシナリオ別の追加事後条件

| サブシナリオ | 事後条件 |
| - | - |
| Suspend | Caller の state が `Suspended` に遷移、`suspension` フィールド設定 |
| Resume | Caller の state が `Active` に遷移、`suspension` フィールド解除 |
| Revoke | Caller の state が `Revoked` に遷移、`revocation` フィールド設定 (終端) |
| ConfigureWebhook | Caller の `webhook = Enabled(configuration)` に更新、レスポンスに新規 `webhookSigningSecret` を 1 回平文返却 |
| ClearWebhook | Caller の `webhook = Disabled` に更新 |
| RotateWebhookSecret | Caller の `webhook.signingSecret` のみ差し替え、レスポンスに新規 secret を 1 回平文返却 |

### 代替シナリオ完了時

- システム状態に変化なし
- 永続化・イベント発行なし

## 出力

| フィールド名 | 論理名 | 型 | 保持数 | 備考 |
| - | - | - | - | - |
| callerIdentifier | 識別子 | CallerIdentifier | 1 | |
| phase | 状態フェーズ | CallerStatePhase | 1 | 編集後の state phase |
| webhookSigningSecret | Webhook 署名 secret | WebhookSigningSecret | 0..1 | ConfigureWebhook / RotateWebhookSecret サブシナリオ時のみ含まれる、平文返却は本レスポンス 1 回のみ |

> 重要: `webhookSigningSecret` は ConfigureWebhook / RotateWebhookSecret のレスポンスでのみ平文取得可能。Operator は速やかに secret store (例: 1Password / GCP Secret Manager) に保管し、Caller アプリケーションに引き渡す責務を持つ。後で取得することはできない (忘失時は再度 `RotateWebhookSecret` を実行)。

## 関連集約

| 集約 | 役割 | アクセス方法 |
| - | - | - |
| Caller | 主集約。コマンド variant に応じた CallerCommand を発行 | `decide` + `evolve` (events を load して state 復元 → コマンド適用) |

## 関連 Repository / EventStore / Port

| 種別 | 名前 | メソッド | 用途 |
| - | - | - | - |
| EventStore | `CallerEventStore` | `load`, `appends` | events 復元 + 編集後 event の永続化 |
| EventBus | (port) | `publishes` | ドメインイベント配信 |
| SecretGenerator | (port) | `generate` | `WebhookSigningSecret.generate` の実装。CSPRNG による暗号学的乱数生成 (ConfigureWebhook / RotateWebhookSecret サブシナリオで使用) |

## 発行ドメインイベント

| サブシナリオ | 発行イベント |
| - | - |
| Suspend | `CallerSuspended(eventIdentifier, callerIdentifier, occurredAt, eventVersion=1, reason)` |
| Resume | `CallerResumed(eventIdentifier, callerIdentifier, occurredAt, eventVersion=1)` |
| Revoke | `CallerRevoked(eventIdentifier, callerIdentifier, occurredAt, eventVersion=1)` |
| ConfigureWebhook | `CallerWebhookConfigured(eventIdentifier, callerIdentifier, occurredAt, eventVersion=1, configuration)` |
| ClearWebhook | `CallerWebhookCleared(eventIdentifier, callerIdentifier, occurredAt, eventVersion=1)` |
| RotateWebhookSecret | `CallerWebhookSecretRotated(eventIdentifier, callerIdentifier, occurredAt, eventVersion=1, newSecret)` |

### 購読する Subscriber

| Subscriber | 受信 | 処理内容 |
| - | - | - |
| AuditLogger | ✓ (全イベント) | 監査ログ記録 (`configuration.signingSecret` および `newSecret` は `WebhookSigningSecret.masked()` で完全マスク `***` 適用) |
| MessageEnqueuer | - | 本イベント未購読 |
| MessageRetrier | - | 本イベント未購読 |
| DispatchCounterUpdater | - | 本イベント未購読 |
| CallerWebhookNotifier | - | 本イベント未購読 (Caller 自身のライフサイクル変化は Webhook 通知対象外) |
| MessageCascadeCanceller | - | 本イベント未購読 |
| SuppressionListUpdater | - | 本イベント未購読 |

## 関連仕様 (Specification)

本ユースケース範囲では Specification は使用しない (state 遷移可否は `Caller.decide` の事前条件で完結)。

## 備考

- 本 UC は単一 endpoint で 6 コマンドを variant 受領する設計。リクエストボディの discriminator (例: `command.type`) で variant を判定する想定
- 個別の管理画面操作 (例: 「停止」ボタン押下) は本 UC の特定 variant 1 つを呼び出す形になる
- `WebhookSigningSecret` の永続化は EventStore 上で暗号化または KMS 経由で保管する想定 (実装詳細、別 ADR で確定)
- 取消 (Revoke) は終端遷移であり、復帰させたい場合は新規 Caller を `register-caller` で再登録する必要がある
- operator IAM role の付与方針は ADR-001 後続の運用 ADR で確定する
