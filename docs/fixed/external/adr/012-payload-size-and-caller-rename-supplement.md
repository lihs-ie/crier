# タイトル
ADR-012: MessageDispatchExpanded payload 軽量化と Caller rename 整合の補足 — ADR-011 起票後の追加判断 2 件の集約

ADR-011 §11-1 ケース A で確定した「Dispatch BC は `MessageDispatchExpanded` を発行のみ、Delivery BC の `message-enqueue-subscriber` が自 BC EventStore へ `MessageInitialized` を append する」経路に対し、payload に `expandedMessages: [Message]` を含めると Pub/Sub message size 上限 (10 MiB) を超える懸念があるため、payload を `messageIdentifiers: [MessageIdentifier]` のみに軽量化し、Message 仕様は Dispatch BC の `MessageDispatchReadRepository.findExpandedMessageSpec` 経由で取得する経路に確定する。あわせて、ADR-011 §11-5 で論理モデル準拠に統一した Template events の rename 方針を Caller events にも適用し、BC 設計書側 `CallerInitialized` を論理モデル `CallerRegistered` に揃える。本 ADR は ADR-011 §11-1 / §11-5 および ADR-010 §10-4 を補足する宣言型 ADR であり、対象 ADR を supersede しない。

# ステータス
提案済み

# コンテキスト

ADR-011 起票時に発見された後続事項のうち、ADR-011 §備考の「後続 ADR 候補」に挙げた 2 件を本 ADR で集約して決定する。

1. **Pub/Sub message size 上限対処**: ADR-011 §11-1 ケース A は `MessageDispatchExpanded` payload に `expandedMessages: [Message]` を含めて Published Language 化することで依存方向ルール違反を解消する経路を採用した。しかし `expandedMessages` は 1 Dispatch から N 件 × Message 集約サイズの payload を生成し、N = 1000 件 × Message サイズ 5 KiB = 5 MiB のような規模で Pub/Sub message size 上限 (10 MiB) に近接する懸念が ADR-011 §備考の「後続 ADR で扱う項目」に記録されている。
2. **Caller rename 整合性**: T10 §1 (`docs/reviews/logical-vs-bc-mapping.md` 表 3-A) で検出された不整合。論理モデル `domains/events.md` は `CallerRegistered`、CallerManagement BC 設計書 (`caller-management/events.md`) は Active 化の意図を強調するため `CallerInitialized` に rename していた。ADR-011 §11-5 では Template について「論理モデル準拠 (TemplateCreated) に統一する」と決めたが、Caller については ADR-011 §11-5 末尾で「別 PR / ADR で扱う対象」として保留していた。

これら 2 件は (a) いずれも ADR-011 起票後に明確化された後続判断であり、(b) ADR-010 §10-4 の Published Language 互換性方針に直接関係するため、ADR レベルでの判断が必要となった。

主な検討対象と考慮した代替案:

1. **集約粒度**: ADR-013 を別途立てて 1 ADR 1 判断とする / ADR-012 に 2 件を集約 / ADR-011 を Edit。ADR-013 分割は ADR 群の参照負荷を増し、両件とも「ADR-011 起票後の後続判断」という共通文脈を持つため独立 ADR にする意義が薄い。ADR-011 を Edit する方式は ADR-009 §9-6 が ADR-001 §2 を部分上書き宣言した前例と整合せず、変更履歴が ADR-011 内部に紛れる。本 ADR では「ADR-011 起票後の後続判断 2 件を 1 本に集約 + ADR-011 / ADR-010 への補足宣言形式」を採用する。
2. **payload size 対処方針**: (a) `messageIdentifiers: [MessageIdentifier]` のみを payload に含め Message 仕様は ReadRepository 経由で取得 / (b) `MessageDispatchExpanded` を N 個の `MessageInitializationRequested` events に分割発行 / (c) Cloud Storage に展開後 Message を退避し、payload は GCS 参照のみ含める / (d) ADR-011 §11-1 ケース A を撤回し Dispatch BC が Delivery BC EventStore に直接 append する経路を例外承認。(b) は Pub/Sub fanout コストと Outbox publisher の負荷が 1 → N に集中し、運用観点で許容しにくい。(c) は GCS 退避の運用複雑度・コスト増加・lifecycle 管理の追加責務を生む。(d) は ADR-010 §10-5 の依存方向ルール (`crier-dispatch-{*}` は `crier-delivery-domain` / `crier-delivery-infra` に依存禁止) と CI 機械検査方針に反する。(a) は payload を数 KiB に収め、Cloud Run IAM 経由の RPC を 1 batch あたり N 回追加するコストのみで size 上限を回避できる。
3. **Caller rename の方向**: (a) BC 設計書側を CallerInitialized → CallerRegistered に rename し論理モデル準拠で統一 / (b) 論理モデル側を CallerRegistered → CallerInitialized に変更 / (c) 別名併記 (CallerRegistered = CallerInitialized) で許容。(b) は ADR-011 §11-5 で Template について採用した「論理モデルが一次、BC 設計書が論理モデルに追従」方針と非整合になり、論理モデルが BC 設計書に追従する逆方向の運用は CLAUDE.md「ドメインモデル設計書の記述ルール」の「実装非依存の論理モデル」位置付けとも矛盾する。(c) は同一 event を 2 名で記述する二重化を生み、Pub/Sub フィルタ式や購読仕様で表記揺れの温床となる。(a) は ADR-011 §11-5 と同形式で論理モデル準拠の rename 統一方針を継承できる。

