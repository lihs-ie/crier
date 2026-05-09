# タイトル
ADR-006: Caller アーカイブフロー (Archived 状態と CallerArchived イベント)

Caller 集約に Revoked と並存する新規終端状態 `Archived` を追加し、`CallerArchived` ドメインイベントを発行する。Archived はアカウント閉鎖を表す状態であり、3 種類のトリガ (Caller 本人による任意閉鎖 / オペレータによる強制アーカイブ / システム自動アーカイブ) を許容する。Archived は不可逆 (再開不可) とし、ADR-005 §9 で定義した SuppressionList / OptOutList の連鎖アーカイブを発火する trigger となる。本 ADR で確定するのは Caller 集約の状態追加・コマンド・イベント・トリガ経路までとし、PII 削除フロー (Tombstone Event スキーマ・消去請求受付 API) は ADR-005 §8 と同様に別 ADR で確定する。

# ステータス
提案済み

# コンテキスト

ADR-005「SuppressionList / OptOutList 集約のスコープ・識別子・永続化方式」§9 で「Caller アーカイブ時の連鎖」を確定し、`CallerArchived` イベントの発生時に SuppressionListArchiver / OptOutListArchiver が `ArchiveList` コマンドを発行する設計を定めた。しかし `CallerArchived` イベント自体および Caller 集約のアーカイブ状態は `docs/fixed/internal/domains/caller.md` および `domains/events.md` に定義が存在しない。

現状の Caller 集約 (`domains/caller.md`) は以下の 3 状態を持つ:

- `Active`: 通常稼働 (`canDispatch = true`)
- `Suspended`: 一時停止 (Resume で復帰可能、終端ではない)
- `Revoked`: 永久取消 (終端、復帰不可)

`Revoked` は既に終端だが、その意味論は「システム側が Caller を取り消す」ものであり、Caller 本人の任意のアカウント閉鎖や、長期未使用に基づくシステム自動の閉鎖を区別なく `Revoked` に集約することは、運用上の意思の追跡可能性を損なう (誰が・なぜ閉じたかが Revoked では区別できない)。さらに ADR-005 §9 の連鎖は「Caller が消えるとき配下の SuppressionList / OptOutList も消える」という意味論であり、これは「アカウント閉鎖」というユーザー視点の操作と直結するべきで、`Revoked` (システム的な取消) とは分離するのが直感的である。

ADR-005 §9 で SuppressionListArchiver / OptOutListArchiver は `CallerArchived` を購読する設計とした。本 ADR-006 はこれに合わせて Caller 集約に Archived 状態と CallerArchived イベントを追加し、ADR-005 §9 で残された前提条件 (CallerArchived 未定義) を解消する。

検討した代替案 (Archive と Revoke の関係):

1. **Archived を Revoked と独立した新規終端状態として追加 (採用)**: 「Caller 本人意思のアカウント閉鎖」という意味論を独立した state にすることで、Revoked (システム側 BAN) と区別できる。後述するように 3 種類のトリガを単一の `Archive` コマンドに集約しつつ、`reason` フィールドでトリガ起点を識別する。
2. **Revoked を拡張して SuppressionList / OptOutList の連鎖も起こす (不採用)**: 既存の Revoked を変更せず ADR-005 を書き換える案。実装変更量は最小だが、Revoked と Archived の意味論的差異 (誰の意思か) を犠牲にする。将来「ユーザー本人による任意閉鎖」を別途扱う必要が生じた際に再度の状態追加が必要となり負債化する。
3. **Revoked を Archived にリネーム (不採用)**: 既存の `Revoked` 状態自体を Archived に置換する案。互換性集回避が最小、命名はシンプルだが、システム取消とユーザー任意閉鎖を 1 つの状態に押し込む点で 2 と同じ問題を抱える。

検討した代替案 (Archive のトリガ):

