# タイトル
ADR-011: Shared Kernel 範囲と依存方向ルールの補足 — T9/T10 整合チェック由来 7 件の集約

T9 (Event × ACL マトリクス) と T10 (論理モデル × BC マッピング) で検出された ADR 判断必要事項 7 件を 1 本の ADR に集約する。依存方向違反 2 ケースを Subscriber 経路に統一して解消し、Subscriber 共通インターフェース基底を `crier-subscriber-base` として cross-cutting infra に新設する。Schedule は Dispatch BC 一次定義 + events 経由参照、ProviderMessageIdentifier は Delivery / WebhookIngestion で別表現とする。Template コマンド名と TemplateVariable 系 events を論理モデル準拠に揃え、`TemplateCreated` 表記に統一する。本 ADR は ADR-010 §10-3 / §10-4 / §10-5 および ADR-009 §9-9 を補足する宣言型 ADR であり、対象 ADR を supersede しない。

# ステータス
提案済み

# コンテキスト

ADR-009 で 27 サービス分解を確定し、ADR-010 で「monorepo + Cabal multi-package + BC ごとモデル独立 + Shared Kernel (中粒度) + 送信 BC events 公開 + 受信 BC ACL 翻訳 + サイドカー観測性」が確定した。これらの確定後に行った整合チェック (T9 Event × ACL マトリクス、T10 論理モデル × BC マッピング) で `docs/reviews/event-acl-matrix.md` および `docs/reviews/logical-vs-bc-mapping.md` に合計 17 件の不整合・要追記項目が検出された。

検出 17 件のうち、表記揺れ・設計書 typo 修正・既存 ADR 内で完結する fixup 等の 10 件は設計書修正タスクで吸収可能だが、以下の 7 件は ADR-010 / ADR-009 の本文または依存方向ルールに直接影響するため ADR レベルでの判断が必要となった。

1. ADR-010 §10-5 依存方向ルールに対する違反 2 ケース (Dispatch BC が Delivery EventStore に直接 append、WebhookIngestion handler が SuppressionList コマンドを直接発行)
2. Subscriber 共通インターフェース (handle / eventIdentifier 冪等性 / expectedVersion 楽観的並行制御) の所在
3. Schedule 値オブジェクトの所在 (ADR-010 §10-3 範囲外、複数 BC 利用)
4. ProviderMessageIdentifier の所在 (Delivery BC と WebhookIngestion BC で利用、ADR-010 §10-3 範囲外)
5. Template コマンド名の論理モデル / BC 設計書の不一致 (Create / AddVariable vs Initialize / UpdateDraft)
6. TemplateVariable 系 events (TemplateVariableAdded / Removed / Updated) の Published Language 化未確定
7. Template events の論理モデル `TemplateCreated` と BC 設計書 `TemplateInitialized` の表記揺れ

これら 7 件は相互に関連 (Subscriber 共通インターフェース所在 → 横断インフラ追加 / Schedule 所在 → ACL 翻訳ルール / Template events 公開化 → Subscriber 購読範囲) するため、1 本の ADR に集約する判断が妥当である。

主な検討対象と考慮した代替案:

1. **集約粒度**: ADR を 3 本に分割 (依存方向 / Template / Shared Kernel) / 1 本に集約 / ADR-010 を Errata で直接 Edit。3 本分割は各 ADR が小規模になり相互参照が複雑化、Errata 編集は ADR-001 / ADR-002 を ADR-009 が部分上書き宣言した前例 (ADR-009 §9-6) と整合しない。本 ADR では 1 本集約 + ADR-010 / ADR-009 への補足宣言形式を採用する。
2. **依存方向違反の解消方針 (ケース A / B)**: Dispatch BC が他 BC EventStore に append する例外を ADR で承認 / Subscriber 経路で受信側 BC に責務移譲 / 受信側 BC に専用 handler を新設。例外承認は ADR-010 §10-5 の機械検査 (cabal `build-depends`) 方針と矛盾する。専用 handler 新設は ADR-009 §9-7 のサービス棚卸しを再変更する規模になる。Subscriber 経路統一は既存の 11 Subscriber 設計を維持しつつ依存方向を保てる。
3. **Subscriber 共通インターフェースの所在**: Shared Kernel に集約 / 横断インフラ層に新規 package / 各 BC で個別実装。Shared Kernel は値オブジェクト中心 (ADR-010 §10-3) でインフラ的な基底を含めると Kernel の意義が崩れる。各 BC 個別実装は冪等性 / 楽観的並行制御の重複実装を生む。横断インフラ層の新規 package が責務上自然である。
4. **Schedule の配置**: Shared Kernel 化 / Dispatch BC 一次定義 + events 経由 / 全利用 BC で独自定義。Shared Kernel 化は variant が Dispatch BC 文脈に依存し CallerSnapshot 方式 (ADR-010 §10-2) と整合しない。各 BC 独自定義は Schedule の構造同期コストが拡散する。Dispatch BC 一次定義 + Delivery BC の ACL 翻訳が依存方向ルール (ADR-010 §10-5) に整合する。
5. **ProviderMessageIdentifier の配置**: Shared Kernel に格上げ / BC ごと独自定義 / 文字列のまま受信側で組み立て。Shared Kernel 格上げは ADR-010 §10-3 の中粒度方針を広粒度化させる。文字列扱いは型安全性を弱める。Delivery / WebhookIngestion で別表現 (variant が外部プロバイダ依存) としたうえで Delivery BC の ACL で翻訳する形が自然である。
6. **Template events 公開化**: Variable 系 events を Published Language 化 / 非公開のまま ReadRepository.find で同期参照 / 部分公開。Dispatch BC の `template-snapshot.md` が Variable 系 events からの射影を前提にしている (T10 §2 の論点) ため非公開維持はできない。部分公開は購読側 ACL の整合性破壊リスクを残す。3 variant 全公開が整合する。

# 決定

## 11-1. 依存方向ルールの実装明確化 (ADR-010 §10-5 違反 2 ケースの解消)

T9 マトリクス §要修正 1・要修正 2 で検出された依存方向違反 2 ケースを以下の方針で解消する。両ケースとも「自 BC events 発行のみ」「他 BC events 購読側の Subscriber が受信 BC EventStore に append」の経路に統一する。

### ケース A: Dispatch BC が Delivery EventStore に直接 append する経路の解消

**現状**: `delivery/acl.md` §MessageDispatchExpanded 節は「Dispatch BC の `dispatch-validation-expansion-service` が本 BC の `MessageEventStore.appends` を介して `MessageInitialized` event を生成する責務を持つ」と記述。これは ADR-010 §10-5 の依存方向ルール (`crier-dispatch-{*}` は `crier-delivery-domain` / `crier-delivery-infra` に依存禁止) と矛盾する。

**修正方針**: Dispatch BC の `dispatch-validation-expansion-service` は `MessageDispatchExpanded` event を Dispatch BC の events として **発行のみ** 行う。本 event の payload に `expandedMessages: [Message]` (展開後 Message の構造一覧) を含めて Published Language 化する。Delivery BC の `message-enqueue-subscriber` は Dispatch BC events `MessageDispatchExpanded` を購読し、自 BC の `MessageEventStore.appends` で `MessageInitialized` event を生成する。Dispatch BC は Delivery BC の domain / infra に依存しない。

### ケース B: WebhookIngestion handler が SuppressionList コマンドを直接発行する経路の解消

**現状**: `webhook-ingestion/normalized-events.md` 後段表は「`email-webhook-handler-subscriber` (WebhookIngestion BC 帰属) が `EmailSpamReported` 受信時に SuppressionList の `AddSuppressionEntry` を直接発行する」と記述。これは WebhookIngestion BC が SuppressionAndOptOut BC の domain (`crier-suppression-and-opt-out-domain`) に依存することを意味し、ADR-010 §10-5 違反。

**修正方針**: WebhookIngestion BC の `email-webhook-handler-subscriber` は `EmailSpamReported` event を WebhookIngestion BC の正規化 events として **発行のみ** 行う。SuppressionAndOptOut BC の `suppression-list-auto-update-subscriber` を拡張し、WebhookIngestion BC events `EmailSpamReported` を購読対象に追加する。同 Subscriber が自 BC の SuppressionList 集約に対して `AddSuppressionEntry` を発行する。WebhookIngestion BC は SuppressionAndOptOut BC の domain に依存しない。

