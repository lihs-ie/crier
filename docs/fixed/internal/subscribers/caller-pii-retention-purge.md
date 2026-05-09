# CallerPiiRetentionPurger (Scheduled Job)

## 概要

Caller がアーカイブされてから 36 ヶ月経過した時点で、当該 Caller の PII (`serviceAccountEmail` / `webhook`) と配下の SuppressionList / OptOutList の全エントリを自動消去する Scheduled Job (ADR-008)。`PurgePii` / `PurgeEntry` コマンドを `AutomaticByRetention(retentionMonths=36)` で発行し、`CallerPiiPurged` / `SuppressionEntryPurged` / `OptOutEntryPurged` イベントを記録する。

> 重要: 本 Job は ADR-007 §1 で標準化した「event-driven Subscriber」から逸脱する Scheduled Job 採用ケースである。逸脱根拠は ADR-008 §5.2 で「時間ベース判定 (Caller アーカイブから 36 ヶ月経過) を起点とするため event-driven では自然に表現できない」と明示済み。

## 種別

内部 (PII 自動消去、Scheduled Job)

## 起動方式

Cloud Run Scheduler または同等の cron ベース起動機構による定期実行。

| 項目 | 値 |
| - | - |
| 起動頻度 | 日次 (例: UTC 02:00) |
| 起動方式 | cron スケジューラ → Cloud Run job をキック |
| 1 回の実行で処理する Caller 数 | chunked batch (最大 1000 / chunk、複数 chunk 連続実行) |
| 実行タイムアウト | 30 分 (Cloud Run job のデフォルト ackDeadline 上限と整合) |

具体的な cron スケジューラ実装と Cloud Run job 構成は ADR-001 後続の運用 ADR で確定する。

## 入力 (Job パラメータ)

| フィールド名 | 論理名 | 型 | 備考 |
| - | - | - | - |
| now | 現在時刻 | Instant | 判定基準時刻。通常は実行開始時刻 |
| retentionMonths | 保持期間 | 整数 | 36 (ADR-008 §3 で確定)。設定経路は実装で決定 (環境変数 / 設定ストア) |

`retentionMonths` を Job パラメータとして外出しする理由: 将来 ADR で変更されたときに Job の再ビルドなしで反映可能とするため。`PurgeReason.AutomaticByRetention.retentionMonths` には Job が判定に使用した値をそのまま記録する。

## 副作用

- `CallerReadRepository.search(Criteria { phase: [Archived] })` で Archived 状態の Caller を列挙する。
- 各 Caller について以下を順次実行する:
  - `archival.archivedAt + retentionMonths月 < now` を判定
  - 条件成立時: `CallerEventStore.load` → `evolve` → `state` 確認 → `PurgePii(AutomaticByRetention(retentionMonths))` コマンド発行 → `CallerEventStore.appends` + `EventBus.publishes`
  - 続いて配下の SuppressionList / OptOutList (各 Channel × 2 種 = 最大 12 集約) を順次列挙し、各 entry に対して `PurgeEntry(address, AutomaticByRetention(retentionMonths))` コマンドを発行
- 1 回の Job 実行で処理しきれない Caller 数は次回実行に持ち越す (冪等性により安全)。

### 検索条件

```
Criteria {
    phase: [Archived],
    limit: <chunkSize>,
    offset: <pagination>
}
```

## 主シナリオ

### シーケンス図

```mermaid
sequenceDiagram
    participant Cron as Cloud Run Scheduler
    participant Job as CallerPiiRetentionPurger
    participant CRepo as CallerReadRepository
    participant CStore as CallerEventStore
    participant Caller as Caller (Decider)
    participant SRepo as SuppressionListReadRepository
    participant SStore as SuppressionListEventStore
    participant SList as SuppressionList (Decider)
    participant ORepo as OptOutListReadRepository
    participant OStore as OptOutListEventStore
    participant OList as OptOutList (Decider)
    participant Bus as EventBus

    Cron->>Job: kick (daily)
    Job->>Job: now = current_time, retentionMonths = 36

    loop chunked batch
        Job->>CRepo: search(Criteria { phase: [Archived], limit, offset })
        CRepo-->>Job: callers[]
        loop 各 caller
            Job->>CStore: load(caller.identifier)
            CStore-->>Job: events[]
            Job->>Caller: evolve(events) → state
            Note over Job,Caller: state ≠ Archived → skip (eventual consistency)
            Note over Job,Caller: archival.archivedAt + 36月 ≥ now → skip (期間未到達)

            Job->>Caller: decide(PurgePii(AutomaticByRetention(36)), state)
            Caller-->>Job: [CallerPiiPurged] または []
            alt PurgePii イベント発行
                Job->>CStore: appends(caller.identifier, [CallerPiiPurged], expectedVersion)
                Job->>Bus: publishes([CallerPiiPurged])
            end

            loop 各 Channel (Email/SMS/PushFCM/PushAPNs/LINE/Slack)
                Job->>SRepo: search(Criteria { caller, channel, phase: [Active, Archived] })
                SRepo-->>Job: list (0..1)
                opt list 存在
                    Job->>SStore: load(list.identifier)
                    SStore-->>Job: events[]
                    Job->>SList: evolve(events) → state
                    loop 各 entry in state.entries
                        Job->>SList: decide(PurgeEntry(entry.address, AutomaticByRetention(36)), state)
                        SList-->>Job: [SuppressionEntryPurged]
                        Job->>SStore: appends(list.identifier, [SuppressionEntryPurged], expectedVersion)
                        Job->>Bus: publishes([SuppressionEntryPurged])
                    end
                end

                Job->>ORepo: search(Criteria { caller, channel, phase: [Active, Archived] })
                ORepo-->>Job: list (0..1)
                opt list 存在
                    Job->>OStore: load(list.identifier)
                    OStore-->>Job: events[]
                    Job->>OList: evolve(events) → state
                    loop 各 entry in state.entries
                        Job->>OList: decide(PurgeEntry(entry.address, AutomaticByRetention(36)), state)
                        OList-->>Job: [OptOutEntryPurged]
                        Job->>OStore: appends(list.identifier, [OptOutEntryPurged], expectedVersion)
                        Job->>Bus: publishes([OptOutEntryPurged])
                    end
                end
            end
        end
        Note over Job,CRepo: callers.length = chunkSize ならページング継続
    end
```