A. **Caller 本人 + オペレータ + システム自動の 3 種類すべて (採用)**: 1 つの `Archive` コマンドが `ArchiveSource` variant を引数に取り、トリガ起点 (RequestedByCaller / OperatorOverride / SystemAutomatic) を識別する。3 経路すべてが同一終端状態に到達するため SuppressionList/OptOutList の連鎖は単純化される。
B. **Caller 本人のみ (不採用)**: GDPR Article 17 への対応はカバーされるが、規約違反 / 長期未使用への対応経路が残らないため、運用側のニーズを満たさない。
C. **オペレータ + システムのみ (不採用)**: Caller 本人のオプトアウト経路がなく、GDPR / 個人情報保護法の消去権要件を満たさない。

検討した代替案 (可逆性):

α. **不可逆 (採用)**: Archived は終端。一度閉じたらアーカイブ解除はできず、同一 ServiceAccountEmail で再登録したい場合は新規 Caller (新識別子) を作成する。Revoked と同型のセマンティクスで実装が簡素。
β. **可逆 (Unarchive コマンドで Active に復帰可能) (不採用)**: Suspended 同様の運用上の柔軟性は得られるが、SuppressionList / OptOutList を Active に復帰させる連鎖の逆操作 (`UnarchiveList` コマンド) を別途定義する必要があり、ADR-005 で確定した片方向の Archive のみで完結する設計と齟齬を生む。

検討した代替案 (PII 削除タイミング):

i. **Archive と同時に PII (Email/Phone/WebhookURL/Secret) を Tombstone Event で論理削除 (不採用)**: Archive の意味を「状態遷移 + PII 削除」と拡大解釈する。Tombstone Event スキーマと Caller アーカイブを単一 ADR で定義することになり、両者が密結合する。
ii. **Archive は状態遷移のみ、PII 削除は別 ADR で定義 (採用)**: ADR-005 §8 と同方針。本 ADR は「アーカイブする」という決定だけを扱い、PII 削除フローは Task #16 で起票予定の別 ADR で確定する。Caller アーカイブと PII 削除の決定タイミングが分離されることで、それぞれの設計を独立に進められる。
iii. **PII 永続保持で Tombstone Event を導入しない (不採用)**: 個人情報保護法および GDPR Article 17 への対応経路を放棄することになる。長期的に法的リスクが残る。

# 決定

## 1. Caller 集約に新規終端状態 `Archived` を追加

`CallerState` の variant に `Archived` を追加する。Archived は Revoked と同様に終端 (isTerminal = true) であり、`canDispatch = false`。

| variant (本 ADR 後) | 保持フィールド | 終端 | 備考 |
| - | - | - | - |
| NoCaller | - | | 集約イベント未発生 (`initialState`) |
| Active | fields: CallerFields | | dispatch 利用可 |
| Suspended | fields: CallerFields, suspension: Suspension | | dispatch 等は拒否、Resume で復帰可 |
| Revoked | fields: CallerFields, revocation: Revocation | ✓ | システム側の永久取消、復帰不可 |
| Archived | fields: CallerFields, archival: Archival | ✓ | アカウント閉鎖 (本人意思 / オペレータ / システム自動)、復帰不可 |

`Archival` は新規値オブジェクトで、`archivedAt: Instant` および `source: ArchiveSource` を保持する。

## 2. `Archive` コマンドの追加

`CallerCommand` に新 variant `Archive` を追加する。

| variant | 引数 | 意味 |
| - | - | - |
| Archive | source: ArchiveSource | アカウント閉鎖 (Active / Suspended → Archived) |

`Archive` コマンドは `Active` または `Suspended` 状態から発行可能。`Revoked` および `Archived` 状態への `Archive` コマンドは事前条件違反 (`InvalidStateForCommand`) として reject される。

`Archive` および `Revoke` コマンドは独立しており、両者は state 遷移上競合する (Active/Suspended からそれぞれ別終端へ向かう)。同一の Caller に対して `Archive` と `Revoke` が並列に発行された場合、先勝ち (EventStore の `expectedVersion` 楽観的並行制御) で確定する。