# 決定

## 12-1. MessageDispatchExpanded payload の軽量化

ADR-011 §11-1 ケース A で確定した「Dispatch BC は `MessageDispatchExpanded` を発行のみ、Delivery BC の `message-enqueue-subscriber` が自 BC EventStore へ `MessageInitialized` を append する」経路を維持したまま、payload を以下に確定する。

### payload を `messageIdentifiers: [MessageIdentifier]` のみに軽量化する

`MessageDispatchExpanded` event の payload は以下のフィールドのみを含める。

| フィールド名 | 論理名 | 型 | 保持数 | 備考 |
|---|---|---|---|---|
| messageIdentifiers | 展開後 Message 識別子一覧 | MessageIdentifier | 1..N | 展開時に Dispatch BC が採番した Message 識別子。`expandedCount` (ADR-011 §11-1 連動で削除されない) と件数一致 |

`expandedMessages: [Message]` を payload から **削除** する。Message の仕様 (channel / sender / address / content / templateBinding / schedule) は Dispatch BC の ReadRepository 経由で個別取得する。

### message-enqueue-subscriber の取得経路

Delivery BC の `message-enqueue-subscriber` は `MessageDispatchExpanded` を受信後、以下の手順で個別 Message 仕様を取得する。

1. `MessageDispatchExpanded.payload.messageIdentifiers` を取り出す
2. 各 `messageIdentifier` について Dispatch BC の `MessageDispatchReadRepository.findExpandedMessageSpec(messageDispatchIdentifier, messageIdentifier)` を Cloud Run IAM 経由で呼び出し、Message 仕様 (channel / sender / address / content / templateBinding / schedule) を取得する
3. 取得した Message 仕様を引数に Delivery BC 自 BC の `MessageEventStore.appends` で `MessageInitialized(message)` を 1 件ずつ append する

### MessageDispatchReadRepository.findExpandedMessageSpec の新規追加

Dispatch BC の `crier-dispatch-domain` (`packages/dispatch/domain/`) に新規 port `MessageDispatchReadRepository.findExpandedMessageSpec(messageDispatchIdentifier: MessageDispatchIdentifier, messageIdentifier: MessageIdentifier) → ExpandedMessageSpec` を追加する。本 port は Caller スコープ内で読み取り専用に公開し、Delivery BC の `crier-delivery-acl` (`packages/delivery/acl/`) が Cloud Run IAM 認証を経由して呼び出す。返却値の構造 (response schema)、ページング、index 設計は本 ADR の対象外とし、後続 ADR で確定する。

### Pub/Sub payload size 上限を回避する根拠

`messageIdentifiers` は ULID 文字列 26 文字 × N 件 + envelope header で構成される。N = 10000 件でも payload は約 260 KiB に収まり、Pub/Sub message size 上限 (10 MiB) に対し十分な余裕を持つ。

## 12-2. Caller rename: BC 設計書を論理モデル CallerRegistered に統一する

T10 §1 (`docs/reviews/logical-vs-bc-mapping.md` 表 3-A) で検出された Caller events の表記揺れを以下で解消する。