### 共通方針

両ケースとも「送信 BC は events を発行するのみ。受信 BC の Subscriber が自 BC EventStore に append する」の一方向経路に統一する。Dispatch / WebhookIngestion ともに自 BC の `crier-{bc}-events` を Published Language として公開し、受信側 BC が `crier-{bc}-acl` で翻訳した後、自 BC の Decider / EventStore に対して書き込む。

## 11-2. Subscriber 共通インターフェースを cross-cutting/subscriber-base に集約する

T10 §8 で検出された「Subscriber 共通インターフェース (handle / eventIdentifier 冪等性 / expectedVersion 楽観的並行制御) の所在が未確定」に対し、横断インフラ層に新規 cabal package `crier-subscriber-base` を追加する。

### 物理配置

`packages/cross-cutting/subscriber-base/` に cabal package `crier-subscriber-base` を新設する。本 package は以下を提供する。

- Subscriber 共通インターフェース (handle / handles / eventIdentifier ベースの冪等性 / expectedVersion ベースの楽観的並行制御) の基底定義
- Pub/Sub envelope 受信 → DomainEvent 復元の共通フレームワーク
- Subscriber 用テストヘルパ (mock EventStore / mock EventBus)

### Shared Kernel と分離する理由

Shared Kernel (`crier-kernel`) は ADR-010 §10-3 で値オブジェクト中心 (識別子 / Instant / Channel / ValidationError / I18n) として確定済み。Subscriber 共通インターフェースはインフラ的な基底 (Pub/Sub envelope 解釈・冪等性ストア参照・EventStore append) を含むため、Shared Kernel に格上げすると Kernel の中粒度方針が崩れる。横断インフラ層 (cross-cutting) に分離して位置付ける。

### 全 11 Subscriber が継承する

ADR-009 §9-7 の Subscriber 11 種 (内 1 種は横断インフラの `audit-log-record-subscriber`、残る 10 種は 6 BC のいずれかに帰属) すべてが `crier-subscriber-base` に依存し、`build-depends` に同 package を含む。WebhookIngestion BC 帰属の `email-webhook-handler-subscriber` / `sms-webhook-handler-subscriber` も同様に依存する。

### ADR-010 §10-5 cabal package 数の更新

ADR-010 §10-5 で確定した cabal package 数 52 (kernel 1 + 横断 executable 2 + BC × 4 = 24 + executable 25) に対し、本 ADR §11-2 で `crier-subscriber-base` を追加するため横断 package 数が 2 → 3 となり、cabal package 数は **52 → 53** に増加する。

> **Note (2026-05-09 追記、 ADR-013 連動)**: `crier-subscriber-base` の cross-cutting 配置と Subscriber 共通インターフェース所在は **維持** (ADR-013 §13-1 で横断 4 packages の 1 つとして残置)。 cabal package 数は ADR-013 §13-5 で **52 → 53 → 10** に再更新 (BC × 4 lib 分割を BC × 1 lib に collapse + UC/Sub exe 33 を BC main cabal 内 executable stanza に集約したため)。 全 13 deployable Subscriber binary (10 BC sub + 1 横断 audit-log + 2 webhook handler subscribers) は `crier-subscriber-base` に依存する方針も維持 (横断 audit-log は cross-cutting cabal package、 残 12 は所属 BC main cabal package 内 executable stanza として `crier-subscriber-base` を build-depends に列挙)。

## 11-3. Schedule の配置を Dispatch BC 一次定義 + events 経由に確定する

T10 §7 で検出された「Schedule (scheduledAt / timezone / latestAcceptableAt) が複数 BC で利用されるが Shared Kernel 範囲外、所在ルール未確定」に対し、以下を決定する。

### Dispatch BC で一次定義する

Schedule は `crier-dispatch-domain` (`packages/dispatch/domain/`) で一次定義する。MessageDispatch 集約の `schedule` フィールドの型として位置付ける。論理モデル `domains/common.md` §スケジュール の定義に整合させる。

### Published Language 経由で他 BC に提供する