## 3. `ArchiveSource` 値オブジェクトの追加

トリガ起点を識別する variant 型値オブジェクト。

| variant | 引数 | 意味 |
| - | - | - |
| RequestedByCaller | - | Caller 本人によるアカウント閉鎖 (任意オプトアウト) |
| OperatorOverride | note: 文字列 | 運用側からの強制アーカイブ (規約違反 / 長期未使用 / 不正利用 など)。note は 1〜500 文字で必須 |
| SystemAutomatic | trigger: 文字列 | システム判断による自動アーカイブ (例: バウンス率閃値超過、長期未使用)。trigger は 1〜200 文字で必須、機械可読な短い識別子 (例: `bounce_rate_exceeded`, `inactive_36months`) |

3 経路はすべて同一の `Archived` 終端状態に到達する。SuppressionList / OptOutList の連鎖アーカイブは ArchiveSource を意識せず一律に発火する。

## 4. `CallerArchived` ドメインイベントの追加

`CallerEvent` に新 variant `CallerArchived` を追加する。`aggregateIdentifier` は `CallerIdentifier` (既存と同様)。

| variant | 追加ペイロード | 意味 |
| - | - | - |
| CallerArchived | source: ArchiveSource | アカウント閉鎖 (state → Archived) |

## 5. Decider 拡張

`decide` テーブルに以下の行を追加する。

| コマンド | 事前条件 (state) | 成功時イベント | 事前条件違反時 |
| - | - | - | - |
| Archive(source) | Active / Suspended | CallerArchived(source) | Revoked または Archived なら InvalidStateForCommand |

`evolve` テーブルに以下の行を追加する。

| イベント | state 遷移 |
| - | - |
| CallerArchived(source) | Active(f) → Archived(f, Archival { archivedAt = event.occurredAt, source }) |
| CallerArchived(source) | Suspended(f, _) → Archived(f, Archival { archivedAt = event.occurredAt, source }) |

`isTerminal` の定義は `Revoked または Archived のとき true` に拡張する。`canDispatch` は `Active のみ true` を維持する (Archived も false)。

## 6. `CallerStatePhase` の拡張

`CallerStatePhase` 値オブジェクトに `Archived` を追加する。

| 物理名 | 論理名 | 終端 |
| - | - | - |
| Active | 有効 | |
| Suspended | 一時停止 | |
| Revoked | 取消 | ✓ |
| Archived | アーカイブ | ✓ |

`isTerminal` は `Revoked または Archived のとき true`、`canDispatch` は `Active のみ true`、`canTransitionTo` は (Active/Suspended → Revoked) と (Active/Suspended → Archived) のみ true とする。

## 7. SuppressionList / OptOutList 連鎖との整合

ADR-005 §9 で定義した SuppressionListArchiver および OptOutListArchiver は本 ADR で確定する `CallerArchived` イベントを購読する。両 Subscriber の購読対象は `CallerArchived` のみで、`CallerRevoked` は購読しない。

理由: Revoked (システム側取消) のセマンティクスは Caller の不正利用や規約違反などシステムが Caller を取り消す状況であり、その時点で SuppressionList / OptOutList のエントリを論理削除することは正当な意思とは限らない (取消後の調査や監査のために残したいケースがありうる)。Archived (アカウント閉鎖) は Caller 本人またはオペレータの明示的な閉鎖意思であり、配下のリストも閉鎖の意思に従って論理削除するのが整合的。

## 8. 3 トリガ経路の実装方針

各トリガ経路は同一の `Archive` コマンドに収束するが、コマンドを発行するエントリポイントが異なる。