### 詳細ステップ

1. Cron スケジューラが Job をキック (日次)
2. `now = current_time`、`retentionMonths = 36` を取得
3. `chunkSize` を決定 (例: 1000)、`offset = 0` で開始
4. `CallerReadRepository.search(Criteria { phase: [Archived], limit=chunkSize, offset })` を実行
5. 取得した `callers` の各々について以下を繰り返す:
   1. `CallerEventStore.load(caller.identifier)` で events を取得
   2. evolve で state 復元
   3. `state` を判定
      - `Archived` 以外 → skip (Read Model と EventStore の eventual consistency のずれを吸収)
      - `archival.archivedAt + retentionMonths月 ≥ now` → skip (期間未到達)
   4. **Caller PII 消去**:
      - `Caller.decide(PurgePii(purgeReason=AutomaticByRetention(retentionMonths)), state)` を呼ぶ
      - 戻り値が `[CallerPiiPurged]` の場合: `CallerEventStore.appends` + `EventBus.publishes`
      - 戻り値が `[]` (既 Purged) の場合: skip
   5. **配下 SuppressionList / OptOutList 消去** (Channel ごとに 2 集約 = 最大 12 集約):
      - 各 Channel について `SuppressionListReadRepository.search(Criteria { caller, channel, phase: [Active, Archived] })` を実行 (戻り値は 0..1 件)
      - list が存在すれば `load` → `evolve` → `state.entries` の各 entry について `PurgeEntry(address, AutomaticByRetention(retentionMonths))` を `decide` に渡し `SuppressionEntryPurged` を append + publish
      - OptOutList について同様
6. `callers.length == chunkSize` の場合、`offset += chunkSize` でステップ 4 に戻る (ページング継続)
7. すべての Archived Caller を処理し終えたら Job 終了 (ack)

## 代替シナリオ

### 期間未到達の Archived Caller (skip)

- **発生条件**: ステップ 5-3 で `archival.archivedAt + retentionMonths月 ≥ now`
- **動作**: skip して次の caller へ
- **結果**: 副作用なし (将来の Job 実行で再評価される)

### 既 Purged の Caller (skip)

- **発生条件**: ステップ 5-4 で `Caller.decide` が空イベント列を返却 (`serviceAccountEmail = <purged>` 状態)
- **動作**: PurgePii イベントは発行せず、配下 SuppressionList / OptOutList の処理は継続 (entries の Purge は別管理)
- **結果**: PurgePii 副作用なし、entries 消去は実行

### 配下リストが存在しない (Channel ごと skip)

- **発生条件**: ステップ 5-5 で `SuppressionListReadRepository.search` または `OptOutListReadRepository.search` が空を返却 (当該 (caller, channel) のリストが未登録)
- **動作**: 当該 Channel × 種別の処理を skip
- **結果**: 副作用なし

### entry 不在 (skip)

- **発生条件**: ステップ 5-5 で `state.entries` が空 (既 Purged 済み、または初期状態のまま)
- **動作**: skip
- **結果**: 副作用なし

### expectedVersion 競合

- **発生条件**: いずれかの `appends` が `AppendError.ConcurrencyConflict` を返却 (operator UC との並列実行 / 別 Job との重複起動)
- **動作**: 当該集約のみ最新 events を再 load → state 判定 → 既 Purged なら skip、未 Purged なら再度 decide を実行
- **結果**: 楽観的同時実行制御で正しく解決

### Job タイムアウト

