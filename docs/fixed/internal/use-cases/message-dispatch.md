# 送信依頼ユースケース

## 概要

呼び出し元アプリケーションが crier に通知メッセージの送信を依頼するユースケース。
1 件以上の宛先に対する依頼を 1 つの送信指示 (MessageDispatch) として受領し、識別子を返却する。
冪等性キーにより、同一依頼の重複送信を排除する。

## Bounded Context

Dispatch BC (`../bounded-contexts/dispatch/`)。caller-dispatch-api の POST /dispatches。

## 主アクター

外部 Caller アプリケーション (`CallerIdentifier` で識別される)。
crier を利用するすべてのアプリケーション (個人開発のサービス群) が該当する。

## トリガー

外部 HTTP API 呼び出し (例: `POST /dispatches`)。
具体的な API スキーマは ADR で別途定義する (本ドキュメント範囲外)。

## 入力

| フィールド名 | 論理名 | 型 | 保持数 | 備考 |
| - | - | - | - | - |
| caller | 呼び出し元 | CallerIdentifier | 1 | 認証情報から導出される |
| idempotencyKey | 冪等性キー | IdempotencyKey | 1 | Caller が指定 |
| priority | 優先度 | DispatchPriority | 0..1 | Caller が指定。省略時は `Normal` |
| intendedAddresses | 宛先 | Address | 1..N | チャネル別 variant のいずれか |
| sender | 送り主 | Sender | 1 | 全 Message に展開時複製される |
| template | テンプレート | TemplateIdentifier | 0..1 | テンプレート利用時 |
| variableValues | 変数値 | TemplateVariableValue | 0..N | template 指定時のみ |
| content | コンテンツ | Content | 0..1 | template 未指定時に直接コンテンツを指定 |
| schedule | スケジュール | Schedule | 0..1 | 予約配信時のみ |

### 入力検証ルール

- `intendedAddresses` は 1 件以上必須
- `intendedAddresses` 全件・`sender`・`content` (指定時) の **チャネル種別が一致** すること
- `template` と `content` は **どちらか片方のみ指定** (両方指定または両方欠落は不可)
- `template` 指定時は `variableValues` で `Template.requiredVariables()` を全件充足
- `idempotencyKey` の形式は `IdempotencyKey` VO の不変条件に従う (1〜255 文字、ASCII 印字可能文字)
- `priority` (指定時) は `DispatchPriority` の列挙子 (`High` / `Normal` / `Low`) のいずれかであること
- `schedule.scheduledAt` (指定時) は現在時刻以降

## 前提条件 (Precondition)

- Caller が登録済みかつ Active 状態
- 認証情報が有効 (期限内、署名検証済み)
- `template` 指定時、対象 Template が `TemplateStatus.Active` 状態

## 主シナリオ (Main Flow)

### シーケンス図

```mermaid
sequenceDiagram
    actor Caller
    participant App as Application Service
    participant CallerRepo as CallerReadRepository
    participant TemplateRepo as TemplateReadRepository
    participant DispatchRepo as MessageDispatchReadRepository
    participant Dispatch as MessageDispatch (Decider)
    participant Store as MessageDispatchEventStore
    participant Bus as EventBus

    Caller->>+App: 送信依頼 (input)
    App->>CallerRepo: find(caller)
    CallerRepo-->>App: Caller (Active)
    App->>App: 入力検証
    opt template 指定時
        App->>TemplateRepo: find(template)
        TemplateRepo-->>App: Template (Active)
    end
    App->>DispatchRepo: findByRequestIdentity(requestIdentity)
    DispatchRepo-->>App: None (重複なし)
    App->>Dispatch: decide(Receive(...), state=None)
    Dispatch-->>App: [MessageDispatchReceived]
    App->>Store: appends(identifier, events, expectedVersion=0)
    App->>Bus: publishes(events)
    App-->>-Caller: { dispatchIdentifier, status: Received, isDuplicate: false }
```

### 詳細ステップ

1. **Caller** が送信依頼 API を呼び出す
2. **Application Service** が `CallerReadRepository.find(caller)` を実行し Caller が Active であることを確認
   - 失敗 → 代替: **認可失敗**
3. **Application Service** が入力フィールドを検証
   - 入力検証ルールを全件チェック
   - 失敗 → 代替: **検証失敗**
4. **Application Service** が `template` 指定時 `TemplateReadRepository.find(template)` で対象 Template を取得
   - `status` が `Active` でない場合 → 代替: **テンプレート未公開**
   - 取得した Template に対し `validateBindings(variableValues)` を実行 → 失敗時は代替: **検証失敗**
5. **Application Service** が `RequestIdentity = (caller, idempotencyKey)` を構築し、`MessageDispatchReadRepository.findByRequestIdentity(requestIdentity)` で重複チェック
   - 既存あり → 代替: **重複リクエスト**
6. **Application Service** が新規 `MessageDispatchIdentifier.generate()` で識別子を生成し、`priority` 未指定時は `DispatchPriority.default()` で補完したうえで、`MessageDispatch.decide(Receive(requestIdentity, priority, intendedAddresses, sender, template, variableValues, content, schedule), state=None)` を呼ぶ
   - 戻り値: `[MessageDispatchReceived(...)]` (1 イベント)
7. **Application Service** が `MessageDispatchEventStore.appends(dispatchIdentifier, events, expectedVersion=0)` で永続化 (Pure Event Sourcing)
8. **Application Service** が `EventBus.publishes(events)` でイベントを発行
   - 購読対象 Subscriber: `AuditLogger` のみ (subscribers.md 参照)
9. **Application Service** が Caller に `{ dispatchIdentifier, status: Received, isDuplicate: false }` を返却

## 代替シナリオ (Alternative Flow)

