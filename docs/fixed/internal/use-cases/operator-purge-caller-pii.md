# 呼び出し元 PII 消去ユースケース (オペレータ経路)

## 概要

通知基盤の運用者 (operator) が指定 Caller の PII (`serviceAccountEmail` / `webhook`) を強制消去するユースケース (ADR-008)。`caller.md` の Decider に定義された `PurgePii(purgeReason: PurgeReason)` コマンドを `OperatorOverride(note)` で発行し、`CallerPiiPurged` イベントを記録する。

本 UC は Caller の PII のみを対象とし、配下の SuppressionList / OptOutList のエントリ消去は対称な UC `operator-purge-suppression-entries.md` で扱う。両者を同時に実行したい場合は両 UC を順次呼び出す。

システム自動経路 (`AutomaticByRetention`、Caller アーカイブ後 36 ヶ月) は `subscribers/caller-pii-retention-purge.md` で扱う。

## Bounded Context

CallerManagement BC (`../bounded-contexts/caller-management/`)

## 主アクター

通知基盤の運用者 (operator)。
operator 専用 IAM role (例: `roles/crier.admin`) を付与された Service Account を経由して呼び出す。

## トリガー

外部 HTTP API 呼び出し (例: `POST /admin/callers/{id}/purge-pii`)。
リクエストボディに `note` (消去理由) を含める。裁判所命令 ID / 規制当局からの請求番号 / セキュリティインシデント ID 等を記述する想定。

## 入力

| フィールド名 | 論理名 | 型 | 保持数 | 備考 |
| - | - | - | - | - |
| callerIdentifier | 対象識別子 | CallerIdentifier | 1 | PII 消去対象の Caller |
| note | 消去理由 | 文字列 | 1 | 1〜500 文字。後追跡可能性のため必須。裁判所命令 ID / 請求番号 / インシデント ID 等を含める |

### 入力検証ルール

- `callerIdentifier` は ULID 形式 (`CallerIdentifier` VO の不変条件に従う)
- `note` は 1 文字以上 500 文字以下 (`PurgeReason.OperatorOverride.note` の不変条件に従う)

## 前提条件 (Precondition)

- 呼び出し元が operator IAM role (`roles/crier.admin` 等) を保持していること
- 対象 Caller が EventStore に存在し、state が `Archived` であること (`Active` / `Suspended` / `Revoked` は本 UC の対象外)

## 主シナリオ (Main Flow)

```mermaid
sequenceDiagram
    actor Operator
    participant App as Application Service
    participant Store as CallerEventStore
    participant Decider as Caller (Decider)
    participant Bus as EventBus

    Operator->>+App: purgePii(callerIdentifier, note)
    App->>App: operator IAM 検証
    App->>App: 入力検証
    App->>Store: load(callerIdentifier)
    Store-->>App: events (1..N)
    App->>Decider: evolve(events) → state
    Note over App,Decider: state = NoCaller → 404
    Note over App,Decider: state ∈ {Active, Suspended, Revoked} → 409
    Note over App,Decider: state = Archived かつ既 Purged → no-op (200 OK)
    App->>Decider: decide(PurgePii(OperatorOverride(note)), state)
    Decider-->>App: [CallerPiiPurged(OperatorOverride(note))] または [] (no-op)
    App->>Store: appends(callerIdentifier, [CallerPiiPurged], expectedVersion)
    App->>Bus: publishes([CallerPiiPurged])
    App-->>-Operator: { callerIdentifier, phase: Archived, purgedAt, purgeReason: OperatorOverride(note) }
```

### 詳細ステップ

1. **Operator** が purge-pii API を呼び出す (`callerIdentifier` + `note` を指定)
2. **Application Service** が IAM 検証で operator role を確認
   - 失敗 → 代替: **認可失敗 (operator 権限なし)**
3. **Application Service** が入力検証を実行
   - 失敗 → 代替: **検証失敗**
4. **Application Service** が `CallerEventStore.load(callerIdentifier)` で events を取得
5. **Application Service** が events を `evolve` で fold し、現在 state を復元
6. **Application Service** が `state` を判定
   - `NoCaller` → 代替: **未存在**
   - `Active` / `Suspended` / `Revoked` → 代替: **state 不適合 (Archived 必須)**
7. **Application Service** が `Caller.decide(PurgePii(purgeReason=OperatorOverride(note)), state)` を呼ぶ
8. 戻り値: `[CallerPiiPurged(purgeReason=OperatorOverride(note))]` または既 Purged 済みの場合は `[]` (no-op)
9. 戻り値が空でない場合、`CallerEventStore.appends(callerIdentifier, [CallerPiiPurged], expectedVersion=events.length)` で永続化
10. 戻り値が空でない場合、`EventBus.publishes([CallerPiiPurged])` で発行
11. **Application Service** が Operator に `{ callerIdentifier, phase: Archived, purgedAt, purgeReason: OperatorOverride(note) }` を返却 (既 Purged 済みの場合は purgedAt は前回の Purge 時刻)

## 代替シナリオ (Alternative Flow)

### 認可失敗 (operator 権限なし)

- **発生条件**: 詳細ステップ 2 で IAM 検証失敗
- **動作**: 認可エラーを返却
- **結果**:
  - HTTP: 401 Unauthorized または 403 Forbidden
  - 発行イベント: なし
  - 永続化: なし

### 検証失敗

- **発生条件**: 詳細ステップ 3 で入力検証ルール違反 (callerIdentifier 形式不正、note 範囲外)
- **動作**: 入力エラーを返却
- **結果**:
  - HTTP: 400 Bad Request
  - 発行イベント: なし
  - 永続化: なし

### 未存在