| トリガ起点 | エントリポイント | ArchiveSource |
| - | - | - |
| Caller 本人 | UC: `archive-caller` (HTTP API、Caller 自身の認証で発行) | RequestedByCaller |
| オペレータ | UC: `operator-archive-caller` (運用 API または管理画面、IAM 権限で発行) | OperatorOverride(note) |
| システム自動 | Subscriber または Scheduled Job | SystemAutomatic(trigger) |

各 UC / Subscriber の詳細仕様は本 ADR の対象外であり、後続の use-cases / subscribers ドキュメントで確定する。本 ADR では `Archive` コマンドの存在と 3 経路の収束のみを確定する。

## 9. PII 削除フローの分離

ADR-005 §8 と同方針で、本 ADR は状態遷移とイベント発行の確定までに留める。Email / Phone / WebhookURL / WebhookSigningSecret 等の PII を Tombstone Event (`CallerArchivedFieldsPurged` 等の名称は別 ADR で確定) で論理削除するフローは別 ADR (Task #16 として起票予定の PII 消去フロー ADR) で確定する。

# 影響

Positive:

- ADR-005 §9 の前提条件 (CallerArchived 未定義) を解消し、SuppressionListArchiver / OptOutListArchiver が実装可能になる。
- Caller 本人の任意閉鎖 (GDPR Article 17 への対応経路) が状態機械として明示される。
- システム取消 (Revoked) と任意閉鎖 (Archived) が独立した state として表現されることで、運用上の意思の追跡が可能になる。
- 3 トリガ経路 (本人 / オペレータ / システム自動) が ArchiveSource variant に集約され、cascade subscribers (SuppressionListArchiver / OptOutListArchiver) は trigger 起点を意識せず動作できる。

Negative:

- Caller 集約の状態が 3 種から 4 種に増え、状態機械の網羅検証 (canTransitionTo / isTerminal) を再確認する必要がある。
- `Archive` と `Revoke` のコマンドが両方 Active/Suspended から発行可能で、運用上の使い分け (どの状況で Archive、どの状況で Revoke) を運用ガイドで規定する必要がある。本 ADR は技術判断のみ確定し、運用ガイドは別作業。
- ArchiveSource = SystemAutomatic の trigger 文字列フォーマット (機械可読な短い識別子) の命名規約が本 ADR で確定していない。最初の SystemAutomatic 経路を導入する Subscriber / Scheduled Job の起票時に命名規約を別途確定する必要がある。
- Archived 状態の Caller の audit log および ReadModel での扱い (Revoked と同型でよいか、追加フィールド `archival` の保存方法) は infrastructure/caller.md の更新が必要。本 ADR の影響範囲として別タスクで実施。

再評価のトリガ:

- Archived 状態の Caller を Active に戻す要求が運用上発生した場合 (例: 誤操作による閉鎖、消去請求の取り下げ)、本 ADR の「不可逆」決定を見直す必要がある。その時点で `Unarchive` コマンドの導入と SuppressionList / OptOutList の `UnarchiveList` 連鎖の追加を別 ADR で確定する。

# コンプライアンス

PR レビューにおいて、Caller 集約および関連コードが以下を満たすことを手動で確認する。

- `CallerStatePhase` の `Archived` を含めた網羅的なパターンマッチが実装されている (Active / Suspended / Revoked / Archived のいずれかのみ、欠落なし)。
- `Archive` コマンドのエントリポイントが `ArchiveSource` を引数に取り、3 経路 (RequestedByCaller / OperatorOverride / SystemAutomatic) が混在せず適切に振り分けられている。
- `CallerArchived` イベントを購読する Subscriber は SuppressionListArchiver / OptOutListArchiver および AuditLogger の 3 つのみであり、`CallerRevoked` の cascade と混同していない。
- `isTerminal` の判定が Archived も終端として扱っている。

確認頻度: Caller 集約および関連 Subscriber を変更する PR ごと。

# 備考
- 著者: lihs
- 承認日: TBD
- 承認者: TBD
- 最終更新日: 2026-05-08
- 変更点: 初版
