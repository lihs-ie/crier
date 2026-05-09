# 呼び出し元アーカイブユースケース (オペレータ経路)

## 概要

通知基盤の運用者 (operator) が指定 Caller を強制的にアーカイブするユースケース。`caller.md` の Decider に定義された `Archive(source: ArchiveSource)` コマンドを `OperatorOverride(note)` で発行し、Caller を `Archived` 終端状態に遷移させる (ADR-006)。

本 UC はアーカイブ理由を後から追跡可能にするため `note` を必須とする。Caller 本人経路 (`archive-caller.md`、source = RequestedByCaller) およびシステム自動経路 (別 Subscriber/Job 仕様、source = SystemAutomatic) とは入力・認可・連鎖事後の点で対称な構造を持つが、本 UC 固有の点として「operator が任意 Caller を指定して強制実行できる」「note が必須」がある。

`Revoke` (システム側の永久取消、`edit-caller.md` の Revoke サブシナリオ) との使い分け:
- `Revoke`: システム側からの取消 (例: 規約違反による BAN)。SuppressionList / OptOutList の連鎖アーカイブは起こさない (`CallerRevoked` を購読する Subscriber は AuditLogger のみ)。
- `Archive(OperatorOverride)`: アカウント閉鎖。長期未使用 / Caller 連絡不能 / 本人代行依頼などの「閉鎖意思に準じる運用判断」。SuppressionList / OptOutList の連鎖アーカイブを起こす。

両者は ADR-006 §1 で意味論的に分離されており、運用ガイドで使い分けを明示する (運用ガイド自体は別作業)。

## Bounded Context

CallerManagement BC (`../bounded-contexts/caller-management/`)。Operator override 経路。

## 主アクター

通知基盤の運用者 (operator)。
operator 専用 IAM role (例: `roles/crier.admin`) を付与された Service Account を経由して呼び出す。`edit-caller.md` と同等の認可境界。

## トリガー

外部 HTTP API 呼び出し (例: `POST /admin/callers/{id}/archive`)。
リクエストボディに `note` (アーカイブ理由) を含める。

## 入力

| フィールド名 | 論理名 | 型 | 保持数 | 備考 |
| - | - | - | - | - |
| callerIdentifier | 対象識別子 | CallerIdentifier | 1 | アーカイブ対象の Caller |
| note | アーカイブ理由 | 文字列 | 1 | 1〜500 文字。後から追跡可能にするための必須記録 |

### 入力検証ルール

- `callerIdentifier` は ULID 形式 (`CallerIdentifier` VO の不変条件に従う)
- `note` は 1 文字以上 500 文字以下 (`OperatorOverride.note` の不変条件に従う)

## 前提条件 (Precondition)

- 呼び出し元が operator IAM role (`roles/crier.admin` 等) を保持していること
- 対象 Caller が EventStore に存在し、state が `Active` または `Suspended` であること

## 主シナリオ (Main Flow)

```mermaid
sequenceDiagram
    actor Operator
    participant App as Application Service
    participant Store as CallerEventStore
    participant Decider as Caller (Decider)
    participant Bus as EventBus

    Operator->>+App: archive(callerIdentifier, note)
    App->>App: operator IAM 検証
    App->>App: 入力検証
    App->>Store: load(callerIdentifier)
    Store-->>App: events (0..N)
    App->>Decider: evolve(events) → state
    Note over App,Decider: state = NoCaller → 404
    Note over App,Decider: state = Revoked / Archived → 409
    App->>Decider: decide(Archive(OperatorOverride(note)), state)
    Decider-->>App: [CallerArchived(OperatorOverride(note))]
    App->>Store: appends(callerIdentifier, [CallerArchived], expectedVersion)
    App->>Bus: publishes([CallerArchived])
    App-->>-Operator: { callerIdentifier, phase: Archived, archivedAt, source: OperatorOverride(note) }
```

### 詳細ステップ