### 論理モデル準拠で統一する

論理モデル `docs/fixed/internal/domains/events.md` § CallerEvent の `CallerRegistered` を一次表記とし、CallerManagement BC 設計書 (`caller-management/events.md`) で採用していた `CallerInitialized` 表記を `CallerRegistered` に rename する。本 ADR §コンテキストの代替案 (a) を採用し、ADR-011 §11-5 で Template について確定した「論理モデルが一次、BC 設計書が論理モデルに追従」方針を Caller events にも一貫適用する。

### 修正対象設計書

本 ADR の発行と連動して以下の設計書を修正する。設計書側修正は本 ADR §12-3 連動で別タスクで実施する。

- `bounded-contexts/caller-management/events.md` (Published Language 表、§CallerInitialized と論理モデル CallerRegistered の対応 節、共通エンベロープ §eventType の例示)
- `bounded-contexts/caller-management/README.md` (CallerInitialized 言及箇所)
- `bounded-contexts/caller-management/acl.md` (CallerInitialized 言及箇所)
- `bounded-contexts/dispatch/acl.md` (CallerManagement events 翻訳節の `CallerInitialized` → `CallerRegistered`)
- `bounded-contexts/delivery/acl.md` (CallerManagement events 翻訳節の `CallerInitialized` → `CallerRegistered`)
- `subscribers/audit-log-record.md` (購読 events 表の Caller 系 9 variant 中、`CallerInitialized` 行を `CallerRegistered` に rename)

### Pub/Sub フィルタ式・envelope eventType への影響

Published Language の eventType 文字列値は `CallerRegistered` に統一する。Pub/Sub subscription のフィルタ式 (`attributes.eventType = "CallerRegistered"` 形式) は本 ADR の発行までは未実装段階のため、フィルタ式定義を `CallerRegistered` で実装することで rename 連動修正を吸収する。実装後の rename は破壊的変更となるため、本 ADR で実装着手前に確定させる意義がある。

## 12-3. ADR-011 / ADR-010 への補足宣言

ADR-011 §11-6 が ADR-010 / ADR-009 を補足したのと同形式で、本 ADR は以下を補足する。各対象 ADR は supersede しない。

### ADR-011 §11-1 ケース A への補足

ADR-011 §11-1 ケース A の経路 (Dispatch BC は `MessageDispatchExpanded` を発行のみ、Delivery BC の `message-enqueue-subscriber` が自 BC EventStore へ `MessageInitialized` を append) は本 ADR で **維持** する。本 ADR §12-1 で payload 軽量化と `MessageDispatchReadRepository.findExpandedMessageSpec` 新規追加を実装明確化として確定する。ADR-011 §11-7 連動の設計書修正タスクで `dispatch/events.md` §MessageDispatchExpanded の payload 表に「`expandedMessages: [Message]` を追加する」と記述された箇所は、本 ADR §12-1 の決定に従い「`messageIdentifiers: [MessageIdentifier]`」に変更する (本 ADR §12-4 連動)。

### ADR-011 §11-5 への補足

ADR-011 §11-5 で論理モデル準拠に統一する rename 方針 (Template の `TemplateCreated` 一次表記) を Caller にも適用する (本 ADR §12-2)。ADR-011 §11-5 末尾の「CallerInitialized との表記方針差: Caller の rename は ADR レベルで未確定 (T10 §1 は別 PR / ADR で扱う対象)」は本 ADR §12-2 で解決済みとする。

### ADR-010 §10-4 への補足

ADR-010 §10-4 (events Published Language) の互換性管理は本 ADR §12-1 の payload 軽量化に従い、`MessageDispatchExpanded` の payload に `messageIdentifiers: [MessageIdentifier]` を required フィールドとして追加する。`crier-dispatch-events` は実装着手前段階のため、optional フィールド追加可・必須フィールド削除不可の互換性ルールに対する破壊的変更とはみなさない (新規 events / 新規フィールドの追加にあたる)。

### 対象 ADR のステータス

ADR-011 のステータス「提案済み」、ADR-010 のステータス「提案済み」をそれぞれ維持する。本 ADR は両 ADR を supersede しない。

## 12-4. 派生する設計書修正タスクの宣言

