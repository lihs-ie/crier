# 呼び出し元アーカイブユースケース (本人経路)

## 概要

Caller 本人が自らのアカウントを閉鎖するユースケース。`caller.md` の Decider に定義された `Archive(source: ArchiveSource)` コマンドを `RequestedByCaller` で発行し、Caller を `Archived` 終端状態に遷移させる (ADR-006)。

本 UC はアカウント閉鎖の「状態遷移」のみを担い、PII (Email / WebhookURL / WebhookSigningSecret 等) の論理削除は別 UC / ADR で扱う (Task #16 として起票予定の PII 消去フロー ADR を参照)。

オペレータ経路 (`OperatorOverride`) は `operator-archive-caller.md`、システム自動経路 (`SystemAutomatic`) は別 Subscriber/Job 仕様で扱う。

## Bounded Context

CallerManagement BC (`../bounded-contexts/caller-management/`)。Caller 本人による archive 経路。

## 主アクター

Caller 本人。
Caller が登録済みの Service Account を経由して呼び出す。本 UC では Caller 自身の SA email から `CallerIdentifier` を解決するため、別途 `callerIdentifier` をリクエストに含めない。

## トリガー

外部 HTTP API 呼び出し (例: `POST /callers/me/archive`)。
リクエストボディは閉鎖確定意思を表す確認フィールドを含む (誤操作防止)。

## 入力

| フィールド名 | 論理名 | 型 | 保持数 | 備考 |
| - | - | - | - | - |
| confirmation | 確定意思 | 文字列 | 1 | 誤操作防止のため固定文字列 (例: `ARCHIVE_MY_ACCOUNT`) との完全一致を要求する |

> 注: `callerIdentifier` は入力に含めない。Application Service が認証された Service Account email から `CallerReadRepository` を介して逆引きで解決する (Caller 本人が他 Caller のアーカイブを実行できないようにするため)。

### 入力検証ルール

- `confirmation` は固定文字列 `ARCHIVE_MY_ACCOUNT` と完全一致 (リテラル文字列、ローカライズしない)
- 不一致時は本 UC を起動せず 400 Bad Request で拒否

## 前提条件 (Precondition)

- 呼び出し元が認証された Service Account を保有していること
- 認証された SA email が `/callerServiceAccountIndex/{normalizedServiceAccountEmail}` に登録されていること
- 当該 Caller の現在 state が `Active` または `Suspended` であること

## 主シナリオ (Main Flow)

```mermaid
sequenceDiagram
    actor Caller as Caller (本人)
    participant App as Application Service
    participant Index as /callerServiceAccountIndex
    participant Store as CallerEventStore
    participant Decider as Caller (Decider)
    participant Bus as EventBus

    Caller->>+App: archive(confirmation)
    App->>App: SA 認証検証
    App->>App: confirmation = "ARCHIVE_MY_ACCOUNT" 検証
    App->>Index: lookup(normalizedServiceAccountEmail)
    Index-->>App: callerIdentifier
    App->>Store: load(callerIdentifier)
    Store-->>App: events (1..N)
    App->>Decider: evolve(events) → state
    Note over App,Decider: state = NoCaller → 404
    Note over App,Decider: state = Revoked / Archived → 409
    App->>Decider: decide(Archive(RequestedByCaller), state)
    Decider-->>App: [CallerArchived(RequestedByCaller)]
    App->>Store: appends(callerIdentifier, [CallerArchived], expectedVersion)
    App->>Bus: publishes([CallerArchived])
    App-->>-Caller: { callerIdentifier, phase: Archived, archivedAt }
```

### 詳細ステップ

1. **Caller** が archive API を呼び出す (`confirmation` を指定)
2. **Application Service** が認証された SA email を取得
   - 認証失敗 → 代替: **認証失敗**
3. **Application Service** が `confirmation = "ARCHIVE_MY_ACCOUNT"` を検証
   - 不一致 → 代替: **確認文字列不一致**
4. **Application Service** が `/callerServiceAccountIndex/{normalizedServiceAccountEmail}` を lookup し `callerIdentifier` を取得
   - 該当なし → 代替: **未登録 SA**
5. **Application Service** が `CallerEventStore.load(callerIdentifier)` で events を取得
6. **Application Service** が events を `evolve` で fold し、現在 state を復元
7. **Application Service** が `state` を判定
   - `NoCaller` → 代替: **未存在** (理論上 SA index に存在するため発生しないが防御的に handling)
   - `Revoked` / `Archived` → 代替: **既終端**
8. **Application Service** が `Caller.decide(Archive(source=RequestedByCaller), state)` を呼ぶ
9. 戻り値: `[CallerArchived(source=RequestedByCaller)]`
10. **Application Service** が `CallerEventStore.appends(callerIdentifier, [CallerArchived], expectedVersion=events.length)` で永続化
11. **Application Service** が `EventBus.publishes([CallerArchived])` で発行
12. **Application Service** が Caller に `{ callerIdentifier, phase: Archived, archivedAt }` を返却

## 代替シナリオ (Alternative Flow)

### 認証失敗

- **発生条件**: 詳細ステップ 2 で SA 認証失敗 (有効な SA email が解決できない)
- **動作**: 認証エラーを返却
- **結果**:
  - HTTP: 401 Unauthorized
  - 発行イベント: なし
  - 永続化: なし

### 確認文字列不一致

- **発生条件**: 詳細ステップ 3 で `confirmation` が固定文字列と不一致
- **動作**: 入力エラーを返却
- **結果**:
  - HTTP: 400 Bad Request
  - 出力: エラーコード + 期待される文字列
  - 発行イベント: なし
  - 永続化: なし

### 未登録 SA

- **発生条件**: 詳細ステップ 4 で SA email が `/callerServiceAccountIndex` に該当なし (Caller として登録されていない SA)
- **動作**: 認可エラーを返却
- **結果**:
  - HTTP: 403 Forbidden
  - 発行イベント: なし
  - 永続化: なし

### 未存在

- **発生条件**: 詳細ステップ 7 で `state = NoCaller` (SA index に存在するが events が空という整合性違反)
- **動作**: サーバ内部エラーとして扱う (運用上の不整合)
- **結果**:
  - HTTP: 500 Internal Server Error
  - 発行イベント: なし
  - 永続化: なし
  - operator アラート (重要度: 中、SA index と EventStore の整合性違反)

### 既終端

- **発生条件**: 詳細ステップ 7 で `state = Revoked` または `state = Archived`
- **動作**: 既終端エラーを返却
- **結果**:
  - HTTP: 409 Conflict
  - 出力: エラーコード + 現在 phase
  - 発行イベント: なし
  - 永続化: なし

### state 不整合 (InvalidStateForCommand)

- **発生条件**: 詳細ステップ 8 で `Caller.decide` が `CallerDecideError.InvalidStateForCommand` を返却 (理論上「既終端」で先回り捕捉済みだが防御的に handling)
- **動作**: state 不整合エラーを返却
- **結果**:
  - HTTP: 409 Conflict
  - 出力: エラーコード + 現在 phase + 要求コマンド名 (`Archive`)
  - 発行イベント: なし
  - 永続化: なし

### expectedVersion 競合

- **発生条件**: 詳細ステップ 10 で `CallerEventStore.appends` が `AppendError.ConcurrencyConflict` を返却 (並列で `Suspend` / `Revoke` / `ConfigureWebhook` 等の他コマンドが同時実行)
- **動作**: 競合エラーを返却
- **結果**:
  - HTTP: 409 Conflict
  - 出力: エラーコード (Caller は再試行可能)
  - 発行イベント: なし
  - 永続化: なし

## 事後条件 (Postcondition)

### 主シナリオ完了時

- Caller の state が `Archived` に遷移し永続化されている (`CallerArchived(source=RequestedByCaller)` イベントが EventStore に append 済み)
- `EventBus` 経由で `CallerArchived` イベントが発行され、以下の Subscriber が処理する:
  - `SuppressionListArchiver` が当該 Caller の Active な SuppressionList 集約に `ArchiveList` コマンドを発行 (ADR-005 §9 / `subscribers/suppression-list-archive.md`)
  - `OptOutListArchiver` が当該 Caller の Active な OptOutList 集約に `ArchiveList` コマンドを発行 (ADR-005 §9 / `subscribers/opt-out-list-archive.md`)
  - `AuditLogger` が監査ログに記録
- Caller のレスポンスとして `{ callerIdentifier, phase: Archived, archivedAt }` が返却されている
- 以降、当該 Caller の SA から send-message / register-caller 等の API は `Archived` 終端により拒否される

### 代替シナリオ完了時

- システム状態に変化なし
- 永続化・イベント発行なし

## 出力

| フィールド名 | 論理名 | 型 | 保持数 | 備考 |
| - | - | - | - | - |
| callerIdentifier | 識別子 | CallerIdentifier | 1 | |
| phase | 状態フェーズ | CallerStatePhase | 1 | 常に `Archived` |
| archivedAt | 閉鎖時刻 | Instant | 1 | `CallerArchived.occurredAt` |

> 注: PII の論理削除確認は本 UC の出力に含めない。PII 削除は別 UC / ADR で個別に確認応答する。本 UC のレスポンスは「状態遷移完了」のみを通知する。

## 関連集約

| 集約 | 役割 | アクセス方法 |
| - | - | - |
| Caller | 主集約。`Archive(source=RequestedByCaller)` コマンドを発行 | `decide` + `evolve` (events を load して state 復元 → コマンド適用) |

## 関連 Repository / EventStore / Port

| 種別 | 名前 | メソッド | 用途 |
| - | - | - | - |
| ReadRepository | `CallerReadRepository` | (SA email → callerIdentifier 解決) | `/callerServiceAccountIndex` を介した SA email から callerIdentifier の逆引き |
| EventStore | `CallerEventStore` | `load`, `appends` | events 復元 + `CallerArchived` 永続化 |
| EventBus | (port) | `publishes` | ドメインイベント配信 |

## 発行ドメインイベント

| シナリオ | 発行イベント |
| - | - |
| 主シナリオ | `CallerArchived(eventIdentifier, callerIdentifier, occurredAt, eventVersion=1, source=RequestedByCaller)` |

### 購読する Subscriber

| Subscriber | 受信 | 処理内容 |
| - | - | - |
| AuditLogger | ✓ | 監査ログ記録 (`source` の variant 名と payload を保存、PII は対象外のためマスク不要) |
| SuppressionListArchiver | ✓ | 当該 Caller の Active な SuppressionList 集約に `ArchiveList` コマンドを連鎖 (ADR-005 §9) |
| OptOutListArchiver | ✓ | 当該 Caller の Active な OptOutList 集約に `ArchiveList` コマンドを連鎖 (ADR-005 §9) |
| MessageEnqueuer | - | 本イベント未購読 |
| MessageRetrier | - | 本イベント未購読 |
| DispatchCounterUpdater | - | 本イベント未購読 |
| CallerWebhookNotifier | - | 本イベント未購読 (Caller 自身のライフサイクル変化は Webhook 通知対象外) |
| MessageCascadeCanceller | - | 本イベント未購読 |
| SuppressionListUpdater | - | 本イベント未購読 |

## 関連仕様 (Specification)

本ユースケース範囲では Specification は使用しない (state 遷移可否は `Caller.decide` の事前条件で完結)。

## 備考

- 本 UC は ADR-006 §8 の 3 トリガ経路のうち `RequestedByCaller` 経路の実装。残り 2 経路 (`OperatorOverride` / `SystemAutomatic`) は別 UC / Subscriber で扱う。
- 確認文字列 `ARCHIVE_MY_ACCOUNT` は誤操作防止用のフィクスチャでありローカライズしない。Caller アプリケーション側で UI ローカライズしてユーザに提示し、確定時にこの固定リテラルをサーバへ送信する想定。
- アーカイブは不可逆 (ADR-006 §1)。誤って Archive した場合の救済策は無く、新規 Caller を `register-caller` で再登録するのみ。`serviceAccountEmail` は `Archived` 後も `callerServiceAccountIndex` に残るため、同一 SA email での再登録は不可 (新規 SA email を別途発行することで再加入する)。
- PII の論理削除を伴う「データ消去請求」相当の処理は本 UC では行わない。Task #16 として起票予定の PII 消去フロー ADR で確定する Tombstone Event スキーマに従い、別 UC で受け付ける。
- 並列に `Suspend` / `Revoke` 等が走った場合は `expectedVersion` 競合で先勝ち。`Archive` と `Revoke` のどちらが先にコミットするかはタイミング依存だが、いずれも終端状態への遷移であり、後勝ちのコマンドは `InvalidStateForCommand` で reject される。
