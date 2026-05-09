# タイトル
ADR-007: SystemAutomatic アーカイブ経路の共通フレームワーク (実装パターンと trigger 命名規約)

ADR-006 で確定した Caller アーカイブの 3 トリガ経路のうち、`SystemAutomatic` 経路の共通フレームワークを確定する。実装パターンは Subscriber (event-driven) を標準とし、trigger 文字列は `namespace.suffix` 形式 (例: `bounce.rate_exceeded`、`inactive.36months`) で表現する。本 ADR は共通フレームワーク (どんな Subscriber でも従うべき契約) と命名規約のみを確定し、具体的な trigger (バウンス率超過、長期未使用 等) の判定ロジック・閃値・観測期間は個別 ADR で別途確定する。

# ステータス
提案済み

# コンテキスト

ADR-006 §8 で Caller アーカイブの 3 トリガ経路 (RequestedByCaller / OperatorOverride / SystemAutomatic) を定めた。RequestedByCaller は `archive-caller.md` UC で、OperatorOverride は `operator-archive-caller.md` UC でそれぞれ確定済み。SystemAutomatic 経路だけが「機械可読な短い識別子 (例: `bounce_rate_exceeded`、`inactive_36months`)」という記述に留まっており、命名規約・実装パターン・共通インターフェースが未確定である。

個別の判定ロジック (バウンス率の閃値・観測期間、未使用判定の根拠等) は trigger ごとに大きく異なり、それぞれ独立した ADR で確定するのが妥当。本 ADR は個別判定ロジックの先決として、すべての SystemAutomatic 経路 Subscriber が従うべき共通フレームワークと命名規約を確定する。

検討した代替案 (実装パターン):

1. **Subscriber (event-driven) を標準とする (採用)**: 既存の crier アーキテクチャ (ADR-001 の Pure Event Sourcing + CQRS) と整合する。MessageBounced や CallerSuspended 等の既存 DomainEvent を購読し ReadModel と組み合わせて閃値判定を行う。判定ロジック自体は純粋関数として表現可能で、テストが書きやすい。
2. **Scheduled Job (cron ベース) を標準とする (不採用)**: 長期未使用判定など「特定イベント発生時には判定したくない」ケースで自然だが、ADR-001 で Cloud Run Scheduler 等の運用方針が確定していないため、本 ADR で運用層の決定を別途行う必要が生じる。crier の現状アーキテクチャに対して新規依存を導入するコストが高い。
3. **trigger ごとに Subscriber と Scheduled Job を使い分ける (不採用)**: 個別事情に応じた最適化が可能だが、共通フレームワークが分裂し各 trigger の起票時に「どちらを使うか」の判断が毎回発生する。本 ADR の目的が「フレームワーク統一」であるため逆行する。

検討した代替案 (trigger 命名規約):

A. **snake_case フラット (例: `bounce_rate_exceeded`、`inactive_36months`) (不採用)**: ADR-006 の例示そのまま。シンプルだが trigger 数が増えたとき同じ namespace に属する trigger 群 (例: bounce 系、 inactive 系) が文字列上識別困難になる。検索・フィルタ・運用ダッシュボード作成時に正規表現で prefix 抽出する必要が生じる。
B. **`namespace.suffix` 形式 (例: `bounce.rate_exceeded`、`inactive.36months`) (採用)**: namespace で trigger カテゴリ (bounce / inactive / abuse 等) を明示し、suffix で具体的な判定条件を表現する。文字列としての可読性と機械検索性を両立。AuditLogger の集計や運用ダッシュボードでの集約が namespace 単位で容易になる。
C. **ULID + JSON payload で trigger を表現 (不採用)**: trigger 自体を ULID 1 個で表現し、判定の詳細は別 payload に格納する案。可読性が著しく低下するうえ、ADR-006 の `source.trigger: 文字列 (1〜200 文字)` 仕様 (`caller.md` ArchiveSource VO 参照) と整合しない (ULID は 26 文字固定で「機械可読な短い識別子」の意図と乖離)。

検討した代替案 (本 ADR で確定する範囲):