Dispatch BC events `MessageDispatchReceived` の payload に Schedule (scheduledAt / timezone / latestAcceptableAt) を含めて Published Language として公開する。Delivery BC が Schedule を参照する場合 (例: `MessageScheduled` 状態の `latestAcceptableAt` 判定) は、`crier-delivery-acl` で `crier-dispatch-events` 経由の Schedule snapshot を受領する経路をとる。

### Shared Kernel には含めない

ADR-010 §10-3 の Shared Kernel 範囲 (識別子 / Instant / Timeline / Channel / ValidationError / I18n) は本 ADR で **維持** する。Schedule を Shared Kernel に格上げしない。理由は Schedule の variant が Dispatch BC のキャンセル文脈・遅延配信文脈に依存し、CallerSnapshot 方式 (ADR-010 §10-2) と整合する形で「BC ごとに必要分のみを抜き出す」運用が自然なため。

### 派生する設計書修正タスク

Delivery BC の `delivery/caller-snapshot.md` (現状は CallerSnapshot のみ記載) に Schedule snapshot に相当する記述を追加する設計書修正タスクは別タスクで実施する。`delivery/acl.md` §Dispatch BC events 翻訳節に Schedule 受信規則を追記する設計書修正タスクも別途実施する。本 ADR §11-1 連動修正には含めない。

## 11-4. ProviderMessageIdentifier を Delivery / WebhookIngestion で別表現として独立定義する

T10 §9 で検出された「ProviderMessageIdentifier が Delivery BC と WebhookIngestion BC で利用されるが、Shared Kernel に含めるか BC ごと独自にするかが未確定」に対し、以下を決定する。

### Delivery BC と WebhookIngestion BC で別表現として独立定義する

- **Delivery BC**: `crier-delivery-domain` で送信時の外部識別子型として定義する。Message 集約の `deliveryAttempts.providerMessageIdentifier` フィールドの型として参照される。variant は ADR-003 / ADR-004 / ADR-009 で確定済みのプロバイダ (SendGrid / Plivo / FCM / APNs / LINE / Slack) 単位の文字列識別子。
- **WebhookIngestion BC**: `crier-webhook-ingestion-events` で受信時の正規化型として定義する。外部プロバイダ Webhook payload からの正規化結果として `EmailWebhookEvent` / `SmsWebhookEvent` の payload に含まれる。

### 翻訳責任は Delivery BC の ACL が持つ

Delivery BC の `crier-delivery-acl` (`packages/delivery/acl/`) で WebhookIngestion BC events の `ProviderMessageIdentifier` を Delivery BC の `ProviderMessageIdentifier` に翻訳する責務を持つ。`delivery/acl.md` §WebhookIngestion BC events 節に翻訳ルールを記述する設計書修正タスクは別タスクで実施する。

### Shared Kernel には含めない

ADR-010 §10-3 の Shared Kernel 範囲は本 ADR で **維持** する。ProviderMessageIdentifier を Shared Kernel に格上げしない。理由は variant が外部プロバイダ仕様に強く依存するため、共有定義としてしまうと外部プロバイダ仕様変更が全 BC に波及する。

## 11-5. Template コマンド名統一 + TemplateVariable 系 events の Public Language 化 + TemplateCreated 表記統一

T10 §2 で検出された Template 関連の 3 つの不一致を以下で解消する。

### コマンド名を論理モデル準拠に統一する

論理モデル `domains/template.md` §コマンド の Template コマンド (Create / Activate / Archive / RevertToDraft / AddVariable / RemoveVariable / UpdateVariable) を一次とし、TemplateManagement BC `template-management/template.md` §Decider のコマンド表を同一名に揃える。BC 設計書側で使用されている `Initialize` / `UpdateDraft` 等の名称は廃止する。BC 設計書修正は別タスクで実施する (本 ADR §11-7 で連動宣言)。

### TemplateVariable 系 events を Published Language として公開する

論理モデル `domains/events.md` §テンプレートイベント の 7 variant のうち、TemplateManagement BC `template-management/events.md` 表に未記載の 3 variant (`TemplateVariableAdded` / `TemplateVariableRemoved` / `TemplateVariableUpdated`) を `template-management/events.md` の Published Language 表に追加する。各 variant の payload は `variable: TemplateVariable` および `name: 文字列` (削除時) を含む。