- **発生条件**: 1 回の Job 実行で処理しきれず ackDeadline (30 分) を超過
- **動作**: 現在処理中の chunk まで完了を確認した時点で正常終了し、残りは次回 Job 実行に持ち越す
- **結果**: 部分処理だが冪等性により次回再実行で正しく完了

## 冪等性

- 各 Caller / 各 entry の処理は Decider レベルで冪等。`PurgePii` / `PurgeEntry` は既 Purged 済みなら no-op (空イベント列)。
- Job が同日内に複数回起動された場合 (運用ミス / 手動再実行)、冪等性により副作用は 1 回のみ反映。
- 別 Subscriber / UC (`operator-purge-caller-pii.md` / `operator-purge-suppression-entries.md`) との並列実行も `expectedVersion` の楽観的同時実行制御で安全。

## 失敗時挙動

| 失敗種別 | 対応 |
| - | - |
| ReadRepository.search エラー (一時的) | Cloud Run job の自動 retry (Pub/Sub 起動の場合) または次回 Cron 起動で再評価 |
| Firestore load / append エラー (一時的) | 当該 Caller / entry のみ skip して次へ進む。次回 Job 実行で再評価 |
| expectedVersion mismatch | 当該集約を再 load して再評価 |
| 部分的失敗 (1000 件中 50 件失敗) | 失敗分は次回 Job 実行で自動再処理。冪等性により副作用は重複しない |
| 永続失敗 (DLQ 退避は無し、Job 完了で終了) | operator アラート (重要度: 中、PII 消去の遅延が法令準拠リスク) |

## 関連集約 / Repository / Port

| 種別 | 名前 | メソッド | 用途 |
| - | - | - | - |
| ReadRepository | `CallerReadRepository` | `search` | Archived 状態の Caller の列挙 |
| EventStore | `CallerEventStore` | `load`, `appends` | Caller events 復元 + `CallerPiiPurged` 永続化 |
| ReadRepository | `SuppressionListReadRepository` | `search` | 当該 Caller × Channel の SuppressionList 列挙 |
| EventStore | `SuppressionListEventStore` | `load`, `appends` | SuppressionList events 復元 + `SuppressionEntryPurged` 永続化 |
| ReadRepository | `OptOutListReadRepository` | `search` | 当該 Caller × Channel の OptOutList 列挙 |
| EventStore | `OptOutListEventStore` | `load`, `appends` | OptOutList events 復元 + `OptOutEntryPurged` 永続化 |
| EventBus | (port) | `publishes` | ドメインイベント配信 |

## 発行ドメインイベント

### 主シナリオ (期間到達 Caller)

- `CallerPiiPurged(eventIdentifier, callerIdentifier, occurredAt, eventVersion=1, purgeReason=AutomaticByRetention(retentionMonths))` (件数は当該 Caller の Purge 状態に応じて 0..1)
- 各 SuppressionEntry について `SuppressionEntryPurged(eventIdentifier, suppressionListIdentifier, occurredAt, eventVersion=1, addressDigest, purgeReason=AutomaticByRetention(retentionMonths))` (件数は entries 数に応じて 0..N)
- 各 OptOutEntry について `OptOutEntryPurged(eventIdentifier, optOutListIdentifier, occurredAt, eventVersion=1, addressDigest, purgeReason=AutomaticByRetention(retentionMonths))` (件数は entries 数に応じて 0..N)

### 代替シナリオ (期間未到達 / 既 Purged / entry 不在)

- なし

### 購読する Subscriber

| Subscriber | 受信 | 処理内容 |
| - | - | - |
| AuditLogger | ✓ (全 Tombstone Event) | 監査ログ記録 (`addressDigest`、`purgeReason.retentionMonths` を保存) |
| (その他) | - | 本イベント未購読 |

## 備考

- 本 Job は ADR-008 §5.2 のシステム自動経路の実装。ADR-007 §1 の Subscriber 標準から逸脱する Scheduled Job として、ADR-008 §8 で根拠を明示済み。
- `retentionMonths` の値変更は ADR で確定する必要がある。Job パラメータとしての外出しは「ADR 変更時に Job 再ビルドなしで反映可能」とするためであり、運用者が任意の値で実行することを意図しない。
- 1 回の Job 実行で処理しきれないボリュームは次回に持ち越す。Job 起動間隔と chunkSize は運用負荷とデータ消去 SLA のバランスで調整する (運用 ADR で確定)。
- 配下 SuppressionList / OptOutList の処理は Caller PurgePii の成否に関わらず実行する。これにより Caller PII が既 Purged 済みでも残存する entries は確実に消去される。
- Caller アーカイブ後 36 ヶ月という保持期間は ADR-008 §3 で確定済み。法令変更時は別 ADR で更新し、本 Job の `retentionMonths` パラメータを変更することで反映する。
- operator UC (`operator-purge-caller-pii.md` / `operator-purge-suppression-entries.md`) との関係: operator UC は個別 Caller / 個別 entry の即時消去、本 Job は期間ベースの一括自動消去。両者は同一 Decider に到達するため冪等性で並存可能。
