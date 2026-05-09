# Caller snapshot (CallerManagement BC からの ACL 経由参照モデル)

# コンテキスト

- 本ファイルは SuppressionAndOptOut BC が CallerManagement BC から ACL 経由で取得する Caller の参照モデル (snapshot) を定義する。
- 権威集約は CallerManagement BC が所有する。本 BC は権威集約を直接参照せず、自 BC の `acl.md` で翻訳した snapshot のみを保持する (ADR-010 §10-2 / §10-4)。
- 本 BC が必要とする Caller 情報は **List 所有者の識別** のみであるため、snapshot は CallerIdentifier のみを保持する最小型となる。

# 用途

| 場面 | 用途 |
|---|---|
| SuppressionListIdentifier の構成 | (caller, channel) 複合鍵の `caller` 部分 |
| OptOutListIdentifier の構成 | (caller, channel) 複合鍵の `caller` 部分 |
| ReadRepository 検索 | `Criteria.caller` で当該 Caller 配下のリストを列挙 (Caller アーカイブ連鎖の対象抽出に利用) |
| EventBus payload | 本 BC events (`SuppressionListInitialized` / `OptOutListInitialized` 等) の `aggregateIdentifier` 配下に間接保持 |

# Caller snapshot

CallerManagement BC からの ACL 経由参照モデル。本 BC では List 所有者の識別子のみを保持する。

| フィールド名 | 論理名 | 型 | 保持数 | 備考 |
| - | - | - | - | - |
| identifier | 識別子 | CallerIdentifier | 1 | 唯一のフィールド。本 BC は所有者の識別以外の情報 (Active 状態 / WebhookSigningSecret / serviceAccountEmail 等) を保持しない |

## 不変条件

- `identifier` は ADR-009 §9-7 の CallerManagement BC が一次保持する Caller 集約の識別子と等価でなければならない (一意性は CallerManagement BC が保証)。
- 本 BC は snapshot の生成 / 更新を行わず、必要な箇所で `CallerIdentifier` の値をそのまま参照する。snapshot 自体の永続化レコードは持たず、本 BC 内の集約 (SuppressionList / OptOutList) のフィールドおよび events 内に埋め込まれる形で保持される。

## 振る舞い

snapshot は値オブジェクトとして等値比較のみを提供する。

| メソッド名 | 引数 | 戻り値 | 区分 | 事前条件 | 事後条件 | 説明 |
| - | - | - | - | - | - | - |
| equals | other: Caller snapshot | 真偽値 | クエリ | - | - | `identifier` の同一性 |

# 元 BC との対応関係

| 項目 | CallerManagement BC の権威集約 | 本 BC の snapshot |
|---|---|---|
| 識別子 | `Caller.identifier: CallerIdentifier` | 全フィールド (`identifier`) として保持 |
| 状態 (Active / Suspended / Revoked / Archived) | `Caller.state: CallerState` | **保持しない** (本 BC は状態判定を行わない) |
| serviceAccountEmail | `Caller.serviceAccountEmail` | **保持しない** (PII で本 BC の責務外) |
| Webhook 設定 | `Caller.webhook` | **保持しない** (本 BC では Webhook 通知を行わない) |

# Active 状態判定の方針

本 BC は Caller の Active / Archived 状態を `caller-snapshot.md` 上で直接判定しない。理由:

- 本 BC への新規エントリ追加 (`AddSuppressionEntry` / `AddOptOutEntry`) は内部 Subscriber 経由で発火する。元イベント (`MessageBounced`) を発生させた Message が「アーカイブされていない Caller」配下であることは、Delivery BC / Dispatch BC 側で保証される。
- Caller アーカイブ後の新規エントリ追加ガード (Caller がアーカイブ済みの集約に対する `AddSuppressionEntry` / `AddOptOutEntry` の拒否) は ADR-006 §8 の SystemAutomatic 経路 Subscriber/Job の責務とする。本 BC の集約および snapshot では責務を負わない。
- Caller アーカイブ連鎖 (`CallerArchived` → `ArchiveList`) の起点は CallerManagement BC events の購読 (`acl.md` 参照) であり、Caller の状態を本 BC の snapshot として持ち回る必要はない。

# 永続化方針

本 snapshot は独立した ReadModel コレクションを持たない。`CallerIdentifier` 値が以下の場所に埋め込まれる形で間接保持される。

| 保持場所 | 形式 |
|---|---|
| SuppressionList 集約の `identifier.caller` | 集約識別子の構成要素 |
| OptOutList 集約の `identifier.caller` | 集約識別子の構成要素 |
| 本 BC events の payload (`SuppressionListInitialized.caller` / `OptOutListInitialized.caller`) | 初期化イベントの引数 |

# ACL での生成

CallerManagement BC からの events 受信時、本 BC は `acl.md` の翻訳ルールに従い snapshot を生成する。詳細は `acl.md` の `CallerArchived` 翻訳ルールを参照。

| 元 event (CallerManagement BC) | 本 BC での扱い |
|---|---|
| CallerArchived | event.aggregateIdentifier (= CallerIdentifier) を `ReadRepository.search(Criteria.caller=...)` の引数に直接渡す。snapshot の永続化は不要 |

# 関連

- ADR-010 §10-2: BC ごとモデル独立、他 BC の snapshot は最小情報のみ
- ADR-010 §10-4: 受信 BC ACL ルール
- 内部 ACL: `acl.md` (本 BC 受信側の翻訳ルール)
- 元 BC 集約: `../caller-management/caller.md` (CallerManagement BC の Caller 集約定義、ADR-009 §9-7)