`audit-log-record-subscriber` の購読対象 events に上記 3 variant を追加する。Dispatch BC の `dispatch-validation-expansion-service` は Template の現在状態を `TemplateReadRepository.find` で同期取得する経路を **維持** し、events 購読には移行しない。Variable 系 events の購読は AuditLogger 用途に限定する。

### TemplateCreated 表記に統一する

論理モデル `domains/events.md` §テンプレートイベント の `TemplateCreated` を一次表記とし、BC 設計書 `template-management/events.md` / `template-management/template.md` / `template-management/README.md` の `TemplateInitialized` 表記を `TemplateCreated` に統一する。BC 設計書修正は別タスクで実施する (本 ADR §11-7 で連動宣言)。

### CallerInitialized との表記方針差

CallerManagement BC の `CallerRegistered` (論理モデル) → `CallerInitialized` (BC 設計書) の rename は ADR レベルで未確定 (T10 §1 は別 PR / ADR で扱う対象)。本 ADR では Template に関する表記統一のみを決定する。

## 11-6. ADR-010 / ADR-009 への補足宣言

ADR-009 §9-6 が ADR-001 §2 を部分上書きしたのと同形式で、本 ADR は以下を補足する。各対象 ADR は supersede しない。

### ADR-010 §10-3 (Shared Kernel 範囲) への補足

Shared Kernel 範囲は ADR-010 §10-3 の中粒度 (識別子 / Instant / Timeline / Channel / ValidationError / I18n) を **維持** したうえで、横断インフラ層に新規 `crier-subscriber-base` package を追加する (本 ADR §11-2)。Schedule / ProviderMessageIdentifier は Shared Kernel に **含めない** ことを本 ADR で再確認する (本 ADR §11-3 / §11-4)。

### ADR-010 §10-4 (ACL 配置 / Published Language) への補足

Schedule の所在を「Dispatch BC 一次定義 + events 経由」に確定する (本 ADR §11-3)。ProviderMessageIdentifier の所在を「Delivery / WebhookIngestion で別表現として独立定義 + Delivery BC ACL で翻訳」に確定する (本 ADR §11-4)。これらは ADR-010 §10-4 の「送信 BC が events を Published Language として公開し、受信 BC 内 ACL で翻訳」原則の具体適用例として位置付ける。

### ADR-010 §10-5 (依存方向ルール) への補足

ADR-010 §10-5 の依存方向ルール表 (cabal `build-depends` で表現、CI で検査) は本 ADR で **維持** する。Subscriber が他 BC events を購読して自 BC EventStore に append する経路は本 ADR §11-1 で明確化する (Dispatch / WebhookIngestion ともに自 BC events 発行のみ、受信側 BC の Subscriber が自 BC EventStore に append)。cabal package 数は §11-2 で 52 → 53 に更新する。

### ADR-009 §9-9 (イベントフロー図) への補足

ADR-009 §9-9 のシーケンス図中の `MessageQueued` を `MessageEnqueued` に統一する。設計書修正タスクで実施する (本 ADR §11-7 で連動宣言)。Delivery BC events の Published Language は `MessageEnqueued` を一次名とし、`MessageQueued` は使用しない (T9 マトリクス §要修正および T10 §4 と整合)。

### 対象 ADR のステータス

ADR-010 のステータス「提案済み」、ADR-009 のステータス「提案済み」をそれぞれ維持する。本 ADR は両 ADR を supersede しない。

> **Note (2026-05-09 追記、 ADR-013 連動)**: 本節 §11-6 で補足した ADR-010 §10-3 / §10-4 / §10-5 および ADR-009 §9-9 は、 さらに ADR-013 §13-6 で再上書きされた (BC = 1 cabal package collapse、 events を BC main lib 内 module 化、 layer 違反検査を hlint custom rule に移行、 cabal package 数 53 → 10、 deployable Cloud Run binary 27 → 35)。 本 ADR-011 自体の補足内容 (§11-1 Subscriber 経路統一 / §11-3 Schedule / §11-4 ProviderMessageIdentifier / §11-5 Template) は ADR-013 でも **維持** されている。

## 11-7. 派生する設計書修正タスクの宣言

本 ADR の発行と連動して以下の設計書修正タスクを実施する。これらは別タスクで実行し、本 ADR 自体は決定の宣言のみを担う。