### 重複リクエスト

- **発生条件**: ステップ 5 で `MessageDispatchReadRepository.findByRequestIdentity` が既存の MessageDispatch を返した場合
- **動作**: 新規 MessageDispatch は生成せず、既存集約の `identifier` と現在 `status` を返却
- **結果**:
  - HTTP: 200 OK (リクエストは受領済みとして冪等に応答)
  - 出力: `{ dispatchIdentifier: 既存, status: 既存の status, isDuplicate: true }`
  - 発行イベント: なし
  - 永続化: 既存 MessageDispatch に変更なし

### 検証失敗

- **発生条件**: ステップ 3 で入力検証ルール違反 (intendedAddresses 空、チャネル種別不一致、variableValues 不足、template と content の同時指定/同時欠落 等)、もしくはステップ 4 で `Template.validateBindings` が ValidationError を返した場合
- **動作**: 入力エラー詳細を返却し、以降の処理を中止
- **結果**:
  - HTTP: 400 Bad Request
  - 出力: エラーコード + 違反フィールド一覧
  - 発行イベント: なし
  - 永続化: なし

### 認可失敗

- **発生条件**: ステップ 2 で Caller が未登録、または `CallerStatus` が `Active` 以外 (Suspended / Revoked 等)
- **動作**: 認可エラーを返却し、以降の処理を中止
- **結果**:
  - HTTP: 401 Unauthorized (認証情報無効) または 403 Forbidden (アカウント停止)
  - 出力: エラーコード
  - 発行イベント: なし
  - 永続化: なし

### テンプレート未公開

- **発生条件**: ステップ 4 で `template` が指定されているが、対象 Template の `status` が `Active` でない (Draft / Archived)
- **動作**: テンプレート使用不可エラーを返却
- **結果**:
  - HTTP: 409 Conflict (もしくは 422 Unprocessable Entity)
  - 出力: エラーコード + 対象 `templateIdentifier`
  - 発行イベント: なし
  - 永続化: なし

## 事後条件 (Postcondition)

### 主シナリオ完了時

- 新規 `MessageDispatch` が `Received` 状態で永続化されている (events.md `MessageDispatchReceived` イベント 1 件が EventStore に append 済み)
- `EventBus` 経由で `MessageDispatchReceived` が発行され、`AuditLogger` が監査ログに記録している
- 後続の検証ユースケース・展開ユースケース (本ドキュメント範囲外) が非同期で起動可能な状態
- Caller には新規 `MessageDispatchIdentifier` が返却されている

### 代替シナリオ (重複) 完了時

- 既存 MessageDispatch の状態に変更なし
- Caller には既存 `MessageDispatchIdentifier` と現在 `status` が返却されている

### 代替シナリオ (検証失敗 / 認可失敗 / テンプレート未公開) 完了時

- システム状態に変化なし
- 永続化・イベント発行なし

## 出力

| フィールド名 | 論理名 | 型 | 保持数 | 備考 |
| - | - | - | - | - |
| dispatchIdentifier | 送信指示識別子 | MessageDispatchIdentifier | 1 | 新規 (主シナリオ) または既存 (重複時) |
| status | 状態 | DispatchStatus | 1 | 主シナリオ時 = `Received`、重複時 = 既存の status |
| isDuplicate | 重複フラグ | 真偽値 | 1 | 重複検出時 true、新規時 false |

## 関連集約

| 集約 | 役割 | アクセス方法 |
| - | - | - |
| MessageDispatch | 主集約。新規生成して `Receive` コマンドを発行 | `decide` + `evolve` (state=None から `MessageDispatchReceived` を適用) |
| Template | 参照のみ (status 確認・`validateBindings` 実行) | `TemplateReadRepository.find` |
| Caller | 認可参照 (Active 状態確認) | `CallerReadRepository.find` |

> 注: `Caller` 集約は未定義 (`CallerIdentifier` のみ定義済み)。本ユースケースは Caller 集約導入を前提とし、別途定義予定。

## 関連 Repository / EventStore

| 種別 | 名前 | メソッド | 用途 |
| - | - | - | - |
| EventStore | `MessageDispatchEventStore` | `appends` | `MessageDispatchReceived` の永続化 |
| ReadRepository | `MessageDispatchReadRepository` | `findByRequestIdentity` | 冪等性チェック |
| ReadRepository | `TemplateReadRepository` | `find` | テンプレート取得 (status / 変数定義参照) |
| ReadRepository | `CallerReadRepository` | `find` | 認可参照 |
| EventBus | (port) | `publishes` | ドメインイベント配信 |

## 発行ドメインイベント

### 主シナリオ

- `MessageDispatchReceived(eventIdentifier, dispatchIdentifier, occurredAt, eventVersion=1, requestIdentity, priority, intendedAddresses, sender, template, variableValues, content, schedule)`

### 代替シナリオ

新規イベントは発行されない (重複は既存 MessageDispatch を返すのみ、エラー系は副作用なし)。

### 購読する Subscriber

| Subscriber | 受信 | 処理内容 |
| - | - | - |
| AuditLogger | ✓ | 監査ログに記録 (PII マスキング適用) |
| DispatchCounterUpdater | - | 本イベント未購読 (Message 由来イベントが対象) |
| CallerWebhookNotifier | - | 本イベント未購読 (`MessageDispatchExpanded` 以降が対象) |
| SuppressionListUpdater | - | 本イベント未購読 |

## 関連仕様 (Specification)

本ユースケース範囲では Specification は使用しない (入力検証は「入力検証ルール」と各 VO の不変条件で完結)。

> 関連: 後続の展開ユースケース (本ドキュメント範囲外) では `DispatchReadyToExpandSpec` が評価される予定。