本 ADR の発行と連動して以下の設計書修正タスクを実施する。これらは別タスクで実行し、本 ADR 自体は決定の宣言のみを担う。

### Dispatch BC 設計書の修正

`dispatch/events.md` §MessageDispatchExpanded の payload 表を本 ADR §12-1 の決定に揃え、`messageIdentifiers: [MessageIdentifier]` (1..N) のみを記述する。`expandedMessages: [Message]` の記述は削除する。`dispatch/repositories.md` (または相当する port 定義ファイル) に `MessageDispatchReadRepository.findExpandedMessageSpec` の新規 port を追加する。

### Delivery BC 設計書の修正

`delivery/acl.md` §Dispatch BC events §MessageDispatchExpanded 節の翻訳ルール表を本 ADR §12-1 の経路に揃える。「`expandedMessages` の各要素について本 BC の `MessageEventStore.appends` で `MessageInitialized(message)` を append」という記述を、「`messageIdentifiers` の各要素について `MessageDispatchReadRepository.findExpandedMessageSpec` を呼び出して取得した Message 仕様を引数に `MessageInitialized(message)` を append」に書き換える。

### CallerManagement / Dispatch / Delivery / 横断 Subscriber 設計書の rename

本 ADR §12-2 修正対象設計書一覧に従い、`CallerInitialized` → `CallerRegistered` の rename を全 5 ファイル + 1 横断ファイルで実施する。`caller-management/events.md` の §CallerInitialized と論理モデル CallerRegistered の対応 節は不要となるため削除する。

### ADR-011 §備考への脚注追加

ADR-011 §備考の「後続 ADR で扱う項目 (本 ADR の対象外)」末尾の「ケース A の `MessageDispatchExpanded` payload size 上限と Pub/Sub message size 上限の整合」を本 ADR-012 §12-1 で解決済みとする旨を ADR-011 に脚注追記する。ADR-011 のステータス「提案済み」は維持し supersede しない。

# 影響

## Positive

- `MessageDispatchExpanded` event の Pub/Sub payload size が常時数 KiB (1 件あたり ULID 26 文字 + envelope) に収まり、N = 10000 件規模でも message size 上限 (10 MiB) に到達しない。1 Dispatch から N Message への展開数 N の上限値設定は ADR-011 §備考の懸念事項として記録されていたが、本 ADR で実質解消する。
- ADR-011 §11-5 の rename 統一方針 (論理モデル準拠) が Caller events にも一貫適用され、論理モデル `domains/events.md` と全 BC 設計書 (`caller-management/events.md` 他 5 ファイル) の event 名が完全一致する。Pub/Sub フィルタ式 (`attributes.eventType = "CallerRegistered"`) の表記揺れリスクが消える。
- ADR-011 §11-1 ケース A の依存方向ルール遵守 (Dispatch BC は Delivery BC domain / infra に依存しない) が維持されたまま payload size 問題が解消し、cabal `build-depends` の機械検査方針 (ADR-010 §10-5 / ADR-011 §11-1) と整合する。
- ADR-011 §備考の後続 ADR 候補 2 件のうち、本件 (payload size + Caller rename) を 1 本に集約したことで、ADR-011 起票後の整合チェック由来判断を一箇所で参照できる。

## Negative

- `message-enqueue-subscriber` が `MessageDispatchExpanded` 受信後に `MessageDispatchReadRepository.findExpandedMessageSpec` を呼び出すため、Pub/Sub trigger ごとに Cloud Run IAM 認証付き RPC のラウンドトリップが発生する。1 batch あたり N 回の RPC でレイテンシが増加し、N が大きい場合は ReadRepository 側のスループット監視が必要となる。RPC のバッチ化 (`findExpandedMessageSpecs(messageDispatchIdentifier, messageIdentifiers: [MessageIdentifier])` 形式) は後続 ADR の `findExpandedMessageSpec` 具体仕様検討で扱う。
- BC 設計書 5 ファイル + 横断 Subscriber 設計書 1 ファイルの rename 連動修正が必要となる (本 ADR §12-2 / §12-4 連動、別タスク実施)。`caller-management/events.md` §CallerInitialized と論理モデル CallerRegistered の対応 節の削除も含む。
- ADR-011 / ADR-010 を本 ADR がさらに補足する形になり、ADR 群を読む際は ADR-011 と本 ADR の両者を併読する必要がある。ADR 単体読了時の不整合は本 ADR §12-3 の補足宣言節および §12-4 の脚注追加タスクで吸収する。
- `MessageDispatchReadRepository.findExpandedMessageSpec` を新規 port として追加するため、Dispatch BC の ReadRepository 仕様 (response schema、index 設計) を後続 ADR で確定するまでは実装着手できない。実装着手前のため互換性破壊リスクはないが、後続 ADR の起票が本 ADR §12-1 の実装を実質ブロックする。