### ADR-009 §9-9 シーケンス図の修正

ADR-009 §9-9 イベントフロー図 (sequenceDiagram) 内の `MessageQueued` を `MessageEnqueued` に修正する。ADR-009 §備考の「変更点」欄に「2026-05-09: ADR-011 §11-7 連動でシーケンス図の MessageQueued を MessageEnqueued に修正」と追記する。

### TemplateManagement BC 設計書の修正

`template-management/events.md` / `template-management/template.md` / `template-management/README.md` を本 ADR §11-5 の決定 (コマンド名統一 / TemplateVariable 系 events 追加 / TemplateCreated 表記統一) に揃える。`subscribers/audit-log-record.md` の購読 events 表に TemplateVariable 系 3 variant を追加する。

### Delivery BC 設計書の修正

`delivery/acl.md` §MessageDispatchExpanded 節の「Dispatch BC が Delivery EventStore に直接 append する」記述を本 ADR §11-1 ケース A の方針 (Subscriber 経路統一) に書き換える。`delivery/acl.md` §Dispatch BC events 節に Schedule 受信規則 (本 ADR §11-3 由来) を追加する。`delivery/acl.md` §WebhookIngestion BC events 節に ProviderMessageIdentifier 翻訳ルール (本 ADR §11-4 由来) を追加する。

### SuppressionAndOptOut BC 設計書の修正

`suppression-and-opt-out/acl.md` に翻訳ルール 4 (WebhookIngestion BC events `EmailSpamReported` の購読、本 ADR §11-1 ケース B 由来) を追加する。`suppression-list-auto-update-subscriber` の購読 events 一覧に WebhookIngestion BC events `EmailSpamReported` を追加する設計書修正を `subscribers/suppression-list-auto-update.md` に対して行う。

### Dispatch BC 設計書の修正

`dispatch/events.md` §MessageDispatchExpanded の payload に `expandedMessages: [Message]` を追加する記述を行う (本 ADR §11-1 ケース A 由来)。

# 影響

## Positive

- ADR-010 §10-5 依存方向ルール違反 2 件 (T9 §要修正 1・要修正 2) が Subscriber 経路統一で解消し、cabal `build-depends` の機械検査で違反検出可能になる。`crier-dispatch-*` が `crier-delivery-domain` / `crier-delivery-infra` に依存しないこと、`crier-webhook-ingestion-*` が `crier-suppression-and-opt-out-domain` に依存しないことが CI で assert 可能となる。
- Subscriber 共通インターフェース (handle / eventIdentifier 冪等性 / expectedVersion 楽観的並行制御) が `crier-subscriber-base` に集約され、全 11 Subscriber + 2 Webhook handler の冪等性 / 楽観的並行制御の実装が一元化する。
- Schedule / ProviderMessageIdentifier の所在が確定し、BC 跨ぎ参照時の翻訳責任 (受信 BC の ACL) が明確化する。
- Template コマンド名と events の Published Language が論理モデル準拠に統一され、Decider と Published Language の両軸で整合する。Dispatch BC の `template-snapshot.md` の Variable 系 events 射影記述が機能する状態になる (T10 §2 で検出された ACL 翻訳成立不能の懸念が解消)。
- ADR-009 §9-9 のシーケンス図の event 表記が `MessageEnqueued` に統一され、Delivery BC events の Published Language との整合が取れる。
- ADR を 1 本に集約したことで、T9 / T10 整合チェック由来の判断事項を一箇所で参照できる。

## Negative