1. **Operator** が archive API を呼び出す (`callerIdentifier` + `note` を指定)
2. **Application Service** が IAM 検証で operator role を確認
   - 失敗 → 代替: **認可失敗 (operator 権限なし)**
3. **Application Service** が入力検証を実行
   - 失敗 → 代替: **検証失敗**
4. **Application Service** が `CallerEventStore.load(callerIdentifier)` で events を取得
5. **Application Service** が events を `evolve` で fold し、現在 state を復元
6. **Application Service** が `state` を判定
   - `NoCaller` → 代替: **未存在**
   - `Revoked` / `Archived` → 代替: **既終端**
7. **Application Service** が `Caller.decide(Archive(source=OperatorOverride(note)), state)` を呼ぶ
8. 戻り値: `[CallerArchived(source=OperatorOverride(note))]`
9. **Application Service** が `CallerEventStore.appends(callerIdentifier, [CallerArchived], expectedVersion=events.length)` で永続化
10. **Application Service** が `EventBus.publishes([CallerArchived])` で発行
11. **Application Service** が Operator に `{ callerIdentifier, phase: Archived, archivedAt, source: OperatorOverride(note) }` を返却

## 代替シナリオ (Alternative Flow)

### 認可失敗 (operator 権限なし)

- **発生条件**: 詳細ステップ 2 で IAM 検証失敗 (operator role 未保持)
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
  - 出力: エラーコード + 違反フィールド一覧
  - 発行イベント: なし
  - 永続化: なし

### 未存在

- **発生条件**: 詳細ステップ 6 で `state = NoCaller` (該当 Caller の events が EventStore に存在しない)
- **動作**: 存在しないものとして応答
- **結果**:
  - HTTP: 404 Not Found
  - 発行イベント: なし
  - 永続化: なし

### 既終端

- **発生条件**: 詳細ステップ 6 で `state = Revoked` または `state = Archived`
- **動作**: 既終端エラーを返却
- **結果**:
  - HTTP: 409 Conflict
  - 出力: エラーコード + 現在 phase (Operator は重複アーカイブを試みていることを認識可能)
  - 発行イベント: なし
  - 永続化: なし

### state 不整合 (InvalidStateForCommand)

- **発生条件**: 詳細ステップ 7 で `Caller.decide` が `CallerDecideError.InvalidStateForCommand` を返却 (理論上「既終端」で先回り捕捉済みだが防御的に handling)
- **動作**: state 不整合エラーを返却
- **結果**:
  - HTTP: 409 Conflict
  - 出力: エラーコード + 現在 phase + 要求コマンド名 (`Archive`)
  - 発行イベント: なし
  - 永続化: なし

### expectedVersion 競合

- **発生条件**: 詳細ステップ 9 で `CallerEventStore.appends` が `AppendError.ConcurrencyConflict` を返却 (他 operator や Caller 本人による並列実行)
- **動作**: 競合エラーを返却
- **結果**:
  - HTTP: 409 Conflict
  - 出力: エラーコード (operator は再取得 → 状態確認 → 再判断する)
  - 発行イベント: なし
  - 永続化: なし

## 事後条件 (Postcondition)

### 主シナリオ完了時

- Caller の state が `Archived` に遷移し永続化されている (`CallerArchived(source=OperatorOverride(note))` イベントが EventStore に append 済み)
- `EventBus` 経由で `CallerArchived` イベントが発行され、以下の Subscriber が処理する:
  - `SuppressionListArchiver` が当該 Caller の Active な SuppressionList 集約に `ArchiveList` コマンドを発行 (ADR-005 §9 / `subscribers/suppression-list-archive.md`)
  - `OptOutListArchiver` が当該 Caller の Active な OptOutList 集約に `ArchiveList` コマンドを発行 (ADR-005 §9 / `subscribers/opt-out-list-archive.md`)
  - `AuditLogger` が監査ログに記録 (`note` は平文保持、operator 識別子も併記)
