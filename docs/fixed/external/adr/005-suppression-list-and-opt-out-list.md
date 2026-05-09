# タイトル
ADR-005: SuppressionList / OptOutList 集約のスコープ・識別子・永続化方式

SuppressionList 集約と OptOutList 集約を Caller スコープで独立した 2 集約として定義し、識別子は `(callerIdentifier, channel)` の複合鍵を採用する。永続化は ADR-001 で確定した EventStore + ReadModel の 2 系統パターンを踏襲する。本 ADR で確定するのは集約の数・識別子・永続化方式・コマンド/イベント名・PII 保持方針・Caller アーカイブ時の連鎖方針までとし、各集約のフィールド・不変条件・状態遷移の詳細スキーマは後続の domains 設計書で確定する。TTL 付きサプレッション、Caller の手動登録/削除 UI 詳細、チャネル横断のサプレッション、外部 ESP との同期、PII 消去フローの実装詳細は対象外で、必要時に別 ADR で確定する。

# ステータス
提案済み

# コンテキスト

`docs/fixed/internal/subscribers/suppression-list-auto-update.md` L77 が「SuppressionList 集約は本ドキュメント範囲外、別途定義予定」と明示している。`docs/fixed/internal/subscribers/message-enqueue.md` L144-146, L218, L226-227 は `SuppressionListReadRepository.contains(address)` および `OptOutListReadRepository.contains(address)` を参照する。`docs/fixed/internal/use-cases/expand-dispatch.md` L7, L120 は両集約のヒット判定を Message 個別の後続処理に委ねている。`docs/fixed/internal/acl/message/email.md` をはじめとする 5 チャネル分の ACL ドキュメントも SuppressionList を参照する。にもかかわらず `docs/fixed/internal/domains/` 配下に SuppressionList 集約および OptOutList 集約の定義は存在しない。

ADR-001「通知基盤 crier のベースアーキテクチャ」で Pure Event Sourcing + CQRS および Firestore EventStore + ReadModel パターンが確定済み。ADR-002 で実装言語 Haskell + Servant が確定済み。ADR-003 / ADR-004 で Email / SMS チャネルの送信プロバイダーと Webhook 受信パイプラインが確定済み。本 ADR-005 は実装着手前の Definition of Ready を満たすために、両集約のスコープと識別子と永続化方式を確定し、`subscribers/suppression-list-auto-update.md` L77 の「範囲外」宣言を吸収する。

検討した代替案 (集約の数と分割):

1. **SuppressionList と OptOutList の 2 集約 (採用)**: 既存の subscribers/use-cases ドキュメントで両者は別 ReadRepository / 別コマンド (`Suppress` vs `OptOut`) / 別終端 status (`Suppressed` vs `OptedOut`) として扱われており、配送拒否のセマンティクスがプロバイダー由来 (HardBounce) と受信者由来 (購読停止) で異なる。集約レベルで分割すると既存ドキュメントとの語彙整合が取りやすい。
2. **DeliveryBlockList 1 集約 + reason フィールドで識別 (不採用)**: 単一集約に統合する案。同一 address の重複エントリを一元管理できる利点があるが、既存の subscribers / domain ドキュメント (Message の `Suppressed` / `OptedOut` ステータス、`MessageSuppressed` / `MessageOptedOut` イベント) を全面的に読み替える必要があり、既存記述との不整合が広範に発生する。
3. **チャネルごとに専用集約 (EmailSuppressionList / SmsSuppressionList / ...) (不採用)**: チャネル単位で独立した集約とする案。Firestore ReadModel ドキュメントサイズの分散に有利だが、チャネルごとに同一構造の集約を 6 種 × 2 = 12 種定義することになり、ドメインモデルの冗長性が高い。本案では集約識別子に channel を含めることで、集約の種類を 2 種に保ったまま物理的なドキュメント分散を実現する。

検討した代替案 (集約識別子の構成):

A. **(callerIdentifier, channel) の複合鍵 (採用)**: Caller × Channel ごとに 1 集約。Firestore ReadModel ドキュメントを Caller × Channel 単位で分散できるため、1MB ドキュメントサイズ制限のリスクをチャネル単位で局所化できる。
B. **(callerIdentifier) 単一鍵、内部に channel と address を保持 (不採用)**: Caller ごとに 1 集約。集約数を最小化できるが、全チャネル分のエントリが 1 ReadModel ドキュメントに集中するためサイズ上限への近接が早まる。
C. **ULID 単独 + (caller, channel) を集約フィールドとして保持 (不採用)**: 識別子を ULID にして自然性を犠牲にする案。同一の (caller, channel) 組に対して複数の集約が併存し得るため、`subscribers/message-enqueue.md` の `contains(address)` クエリで一意の集約を選ぶ追加のロジックが必要となり複雑化する。

検討した代替案 (永続化方式):

α. **EventStore + ReadModel の 2 系統 (採用)**: ADR-001 の Pure Event Sourcing + CQRS パターンを踏襲。ドメインイベント (`SuppressionEntryAdded` 等) を一次データとし、`/suppressionLists/{id}` の ReadModel を projection として更新する。
β. **状態集約テーブル 1 枚 + 監査ログ別コレクション (不採用)**: Firestore CRUD 直接操作で `contains()` を高速化する案。ADR-001 の Pure Event Sourcing 方針から逸脱し、Caller スコープ内で event sourcing と非 event sourcing が混在することになる。