- cabal package 数が 52 → 53 に増加する (cross-cutting/subscriber-base 追加分)。ADR-010 §10-5 の cabal package 数 assert (`count(packages) == 52`) を 53 に更新する必要がある。
- Schedule を Dispatch BC 一次定義としたため、Delivery BC が Schedule を参照する場合は ACL 経由になり翻訳コードが必要になる。直接参照していた仮実装と比較して翻訳ロジックが増える。
- TemplateVariable 系 events (3 variant) を Published Language 化したため、`crier-template-management-events` の互換性管理対象が 4 → 7 に増加する。envelope バージョニング・JSON Schema 明示は別 ADR (ADR-010 §後続項目) で扱う。
- Template コマンド名統一に伴い BC 設計書 4 ファイル (`template-management/events.md` / `template-management/template.md` / `template-management/README.md` / `subscribers/audit-log-record.md`) の更新が必要。本 ADR §11-7 連動で別タスク実施。
- ケース A の方針変更 (Dispatch BC events `MessageDispatchExpanded` payload に `expandedMessages: [Message]` を含める) により、events payload size が増大する。1 Dispatch から N Message への展開数 N が大きい場合、Pub/Sub message size 上限 (10 MiB) への近接リスクが上がる。N の上限は別途観測性ダッシュボードで監視する設計書修正タスクで対応する。
- ケース B の方針変更により `suppression-list-auto-update-subscriber` の購読 events が 1 系統 (Delivery `MessageBounced`) から 2 系統 (Delivery `MessageBounced` + WebhookIngestion `EmailSpamReported`) に増加する。Pub/Sub subscription / フィルタ式の管理対象が増える。
- ADR-010 / ADR-009 を本 ADR が補足する形になり、ADR 群を読む際は本 ADR を併読する必要がある。ADR 単体読了時の不整合は本 ADR §11-6 の補足宣言節および §11-7 のフォローアップ脚注追加で吸収する。

# コンプライアンス

各決定の順守を以下の方法で確認する。

| 決定 | 確認方法 | 自動化可否 |
|---|---|---|
| §11-1 ケース A 依存方向 (Dispatch BC は Delivery infra に依存しない) | cabal `build-depends` 検査で `crier-dispatch-{*}` が `crier-delivery-domain` / `crier-delivery-infra` に依存しないことを CI で assert | 自動 |
| §11-1 ケース B 依存方向 (WebhookIngestion BC は SuppressionAndOptOut domain に依存しない) | cabal `build-depends` 検査で `crier-webhook-ingestion-{*}` が `crier-suppression-and-opt-out-domain` に依存しないことを CI で assert | 自動 |
| §11-1 Subscriber 経路統一 (送信 BC は events 発行のみ、受信 BC の Subscriber が自 BC EventStore に append) | `delivery/acl.md` §MessageDispatchExpanded / `suppression-and-opt-out/acl.md` 翻訳ルール 4 の記述存在を grep で確認、Subscriber 実装の `appends` 呼出先が自 BC EventStore のみであることを CI で hlint 検査 | 半自動 |
| §11-2 cross-cutting/subscriber-base 採用 | Terraform / cabal で `crier-subscriber-base` package 存在を assert、全 Subscriber executable の `build-depends` に同 package を含むことを CI で検査 | 自動 |
| §11-2 cabal package 数 53 | CI で `cabal.project` の `packages:` 列挙数 = 53 を assert (ADR-010 §10-5 の 52 から本 ADR §11-2 で 53 に更新) | 自動 |
| §11-3 Schedule 配置 (Dispatch BC 一次定義) | `crier-dispatch-domain/src/` 内の Schedule 型定義の存在、`crier-delivery-domain/src/` 内に Schedule 型がないことを CI で grep 検査 | 自動 |
| §11-3 Schedule events 経由参照 | `dispatch/events.md` §MessageDispatchReceived payload に `schedule` フィールドが含まれること、`delivery/acl.md` §Dispatch BC events 節に Schedule 受信規則が記述されることを設計書 grep で検査 | 自動 |
| §11-4 ProviderMessageIdentifier (Delivery / WebhookIngestion 別定義) | `crier-delivery-domain` および `crier-webhook-ingestion-events` の両 package で別型として定義されていること、`crier-kernel` で定義されていないことを CI で hlint 検査。`delivery/acl.md` に翻訳ルールがあることを手動レビュー | 半自動 |
| §11-5 Template コマンド名 | `template-management/template.md` §Decider のコマンド表に Create / Activate / Archive / RevertToDraft / AddVariable / RemoveVariable / UpdateVariable の 7 variant が含まれること、`Initialize` / `UpdateDraft` の表記が含まれないことを grep で検査 | 自動 |
| §11-5 TemplateVariable 系 events 公開化 | `template-management/events.md` の Published Language 表に TemplateVariableAdded / TemplateVariableRemoved / TemplateVariableUpdated の 3 variant が含まれること、`subscribers/audit-log-record.md` の購読 events 表にも同 3 variant が含まれることを grep で検査 | 自動 |
| §11-5 TemplateCreated 表記統一 | `template-management/events.md` / `template-management/template.md` / `template-management/README.md` に `TemplateInitialized` 表記が含まれず `TemplateCreated` 表記に統一されていることを grep で検査 | 自動 |
| §11-6 ADR-010 / ADR-009 補足の整合性 | レビュー時に本 ADR §11-6 への参照が ADR-010 §10-3 / §10-4 / §10-5 および ADR-009 §9-9 の脚注で言及されていることを確認 (本 ADR §備考のフォローアップタスクで脚注追加を必須化) | 手動 |