i. **共通フレームワークのみ (採用)**: 命名規約 + Subscriber 共通インターフェース + 共通 Subscriber 設計書 (`subscribers/system-automatic-archive.md`) を確定し、個別 trigger ごとの判定ロジックは別 ADR で確定する。フレームワーク変更が個別 trigger 追加と分離されるため、フレームワーク改訂の影響範囲が限定される。
ii. **共通フレームワーク + 2 つの具体 trigger (`bounce.rate_exceeded` と `inactive.36months`) (不採用)**: MVP で必要になりそうな 2 trigger を同時起票する案。それぞれ閃値・観測期間・誤検知時の運用フローの設計判断が必要であり、共通フレームワーク確定の遅延要因となる。
iii. **共通フレームワークのみ (個別 trigger は実装と同期して別途起票) (採用候補だが i と同等扱い)**: i と実質同じ。

# 決定

## 1. SystemAutomatic 経路の標準実装パターン: Subscriber (event-driven)

SystemAutomatic アーカイブの判定 Subscriber はすべて event-driven で実装する。判定の起点となる DomainEvent (例: `MessageBounced`、`CallerSuspended`) を購読し、ReadModel または 別 EventStore からの集計値と組み合わせて閃値判定を行う。

Scheduled Job (cron) パターンの採用は本 ADR では原則として行わない。長期未使用判定のように「特定イベントを起点に判定するのが不自然」なケースで Scheduled Job が必要と判断された場合、当該 trigger を確定する個別 ADR で「本 ADR-007 の Subscriber 標準から逸脱する根拠」を明記したうえで採用する。

## 2. trigger 文字列の命名規約: `namespace.suffix` 形式

`ArchiveSource.SystemAutomatic.trigger` 文字列は以下の規約に従う。

- 形式: `<namespace>.<suffix>` (ドット区切りの 2 セグメント)
- namespace: 1〜50 文字、小文字英字とアンダースコアのみ (`^[a-z][a-z_]*$`)、trigger カテゴリを表す
- suffix: 1〜100 文字、小文字英字・数字・アンダースコアのみ (`^[a-z][a-z0-9_]*$`)、具体的な判定条件を表す
- 全長: 1〜200 文字 (ADR-006 §3 の `SystemAutomatic.trigger` 不変条件を維持)
- ドットは 1 つのみ (ネストした namespace は許容しない)

namespace 例 (本 ADR では予約しない、個別 trigger 起票時に採番):

| namespace | カテゴリ |
| - | - |
| bounce | バウンス率 / 配送失敗関連 |
| inactive | 長期未使用 |
| abuse | 不正利用 / 規約違反 |
| compliance | コンプライアンス起因 (法令違反 等) |

suffix 例:

| suffix | 意味例 |
| - | - |
| rate_exceeded | 閃値超過 |
| 36months | 36 ヶ月経過 |
| reported | 第三者通報 |

組み合わせ例: `bounce.rate_exceeded`、`inactive.36months`、`abuse.reported`、`compliance.gdpr_request`。

## 3. 共通 Subscriber インターフェース

すべての SystemAutomatic 経路 Subscriber は以下を満たす。

- 購読イベントは個別 trigger ごとに異なる (例: bounce 系は `MessageBounced`、inactive 系は CallerEvent ファミリ全般)
- 副作用は単一 Caller に対する `Archive(source=SystemAutomatic(trigger))` コマンドの発行のみ
- trigger 文字列は本 ADR §2 の命名規約に従う
- 判定ロジックは純粋関数として `domain` 層に配置可能とする (Subscriber 自体は副作用を起こさず判定結果を返す)
- 冪等性は `eventIdentifier` を冪等性キーとし、`expectedVersion` の楽観的並行制御で重複アーカイブを防止する
- 失敗時挙動は Pub/Sub の自動 retry + 永続失敗時の DLQ + operator アラート

詳細は `subscribers/system-automatic-archive.md` を参照。

## 4. 個別 trigger の起票プロセス

個別 trigger を追加する場合、以下を順守する。

1. 新規 ADR を起票し、以下を確定する:
   - trigger 文字列 (`namespace.suffix` 形式、本 ADR §2 に準拠)
   - 判定ロジック (起点イベント、閃値、観測期間、計算方法)
   - 誤検知時の運用フロー (operator による手動 unarchive はないため、誤検知防止の観測閾値設計が要)
   - Subscriber を Subscriber パターンで実装するか Scheduled Job で逸脱するかの根拠