# コンプライアンス

各決定の順守を以下の方法で確認する。

| 決定 | 確認方法 | 自動化可否 |
|---|---|---|
| §12-1 payload 軽量化 | `dispatch/events.md` §MessageDispatchExpanded の payload 表に `messageIdentifiers` のみが含まれ、`expandedMessages` が含まれないことを CI で grep | 自動 |
| §12-1 ReadRepository 経路 | `message-enqueue-subscriber` の cabal `build-depends` に `crier-dispatch-events` が含まれ、`MessageDispatchReadRepository.findExpandedMessageSpec` への依存が `crier-delivery-acl` 経由で表現されることを CI で検査。`crier-dispatch-domain` への直接依存がないことも合わせて assert | 自動 |
| §12-1 新規 port 追加 | `dispatch/repositories.md` (または相当する port 定義ファイル) に `findExpandedMessageSpec` の振る舞い定義行が含まれることを CI で grep | 自動 |
| §12-2 Caller rename | `bounded-contexts/` 配下に `CallerInitialized` 文字列が残存しないこと、`CallerRegistered` のみ存在することを CI で grep | 自動 |
| §12-2 横断 Subscriber rename | `subscribers/audit-log-record.md` の購読 events 表に `CallerRegistered` が含まれ `CallerInitialized` が含まれないことを CI で grep | 自動 |
| §12-3 ADR-011 / ADR-010 補足の整合性 | レビュー時に本 ADR §12-3 への参照が ADR-011 §備考の脚注で言及されていることを確認 (本 ADR §12-4 のフォローアップタスクで脚注追加を必須化) | 手動 |

逸脱が必要な場合は別 ADR を起こし、本 ADR の該当決定の「破棄」または「上書き」を明示する。

# 備考

- 著者: lihs
- 承認日: 未確定 (ステータス: 提案済み)
- 承認者: 未確定
- 最終更新日: 2026-05-09
- 変更点: 初版作成

## フォローアップタスク

1. **ADR-011 §備考への脚注追加**: ADR-011 §備考の「後続 ADR で扱う項目 (本 ADR の対象外)」末尾の「ケース A の `MessageDispatchExpanded` payload size 上限と Pub/Sub message size 上限の整合」を本 ADR-012 §12-1 で解決済みとする旨を脚注追記する。ADR-011 のステータスは「提案済み」を維持し supersede しない。
2. **設計書修正タスク** (本 ADR §12-4 連動): Dispatch BC `dispatch/events.md` §MessageDispatchExpanded payload 修正、Dispatch BC `dispatch/repositories.md` への `findExpandedMessageSpec` port 追加、Delivery BC `delivery/acl.md` §MessageDispatchExpanded 翻訳ルール書き換え、CallerManagement / Dispatch / Delivery / 横断 Subscriber 設計書 6 ファイルの `CallerInitialized` → `CallerRegistered` rename。
3. **論理モデル側の維持**: `domains/events.md` の `CallerRegistered` は変更しない。本 ADR は論理モデル準拠の方向を維持する決定であり、論理モデル側の修正は伴わない。

## 後続 ADR で扱う項目 (本 ADR の対象外)

- `MessageDispatchReadRepository.findExpandedMessageSpec` の具体仕様 (response schema、ページング、index 設計、バッチ取得 `findExpandedMessageSpecs` 検討)
- ADR-001 / ADR-002 への ADR-009 / ADR-010 / ADR-011 / ADR-012 連動の脚注追加 (脚注追加タスクで一括実施)
- Pub/Sub message size 上限 (10 MiB) を超える可能性のある他 events の棚卸し (本 ADR は `MessageDispatchExpanded` のみを対象とするため、他 events の同様検査は別タスク)