# 決定

## 1. 集約数と分割

SuppressionList 集約と OptOutList 集約を独立した 2 集約として定義する。両集約は本 ADR 内で同一のスコープ・識別子・永続化方式を共有し、構造は対称的に設計する。

理由:
- 既存の `subscribers/message-enqueue.md` および Message の `Suppressed` / `OptedOut` ステータス、`MessageSuppressed` / `MessageOptedOut` イベントが既に両者を別の概念として扱っており、これらのドキュメントを書き換えずに整合性を取れる。
- 配送拒否のセマンティクスが「プロバイダー由来 (HardBounce) で機械的に追加される」ものと「受信者由来 (購読停止) で人的意思で追加される」もので異なるため、ドメインモデル上で明確に分けることで責務の境界が見える。

## 2. 集約識別子

両集約の識別子は (callerIdentifier, channel) の複合鍵とする。

- `SuppressionListIdentifier` のフィールドは `caller: CallerIdentifier`、`channel: Channel` の 2 フィールド。
- `OptOutListIdentifier` のフィールドは `caller: CallerIdentifier`、`channel: Channel` の 2 フィールド。
- 自身を示す識別子フィールド名は `identifier` (グローバル命名規則に従う)。

Caller × Channel ごとに 1 集約となり、`Caller(lihs) × Channel(Email)`、`Caller(lihs) × Channel(SMS)`、… のように物理的に分散する。

## 3. 永続化方式

ADR-001 の EventStore + ReadModel 2 系統パターンを踏襲する。

EventStore コレクションパス:

```
/aggregates/SuppressionList/{suppressionListIdentifier}/events/{seq}
/aggregates/OptOutList/{optOutListIdentifier}/events/{seq}
```

ReadModel コレクションパス:

```
/suppressionLists/{suppressionListIdentifier}
/optOutLists/{optOutListIdentifier}
```

集約識別子の Firestore ドキュメント ID への直列化形式は `{caller.value}_{channel}` (例: `01HXYZABCDEFGHJKMNPQRSTUVW_Email`) とする。`Channel` は `Email` / `SMS` / `PushFCM` / `PushAPNs` / `LINE` / `Slack` の物理名 (`docs/fixed/internal/domains/message.md` のチャネル定義に従う) を用いる。

ReadModel ドキュメントは集約のスナップショット (登録済みエントリの全リスト) を保持する。`load` 時は EventStore の `events` を `evolve` で復元し、`contains(address)` クエリは ReadModel ドキュメントに対して実行する。

## 4. ドメインイベント

| 集約 | イベント | 用途 |
| - | - | - |
| SuppressionList | SuppressionListInitialized | 集約の新規生成 (初回エントリ追加と同時) |
| SuppressionList | SuppressionEntryAdded | 受信者宛先 1 件のサプレス登録 |
| SuppressionList | SuppressionListArchived | 集約のアーカイブ (Caller アーカイブ連鎖時) |
| OptOutList | OptOutListInitialized | 集約の新規生成 (初回エントリ追加と同時) |
| OptOutList | OptOutEntryAdded | 受信者宛先 1 件のオプトアウト登録 |
| OptOutList | OptOutListArchived | 集約のアーカイブ (Caller アーカイブ連鎖時) |

各イベントの payload (フィールドと型) と、エントリ削除イベント (`SuppressionEntryRemoved` / `OptOutEntryRemoved`) の要否は後続の domains 設計書 (`docs/fixed/internal/domains/suppression-list.md`、`docs/fixed/internal/domains/opt-out-list.md`) で確定する。本 ADR ではイベント名 6 種を固定する。

## 5. コマンド

| 集約 | コマンド | 用途 |
| - | - | - |
| SuppressionList | AddSuppressionEntry | 受信者宛先 1 件の登録 |
| SuppressionList | ArchiveList | 集約全体のアーカイブ |
| OptOutList | AddOptOutEntry | 受信者宛先 1 件の登録 |
| OptOutList | ArchiveList | 集約全体のアーカイブ |

`AddSuppressionEntry` の引数構造は既存の `subscribers/suppression-list-auto-update.md` L30 で記述されている `(message.address, reason="hard_bounce", source="automatic", occurredAt)` の形式を踏襲する。`AddOptOutEntry` の引数構造は対称的に `(address, source, occurredAt)` とする (reason は OptOut では常に「受信者意思」のため固定)。

## 6. 不変条件 (本 ADR で確定する範囲)

- 同一 address のエントリは集約内に 1 件のみ保持する。同一 address の重複追加コマンドは no-op (新規イベントを発行しない)。
- 集約が Archived 状態の場合、`AddSuppressionEntry` / `AddOptOutEntry` / `ArchiveList` のいずれのコマンドも `InvalidStateForCommand` エラーを返す。
- 集約識別子 `(caller, channel)` は集約生成後に変更不可。

## 7. ReadRepository