2. `subscribers/<trigger-namespace>-<trigger-suffix>-archive.md` (例: `subscribers/bounce-rate-exceeded-archive.md`) として個別 Subscriber 設計書を作成する
3. `subscribers/system-automatic-archive.md` の「個別 trigger 一覧」セクションに行を追加する

## 5. AuditLogger との連携

`CallerArchived(source=SystemAutomatic(trigger))` event は AuditLogger に記録される。trigger 文字列はそのまま保存され、運用ダッシュボードで namespace 単位の集計 (例: `bounce.*` の総数) が可能となる。Subscriber 側で trigger を加工せず、判定根拠をそのまま記録することで監査追跡性を確保する。

## 6. 競合ハンドリング

`SystemAutomatic` 経路の Subscriber が `Archive` コマンドを発行する際、並列で `RequestedByCaller` (Caller 本人) や `OperatorOverride` (operator) の archive UC が走った場合、`expectedVersion` の楽観的並行制御で先勝ちが確定する。後勝ち側の Subscriber は `expectedVersion` mismatch を検出して再 load し、Caller が既に `Archived` 状態にあれば skip して ack する。

# 影響

Positive:

- ADR-006 §8 の SystemAutomatic 経路の未確定箇所が解消し、個別 trigger を追加する個別 ADR 起票時の検討項目が標準化される。
- 命名規約の `namespace.suffix` 形式により AuditLogger の集計や運用ダッシュボードで trigger カテゴリ別の集約が容易になる。
- Subscriber パターン標準化により、ADR-001 の Pure Event Sourcing + CQRS との整合が保たれる。
- 個別 trigger の起票プロセスが明文化され、レビュー時の論点が事前に絞られる。

Negative:

- 長期未使用判定のように起点イベントが自然に存在しない判定ロジックを Subscriber パターンで実装すると、起点イベントを人工的に発生させる仕組み (例: 日次の `DailyTickEvent`) を導入する必要が生じる可能性があり、その場合は個別 ADR で Scheduled Job への逸脱を判断する。
- `namespace.suffix` 形式の namespace 採番ルール (誰がどのタイミングで命名するか、namespace の重複防止責任) は本 ADR では確定していない。最初の SystemAutomatic 個別 trigger を確定する ADR で運用ルールを併せて確定する想定。
- 誤検知時の救済策は本 ADR では確定しない。`Archived` は ADR-006 §1 で不可逆とされており、誤検知された Caller は新規 SA email で再加入する必要がある。閃値設計時にこの制約を意識する責任は個別 trigger ADR にある。
- 個別 Subscriber 設計書のファイル名規約 (`subscribers/<namespace>-<suffix>-archive.md`) で namespace と suffix のドットがハイフンに変換される。trigger 文字列とファイル名の機械的対応 (例: ドット → ハイフン) は人手の対応が必要で、tooling 化は本 ADR の範囲外。

再評価のトリガ:

- SystemAutomatic 個別 trigger を 3 つ以上起票した時点で、Subscriber 標準とフレームワーク全体を再評価する。3 つ目の trigger で Scheduled Job への逸脱が必要と判断された場合、本 ADR の「Subscriber 標準」決定を別 ADR で見直し、両パターンを並列の標準とするか否かを確定する。

# コンプライアンス

PR レビューにおいて、SystemAutomatic 経路の新規 Subscriber または個別 trigger の ADR が以下を満たすことを手動で確認する。

- trigger 文字列が `namespace.suffix` 形式 (本 ADR §2 の正規表現に合致) である。
- Subscriber が標準パターン (event-driven、純粋関数判定、冪等性) を満たしている、または Scheduled Job への逸脱根拠が個別 ADR に明記されている。
- Subscriber の副作用が `Archive(source=SystemAutomatic(trigger))` コマンドの発行のみであり、他コマンドや外部 I/O を直接行っていない。
- AuditLogger に trigger 文字列がそのまま記録される設計になっている。

確認頻度: SystemAutomatic 経路に関連する新規 ADR / Subscriber / 個別 trigger を追加する PR ごと。

# 備考
- 著者: lihs
- 承認日: TBD
- 承認者: TBD
- 最終更新日: 2026-05-09
- 変更点: 初版
