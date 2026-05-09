# Events (Published Language)

# コンテキスト

- SuppressionAndOptOut BC が公開する DomainEvent の仕様
- 他 BC および横断 Subscriber が購読する際の Published Language として機能
- ADR-010 §10-4 に従い、本ファイルが本 BC の対外契約となる
- 本 BC は SuppressionList / OptOutList の 2 集約を持つため、それぞれに対応する events 系列を 2 系統持つ

# DomainEvent 一覧

## SuppressionListEvent

`aggregateIdentifier` の型は `SuppressionListIdentifier` で固定。論理モデル (`../../domains/events.md` §サプレッションリストイベント) と整合。

| Event | 発生条件 | 主な引数 | 購読側 |
|---|---|---|---|
| SuppressionListInitialized | NoList → Active (初回 `AddSuppressionEntry` の連鎖。`SuppressionEntryAdded` と同時発行) | caller (CallerIdentifier), channel (Channel), occurredAt | audit-log-record-subscriber |
| SuppressionEntryAdded | Active 状態でのエントリ追加 | address (Address), reason (SuppressionReason), source (SuppressionSource), occurredAt | audit-log-record-subscriber |
| SuppressionListArchived | Active → Archived (Caller アーカイブ連鎖時に発行) | occurredAt | audit-log-record-subscriber |
| SuppressionEntryPurged | エントリ論理削除 (Tombstone、ADR-008) | addressDigest (文字列、SHA-256), purgeReason (PurgeReason), occurredAt | audit-log-record-subscriber |

## OptOutListEvent

`aggregateIdentifier` の型は `OptOutListIdentifier` で固定。論理モデル (`../../domains/events.md` §オプトアウトリストイベント) と整合。

| Event | 発生条件 | 主な引数 | 購読側 |
|---|---|---|---|
| OptOutListInitialized | NoList → Active (初回 `AddOptOutEntry` の連鎖。`OptOutEntryAdded` と同時発行) | caller (CallerIdentifier), channel (Channel), occurredAt | audit-log-record-subscriber |
| OptOutEntryAdded | Active 状態でのエントリ追加 | address (Address), source (OptOutSource), occurredAt | audit-log-record-subscriber |
| OptOutListArchived | Active → Archived (Caller アーカイブ連鎖時に発行) | occurredAt | audit-log-record-subscriber |
| OptOutEntryPurged | エントリ論理削除 (Tombstone、ADR-008) | addressDigest (文字列、SHA-256), purgeReason (PurgeReason), occurredAt | audit-log-record-subscriber |

> 注: `SuppressionEntryAdded` / `OptOutEntryAdded` の payload には `occurredAt` を別途持たせず `DomainEvent.occurredAt` で代用する (論理モデル `events.md` の注記に従う)。SuppressionEntry / OptOutEntry 値オブジェクト復元時には DomainEvent から `occurredAt` を引き当てる。

# 共通エンベロープ

すべての DomainEvent は以下の共通フィールドを持つ envelope に包んで発行する。

| フィールド名 | 論理名 | 型 | 保持数 | 備考 |
| - | - | - | - | - |
| eventIdentifier | イベント識別子 | EventIdentifier | 1 | 重複排除キー |
| aggregateIdentifier | 集約識別子 | SuppressionListIdentifier または OptOutListIdentifier | 1 | event 種別ごとに 2 系統 |
| aggregateType | 集約種別 | 文字列 | 1 | 固定値 `SuppressionList` または `OptOutList` |
| sequenceNumber | 集約内連番 | 整数 | 1 | 1 起点、楽観的並行制御に使用 |
| eventType | イベント種別 | 文字列 | 1 | 例: `SuppressionListInitialized` / `OptOutEntryAdded` |
| occurredAt | 発生時刻 | Instant | 1 | UTC |
| payload | ペイロード | (各 Event 固有の引数) | 1 | 上記 Event 一覧の引数 |

# 互換性方針

- 必須フィールドの削除・rename は破壊的変更とみなし ADR を必須とする。
- optional フィールドの追加は非破壊。
- enum variant の追加 (例: `SuppressionReason` への新 variant) は非破壊 (購読側は未知 variant を `Unknown` として扱える設計を要求)。
- payload 構造の意味変更 (例: 同名フィールドの単位変更) は破壊的変更。
- `addressDigest` のハッシュアルゴリズム変更 (SHA-256 → 別アルゴリズム) は破壊的変更で別 ADR を必須とする (ADR-008 で SHA-256 が確定済み)。

詳細な互換性管理 (envelope バージョニング、JSON Schema での明示) は別 ADR で確定する (ADR-010 §後続項目)。

# 内部 ACL からの参照

本 BC events を購読する他 BC の ACL 翻訳ルールは、購読側 BC の `acl.md` を参照する。本 BC の events 自体には他 BC への参照は含めない。

現状、本 BC events を直接購読する他 BC の業務 Subscriber はない (横断 `audit-log-record-subscriber` のみ)。Delivery BC の `message-enqueue-subscriber` 等が SuppressionList / OptOutList の状態を参照する場合は、events 購読ではなく `SuppressionListReadRepository.find` / `OptOutListReadRepository.find` 経由で同期取得する方式を採る (詳細は Delivery BC の設計書および `subscribers/message-enqueue.md` を参照)。

# PII 保持と Tombstone

`SuppressionEntryAdded` / `OptOutEntryAdded` の payload には `address` (PII) が平文で含まれる。

PII 消去は EventStore からの物理削除ではなく Tombstone Event の発行で行う:

- `SuppressionEntryPurged` / `OptOutEntryPurged` の payload には `addressDigest` (元 address の SHA-256 ハッシュ) と `purgeReason` のみを保持し、元 address は復元不可。
- `evolve` 関数が `addressDigest` を用いて `entries` 配列から該当 entry を filter する。
- 元 `*EntryAdded` event は EventStore に残存するが、ReadModel およびドメインの状態 (`State.fields.entries`) からは除外される。
- 監査ログ (`audit-log-record-subscriber`) は `addressDigest` および `purgeReason.note` (operator 入力) を平文保持し、元 address は記録対象外 (UC `operator-purge-suppression-entries.md` の事後条件参照)。

詳細は ADR-008 を参照。

# 関連

- ADR-005 §4: SuppressionList / OptOutList の DomainEvent 確定
- ADR-008: PII 消去フロー (Tombstone Event)
- ADR-009 §9-7: `audit-log-record-subscriber` (横断、購読側)
- ADR-010 §10-4: Published Language + 受信 BC ACL
- 論理モデル: `../../domains/events.md` §サプレッションリストイベント / §オプトアウトリストイベント
- 集約定義: `suppression-list.md` / `opt-out-list.md`