逸脱が必要な場合は別 ADR を起こし、本 ADR の該当決定の「破棄」または「上書き」を明示する。

# 備考

- 著者: lihs
- 承認日: 未確定 (ステータス: 提案済み)
- 承認者: 未確定
- 最終更新日: 2026-05-09
- 変更点: 初版作成
- 2026-05-09: ADR-013 連動で §11-2 / §11-6 を上書き (cabal package 数 52 → 53 → 10、 §11-6 補足対象である ADR-010 §10-3 / §10-4 / §10-5 / ADR-009 §9-9 は ADR-013 で再上書き済み)。 ステータス supersede なし。

## フォローアップタスク

1. **ADR-010 §10-3 への脚注追加**: 「Shared Kernel 範囲は維持し、横断インフラ層に `crier-subscriber-base` を追加 (ADR-011 §11-2)。Schedule / ProviderMessageIdentifier は Shared Kernel に含めない (ADR-011 §11-3 / §11-4)」の脚注を追記する。ADR-010 のステータスは「提案済み」を維持し supersede しない。
2. **ADR-010 §10-4 への脚注追加**: 「Schedule の所在は Dispatch BC 一次定義 + events 経由 (ADR-011 §11-3)、ProviderMessageIdentifier の所在は Delivery / WebhookIngestion 別表現 (ADR-011 §11-4)」の脚注を追記する。
3. **ADR-010 §10-5 への脚注追加**: 「依存方向ルールは維持。Subscriber 経路統一による違反 2 ケースの解消は ADR-011 §11-1。cabal package 数は 52 → 53 (ADR-011 §11-2)」の脚注を追記する。
4. **ADR-009 §9-9 シーケンス図の修正**: シーケンス図中の `MessageQueued` を `MessageEnqueued` に修正する。ADR-009 §備考の「変更点」欄に「2026-05-09: ADR-011 §11-7 連動でシーケンス図の MessageQueued を MessageEnqueued に修正」と追記する。ADR-009 のステータスは「提案済み」を維持し supersede しない。
5. **CLAUDE.md の Repository Status 更新**: ADR-011 で Shared Kernel 範囲・依存方向ルール・Subscriber 共通インターフェースの構造補強が完了した旨を 1 文追記する。実装層は依然未着手のため Repository Status の他記述は維持する。
6. **設計書修正タスク** (本 ADR §11-7 連動): TemplateManagement / Delivery / SuppressionAndOptOut / Dispatch の各 BC 設計書を本 ADR の決定に揃える。詳細は §11-7 を参照。

## 後続 ADR で扱う項目 (本 ADR の対象外)

- Haskell OpenTelemetry SDK / OTLP exporter ライブラリ選定 (ADR-010 §後続項目を継承)
- 観測性 SLI / SLO 数値設計 (27 サービス共通の SLO、エラー率閾値、レイテンシ目標)
- `crier-{bc}-events` の互換性方針 (envelope バージョニング、JSON Schema 明示、optional フィールド追加可、必須フィールド削除不可、enum variant 追加可)
- BC ごと domain library の test 戦略 (hspec / QuickCheck / property-based testing の使い分け)
- CallerRegistered → CallerInitialized 名称変更の論理モデル / BC 設計書の整合 (T10 §1 で検出、本 ADR §11-5 では Template に関する表記統一のみを扱い、Caller の表記方針は別 PR / ADR で対応)
- ケース A の `MessageDispatchExpanded` payload size 上限と Pub/Sub message size 上限の整合 (1 Dispatch から N Message への展開数 N の上限値、観測性ダッシュボードでの監視)