`SuppressionListReadRepository.contains(caller: CallerIdentifier, channel: Channel, address: Address) → 真偽値` および対称的な `OptOutListReadRepository.contains(...)` を定義する。

`subscribers/message-enqueue.md` L144-146 の `contains(address)` 単一引数表記は本 ADR で 3 引数表記に揃える形に修正する (具体的な書き換えは別 PR、本 ADR では決定のみ)。

## 8. PII 保持と削除

エントリは原則として無期限保持とする。GDPR Article 17 (消去権) に基づく消去請求は、Tombstone Event (`SuppressionEntryPurged` / `OptOutEntryPurged` 等の名称は別 ADR で確定) を用いた論理削除で対応することを目標方針とする。本 ADR では消去請求受付の方針のみを宣言し、実装フロー (受付 API、認証、検証、消去確認の通知) と Tombstone Event のスキーマは対象外とする。

特定電子メール法および電気通信事業法の関連条文に基づく国内向け運用要件は、必要が生じた時点で個別 ADR を起票する。

## 9. Caller アーカイブ時の連鎖

Caller 集約がアーカイブされた場合、対応する全ての SuppressionList 集約および OptOutList 集約 (Caller × Channel × 2 種類) に対して `ArchiveList` コマンドを発行し `SuppressionListArchived` / `OptOutListArchived` イベントを記録する。連鎖を実行する Subscriber は `SuppressionListArchiver` および `OptOutListArchiver` として後続の subscribers 設計書で定義する。

ただし現時点で `CallerArchived` イベントは `docs/fixed/internal/domains/events.md` および `caller.md` に未定義のため、本連鎖の実装は Caller 集約のアーカイブ機能を定義する別 ADR / domain doc 更新の完了を前提とする。本 ADR では SuppressionList / OptOutList 側の `ArchiveList` コマンドと `*Archived` イベントの存在を確定し、Subscriber 配線は前提条件成立後に行う。

# 影響

Positive:

- `docs/fixed/internal/domains/` 配下に SuppressionList / OptOutList 集約定義が存在しなかった状態を解消し、上流ドメインから実装に着手できる。
- ADR-001 の EventStore + ReadModel 2 系統パターンと一貫し、Message 集約と同じ運用ノウハウ (load / append / projection 更新 / Outbox) を流用できる。
- `subscribers/suppression-list-auto-update.md` L77 の「本ドキュメント範囲外」宣言を本 ADR で吸収し、subscribers 設計書を ADR-005 を引いて更新可能にする。
- Caller × Channel ごとに ReadModel ドキュメントを物理的に分散することで、特定 Channel のサプレッションリストが膨張しても他チャネルに波及しない。

Negative:

- Firestore ReadModel ドキュメントの 1MB 上限への近接リスク。1 エントリ約 200〜300 byte 想定で、約 3,000〜5,000 エントリで 80% 閃値に近接する。Caller × Channel ごとに分散しているとはいえ、特定の Caller × Channel に大量の hard_bounce が集中すると上限近接が起こりうる。
- Caller スコープのため、Caller A で hard_bounce 登録された宛先が Caller B の送信時にはサプレスされない。同一受信者がシステム全体で見ると複数 Caller から再送される可能性が残る。
- チャネル横断のサプレッションができない。同一受信者で Email チャネルが拒否された場合に SMS チャネルも自動的に拒否する連動は本 ADR の対象外であり、Caller × Channel ごとに独立した集約であるため将来導入する場合は別の集約 (例: ReceiverProfile) または Subscriber を追加する必要がある。
- GDPR Article 17 に基づく消去請求の実装詳細 (受付 API / 認証 / Tombstone Event スキーマ / 消去確認通知) は本 ADR の対象外であり、別 ADR が確定するまで法的リスクが残る。
- TTL 付きサプレッションを採用しないため、ESP 側で送信可能になった宛先 (例: SendGrid Suppression Group から手動削除されたアドレス) が本システム側では永続的にサプレスされたままとなる。

再評価のトリガ:

- 単一の SuppressionList / OptOutList ReadModel ドキュメントのサイズが 800KB (1MB 上限の 80%) を超えた場合、本 ADR の集約識別子設計を再評価し、エントリのチャンク分割または entries サブコレクション化のいずれかを別 ADR で確定する。

# コンプライアンス

PR レビューにおいて、SuppressionList / OptOutList を扱うコード (Subscriber、ReadRepository、UseCase、ACL) が以下を満たすことを手動で確認する。

- 集約識別子を `(callerIdentifier, channel)` の複合鍵として扱っている (caller のみ / channel のみ / address を含めた 3 つ組をキーにしていない)。
- `contains` クエリの引数が `(caller: CallerIdentifier, channel: Channel, address: Address)` の 3 引数である。
- ReadModel ドキュメント書き込みおよび EventStore append が ADR-001 の Outbox パターンを介して行われ、直接の Firestore CRUD で書き込んでいない。

確認頻度: SuppressionList / OptOutList を変更する PR ごと。

# 備考
- 著者: lihs
- 承認日: TBD
- 承認者: TBD
- 最終更新日: 2026-05-08
- 変更点: 初版