- **発生条件**: 詳細ステップ 6 で `state = NoCaller`
- **動作**: 存在しないものとして応答
- **結果**:
  - HTTP: 404 Not Found
  - 発行イベント: なし
  - 永続化: なし

### state 不適合 (Archived 必須)

- **発生条件**: 詳細ステップ 6 で `state ∈ {Active, Suspended, Revoked}`
- **動作**: state 不適合エラーを返却 (Caller がまだアーカイブされていない / システム取消されている / Revoked と Archived は別経路)
- **結果**:
  - HTTP: 409 Conflict
  - 出力: エラーコード + 現在 phase + 「PurgePii は Archived 状態の Caller のみに適用可能」のメッセージ
  - 発行イベント: なし
  - 永続化: なし

### state 不整合 (InvalidStateForCommand)

- **発生条件**: 詳細ステップ 7 で `Caller.decide` が `CallerDecideError.InvalidStateForCommand` を返却 (理論上「state 不適合」で先回り捕捉済みだが防御的に handling)
- **動作**: state 不整合エラーを返却
- **結果**:
  - HTTP: 409 Conflict
  - 発行イベント: なし
  - 永続化: なし

### 既 Purged (no-op)

- **発生条件**: 詳細ステップ 7 で `Caller.decide` が空イベント列を返却 (既に `serviceAccountEmail = <purged>` の Caller に再 Purge を要求)
- **動作**: 永続化スキップ + 200 OK 返却 (冪等性)
- **結果**:
  - HTTP: 200 OK
  - 出力: 前回 Purge の `purgedAt` および `purgeReason` (現在 state から取得)
  - 発行イベント: なし
  - 永続化: なし

### expectedVersion 競合

- **発生条件**: 詳細ステップ 9 で `CallerEventStore.appends` が `AppendError.ConcurrencyConflict` を返却
- **動作**: 競合エラーを返却
- **結果**:
  - HTTP: 409 Conflict
  - 発行イベント: なし
  - 永続化: なし

## 事後条件 (Postcondition)

### 主シナリオ完了時

- Caller の `serviceAccountEmail` が `purged@purged.iam.gserviceaccount.com` の sentinel 値に reduce、`webhook` が `Disabled` に reduce されている (`CallerPiiPurged` イベントが EventStore に append 済み)
- ReadModel `/callers/{callerIdentifier}` の対応フィールドが反映済み
- `/callerServiceAccountIndex/{normalizedServiceAccountEmail}` document が完全削除されている
- `EventBus` 経由で `CallerPiiPurged` イベントが発行され、`AuditLogger` が監査ログに記録 (`note` は平文保持)
- 配下の SuppressionList / OptOutList のエントリ消去は本 UC では行われない (operator が必要に応じて `operator-purge-suppression-entries.md` を別途呼び出す)

### 代替シナリオ完了時

- システム状態に変化なし
- 永続化・イベント発行なし

## 出力

| フィールド名 | 論理名 | 型 | 保持数 | 備考 |
| - | - | - | - | - |
| callerIdentifier | 識別子 | CallerIdentifier | 1 | |
| phase | 状態フェーズ | CallerStatePhase | 1 | 常に `Archived` (PurgePii は state 遷移を起こさない) |
| purgedAt | 消去時刻 | Instant | 1 | `CallerPiiPurged.occurredAt` (既 Purged 時は前回値) |
| purgeReason | 消去理由 | PurgeReason | 1 | 常に `OperatorOverride(note)` |

## 関連集約

| 集約 | 役割 | アクセス方法 |
| - | - | - |
| Caller | 主集約。`PurgePii(purgeReason=OperatorOverride(note))` コマンドを発行 | `decide` + `evolve` |

## 関連 Repository / EventStore / Port

| 種別 | 名前 | メソッド | 用途 |
| - | - | - | - |
| EventStore | `CallerEventStore` | `load`, `appends` | events 復元 + `CallerPiiPurged` 永続化 |
| EventBus | (port) | `publishes` | ドメインイベント配信 |

## 発行ドメインイベント

| シナリオ | 発行イベント |
| - | - |
| 主シナリオ | `CallerPiiPurged(eventIdentifier, callerIdentifier, occurredAt, eventVersion=1, purgeReason=OperatorOverride(note))` |
| 既 Purged (no-op) | なし |

### 購読する Subscriber

| Subscriber | 受信 | 処理内容 |
| - | - | - |
| AuditLogger | ✓ | 監査ログ記録 (`note` は平文保持、operator identity は別途運用ログで紐付け) |
| (その他) | - | 本イベント未購読 |

## 関連仕様 (Specification)

本ユースケース範囲では Specification は使用しない。

## 備考

- 本 UC は ADR-008 §5.1 の operator 経路の実装。`AutomaticByRetention` 経路は `subscribers/caller-pii-retention-purge.md` で扱う。
- `note` は後追跡可能性のため必須。裁判所命令 / 規制当局請求 / セキュリティインシデント等の記録を operator が記述する責任を持つ。空 / 未指定 / 範囲外はすべて 400 Bad Request。
- 配下 SuppressionList / OptOutList のエントリ消去は本 UC の責務外。両者を一括消去したい場合は別途 `operator-purge-suppression-entries.md` を呼び出す。一連の操作の atomic 性は保証されない (各 UC は独立してコミット)。
- PurgePii は冪等で、既 Purged 済みの Caller への再 Purge は no-op で 200 OK を返す。これにより operator が確認のため再実行しても安全。
- Caller 本人 / 受信者本人による PII 消去経路は本 ADR / UC では扱わない。GDPR 厳密準拠が必要となった段階で別 ADR / UC で追加する。