- Operator のレスポンスとして `{ callerIdentifier, phase: Archived, archivedAt, source: OperatorOverride(note) }` が返却されている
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
| source | アーカイブ起点 | ArchiveSource | 1 | 常に `OperatorOverride(note)`。`note` は入力に渡された値をそのまま反映 |

> 注: PII の論理削除確認は本 UC の出力に含めない。PII 削除は別 UC / ADR (Task #16 として起票予定の PII 消去フロー ADR) で扱う。

## 関連集約

| 集約 | 役割 | アクセス方法 |
| - | - | - |
| Caller | 主集約。`Archive(source=OperatorOverride(note))` コマンドを発行 | `decide` + `evolve` (events を load して state 復元 → コマンド適用) |

## 関連 Repository / EventStore / Port

| 種別 | 名前 | メソッド | 用途 |
| - | - | - | - |
| EventStore | `CallerEventStore` | `load`, `appends` | events 復元 + `CallerArchived` 永続化 |
| EventBus | (port) | `publishes` | ドメインイベント配信 |

## 発行ドメインイベント

| シナリオ | 発行イベント |
| - | - |
| 主シナリオ | `CallerArchived(eventIdentifier, callerIdentifier, occurredAt, eventVersion=1, source=OperatorOverride(note))` |

### 購読する Subscriber

| Subscriber | 受信 | 処理内容 |
| - | - | - |
| AuditLogger | ✓ | 監査ログ記録 (`source.note` は operator 入力をそのまま保存。operator identity は別途運用ログで紐付け) |
| SuppressionListArchiver | ✓ | 当該 Caller の Active な SuppressionList 集約に `ArchiveList` コマンドを連鎖 (ADR-005 §9) |
| OptOutListArchiver | ✓ | 当該 Caller の Active な OptOutList 集約に `ArchiveList` コマンドを連鎖 (ADR-005 §9) |
| MessageEnqueuer | - | 本イベント未購読 |
| MessageRetrier | - | 本イベント未購読 |
| DispatchCounterUpdater | - | 本イベント未購読 |
| CallerWebhookNotifier | - | 本イベント未購読 |
| MessageCascadeCanceller | - | 本イベント未購読 |
| SuppressionListUpdater | - | 本イベント未購読 |

## 関連仕様 (Specification)

本ユースケース範囲では Specification は使用しない (state 遷移可否は `Caller.decide` の事前条件で完結)。

## 備考

- 本 UC は ADR-006 §8 の 3 トリガ経路のうち `OperatorOverride` 経路の実装。`RequestedByCaller` 経路は `archive-caller.md`、`SystemAutomatic` 経路は別 Subscriber/Job 仕様で扱う。
- `note` は後追跡可能性のため必須。空 / 未指定 / 範囲外はすべて `400 Bad Request`。`note` の内容に対するキーワード検閲やテンプレート化は本 UC では行わず、operator の責任で記述する。
- `Revoke` (`edit-caller.md` の Revoke サブシナリオ) との使い分けは ADR-006 §1 を根拠とし、運用ガイドで明示する (運用ガイド自体は本 ADR / UC の対象外)。
- アーカイブは不可逆 (ADR-006 §1)。誤って Archive した場合の救済策は無く、Caller 本人による新規 SA email での `register-caller` 再加入のみ。`serviceAccountEmail` は `Archived` 後も `callerServiceAccountIndex` に残るため同一 SA email での再登録は不可。
- 並列に Caller 本人の `archive-caller` UC が走った場合、先勝ちで確定する。後着の UC は `expectedVersion` 競合で 409 を返却し、再 load した結果 `Archived` を観測して「既終端」として終了する想定。`source` は先勝ちした側の variant がそのまま記録される。
- operator IAM role の付与方針および `note` の運用ルール (例: 必ず社内チケット ID を含めること等) は ADR-001 後続の運用 ADR で確定する。
