# タイトル
ADR-008: PII 消去フロー (Tombstone Event スキーマと自動消去ポリシー)

ADR-005 §8 および ADR-006 §9 で「別 ADR で確定する」と先送りされた PII 消去フローを確定する。対象は SuppressionList / OptOutList のエントリ (Email / Phone) と Caller の PII (Email / WebhookURL / WebhookSigningSecret / serviceAccountEmail) の両方。実装方式は **Tombstone Event 追加のみ** (論理削除、元イベントは EventStore に保持) を採用し、ADR-001 の Pure Event Sourcing + CQRS 原則を維持する。トリガ経路は **operator (運用側からの強制消去)** と **システム自動 (Caller アーカイブから 36 ヶ月経過で消去)** の 2 経路を確定し、Caller 本人および受信者本人による消去請求は本 ADR の対象外とする (将来 ADR で別途確定)。本 ADR は決定のみを確定し、UC / Subscriber / Scheduled Job の詳細実装は follow-up タスクで個別に起票する。

# ステータス
提案済み

# コンテキスト

ADR-005「SuppressionList / OptOutList 集約」§8 で「PII (Email / Phone) は無期限保持を基本とし、GDPR Article 17 に基づく消去請求は Tombstone Event で論理削除する」と方針宣言したが、Tombstone Event のスキーマ・受付経路・自動消去ポリシー・実装の詳細は別 ADR に先送りした。

ADR-006「Caller アーカイブフロー」§9 でも同様に「Caller の PII (Email / WebhookURL / WebhookSigningSecret) を Tombstone Event で論理削除するフローは別 ADR で確定する」と先送りした。

これら 2 件の TODO を解消するために、SuppressionList / OptOutList のエントリと Caller の PII の両方を一括して扱う消去フロー ADR を確定する必要がある。両者は対象集約こそ異なるが、(1) Tombstone Event による論理削除、(2) ADR-001 の Pure Event Sourcing + CQRS 原則の維持、(3) 物理削除を行わない、という設計判断が共通であり、単一 ADR で扱うことで決定の一貫性を担保できる。

検討した代替案 (実装方式):

1. **Tombstone Event 追加のみ (採用)**: 元イベント (`CallerRegistered.serviceAccountEmail` 等、`SuppressionEntryAdded.address` 等) は EventStore に保持したまま、新規 Tombstone イベント (`CallerPiiPurged`、`SuppressionEntryPurged` 等) を追加する。`evolve` 時に Tombstone を反映して PII フィールドを再構成不可能 (削除済み) として表現する。EventStore は append-only を維持し ADR-001 の Pure Event Sourcing 原則と完全に整合。データサイズは減らないが GDPR Article 17 の「個人を特定可能なデータの利用停止」要件は満たす。
2. **Tombstone Event + 過去イベントの暗号化フィールドを KMS 鍵破棄で復号不能化 (cryptoshredding) (不採用)**: Tombstone Event を追加した上で、当該 PII を保護していた DEK を KMS 鍵破棄で復号不能化する案。GDPR 準拠度は最も高い (バックアップ含めて復号不能) が、実装が複雑で、本 ADR で同時に確定する KMS 鍵管理ポリシー (caller ごとの DEK 分離、KMS 鍵リソースの粒度設計) が ADR-001 の現状運用方針 (envelope encryption、`infrastructure/caller.md` 参照) と矛盾する。MVP の範囲を超える。
3. **EventStore から PII イベントを直接書き換え (物理削除) (不採用)**: 古いイベントの payload 内 PII フィールドをマスクする案。ADR-001 の Pure Event Sourcing 原則と直接矛盾し、EventStore の append-only 性が崩れる。再ビルド・トレーサビリティ・監査要件が損なわれる。

検討した代替案 (消去請求の起点):

A. **operator + システム自動の 2 経路 (採用)**: operator は裁判所命令 / 規制当局からの請求 / セキュリティインシデント等の運用判断で消去を実行。システム自動は Caller アーカイブ後の長期データ保持期間 (36 ヶ月) を超えた段階で自動消去。
B. **Caller 本人 + 受信者本人 + operator + システム自動の 4 経路 (不採用)**: GDPR Article 17 の最大射程 (受信者本人による消去請求の受付) を MVP でカバーする案。受信者本人の認証経路 (メール to トークン / SMS to トークン) と本人確認フローが必要となり、本 ADR のスコープが膨張する。Caller 本人による自身の PII 消去も「Caller アーカイブ後 N ヶ月で自動消去される」ことで実質的に解決され、即時消去請求のニーズは MVP では限定的と判断。
C. **operator のみ (不採用)**: 自動消去がないとデータ保持期間を超えた PII が残留する。データ最小化原則 (GDPR Article 5(1)(c)) との整合上、自動消去は最低限必要。

検討した代替案 (自動消去のタイミング):

i. **Caller アーカイブ後 36 ヶ月経過で自動消去 (採用)**: 個人情報保護法および GDPR の一般的なデータ保持期間 (3 年) に準拠。SuppressionList / OptOutList のエントリも同 Caller のアーカイブと連動して消去対象となる (ADR-005 §9 / ADR-006 §9 の連鎖アーカイブ後、archivedAt から 36 ヶ月計測)。
ii. **Caller アーカイブ後 即時自動消去 (不採用)**: 紛争・係争中のデータが必要となるケース (規制当局からの後追い問合せ、訴訟ホールド) で困難となる。一定期間の保持が運用上望ましい。
iii. **保持期間は別 ADR で確定 (不採用)**: 数値を確定しないと自動消去 Subscriber / Job が起動できないため、本 ADR で具体値を確定する。将来見直しのトリガは「影響」セクションに明記する。

# 決定

## 1. 対象範囲

本 ADR が扱う PII 消去対象は以下のとおり。

| 集約 | PII フィールド | 消去後の表現 |
| - | - | - |
| Caller | `serviceAccountEmail.value` (ServiceAccountEmail) | Tombstone 後は `Purged` マーカーのみ ReadModel に保持。`/callerServiceAccountIndex` の document も削除 |
| Caller | `webhook.configuration.url.value` (WebhookURL) | Tombstone 後は webhook フィールド全体を `Disabled` 同等の状態に reduce |
| Caller | `webhook.configuration.signingSecret` (WebhookSigningSecret) | 同上 (envelope encryption の ciphertext / wrappedDek / kekResource もすべて削除) |
| SuppressionList | 各 `SuppressionEntry.address` (Address) | Tombstone 後は entries から該当 entry を `evolve` 時に skip (entries に含めない) |
| OptOutList | 各 `OptOutEntry.address` (Address) | 同上 |

`callerIdentifier` (ULID) / `suppressionListIdentifier` / `optOutListIdentifier` などのドメイン識別子は PII ではないため消去対象外。各集約の `timeline` / `state.phase` / `state.payload.archival` (archivedAt + ArchiveSource) も PII ではないため保持される。

`SuppressionEntry.reason` (`HardBounce(providerErrorCode)` 等) および `OptOutEntry.source` (`ProviderWebhook` 等) は Tombstone 後も保持する。これらは PII ではないが運用統計 (バウンス率分析等) に有用なため。

## 2. Tombstone Event スキーマ

以下の 3 つの Tombstone Event を追加する。

### CallerPiiPurged

`CallerEvent` に追加する。`aggregateIdentifier` は `CallerIdentifier`。

| variant | 追加ペイロード | 意味 |
| - | - | - |
| CallerPiiPurged | purgeReason: PurgeReason | Caller の `serviceAccountEmail` / `webhook` を消去 (state は変更されない、`Archived` 状態を維持) |

### SuppressionEntryPurged

`SuppressionListEvent` に追加する。`aggregateIdentifier` は `SuppressionListIdentifier`。

| variant | 追加ペイロード | 意味 |
| - | - | - |
| SuppressionEntryPurged | addressDigest: 文字列, purgeReason: PurgeReason | 1 件の SuppressionEntry を消去。`addressDigest` は消去対象 address のハッシュ値で、消去後の trace のみに使用 (元の address は復元不可) |

### OptOutEntryPurged

`OptOutListEvent` に追加する。`aggregateIdentifier` は `OptOutListIdentifier`。

| variant | 追加ペイロード | 意味 |
| - | - | - |
| OptOutEntryPurged | addressDigest: 文字列, purgeReason: PurgeReason | 1 件の OptOutEntry を消去。`addressDigest` は同上 |

### PurgeReason 値オブジェクト

3 つの Tombstone Event 共通の payload 値オブジェクト。以下のいずれかを取る:

| variant | 引数 | 意味 |
| - | - | - |
| OperatorOverride | note: 文字列 | operator が運用判断で消去を実行 (note は 1〜500 文字、必須)。裁判所命令 / 規制当局請求 / セキュリティインシデント等の理由を記述 |
| AutomaticByRetention | retentionMonths: 整数 | データ保持期間経過による自動消去 (本 ADR §3 で `retentionMonths = 36` を確定) |

`PurgeReason` は本 ADR で 3 つの Tombstone Event 共通として定義し、`domains/common.md` に追加する。Caller 本人 / 受信者本人による消去請求の variant は本 ADR では定義しない (将来 ADR で追加可能)。

`addressDigest` は SHA-256 で `address.value` をハッシュ化した文字列とする。同一 address の重複消去 trace を後追いで識別可能とするための trace 値であり、ハッシュから元の address は復元不可。

## 3. 自動消去のタイミング: Caller アーカイブ後 36 ヶ月

`CallerArchived(archivedAt)` イベント発生から **36 ヶ月** 経過した時点で、当該 Caller および配下の SuppressionList / OptOutList エントリすべてを自動消去する。

- 36 ヶ月の根拠: 個人情報保護法および GDPR が一般的なデータ保持期間として想定する 3 年に準拠。日本の電気通信事業法による通信記録保持義務 (一部 1 年) よりも長く、紛争・係争データ保全期間としても十分。
- 36 ヶ月のカウント開始: Caller の `archival.archivedAt` (Archived state 遷移時刻)。SuppressionList / OptOutList の `SuppressionListArchived` / `OptOutListArchived` の occurredAt は Caller の archivedAt と eventually consistent に一致するため、Caller の archivedAt を統一基準とする。
- 数値見直し: 法令変更 / 運用ニーズ変更時に別 ADR で更新する。本 ADR では 36 を即値で確定するが、これを定数化したいニーズがあれば後続 ADR で「設定可能な保持期間」に変更できる。

## 4. evolve 戦略

各 Tombstone Event の `evolve` 関数は state 遷移を起こさず、PII フィールドを reduce する。

### Caller の CallerPiiPurged

```
evolve(state, CallerPiiPurged(purgeReason)):
  if state is Active or Suspended or Revoked or Archived:
    state.fields.serviceAccountEmail = "<purged>"  (マーカー値、特定の sentinel 文字列)
    state.fields.webhook = Disabled
  if state is NoCaller:
    no-op (理論上発生しないが防御的に handling)
```

実装上、`ServiceAccountEmail` 値オブジェクトは `purged` を表現する固有 variant を追加するか、特定の sentinel 文字列 (例: `purged@purged.iam.gserviceaccount.com`) を不変条件で許容する形に拡張する必要がある。詳細は実装時の domain doc 更新で確定する。

### SuppressionList の SuppressionEntryPurged

```
evolve(state, SuppressionEntryPurged(addressDigest, purgeReason)):
  if state is Active or Archived:
    state.fields.entries = state.fields.entries.filter(entry: SHA256(entry.address.value) != addressDigest)
  if state is NoList:
    no-op
```

`address` 自体ではなく `addressDigest` で照合することで、Tombstone Event が存在する時点で元の address は EventStore から復元できないことを担保する。`SuppressionEntryAdded` イベントの payload には address 平文が記録されているが、`evolve` で先に `SuppressionEntryAdded` を適用 → 後に `SuppressionEntryPurged` を適用することで、最終 state では当該 entry が entries から削除された状態となる。元 address 平文は EventStore から完全に消えないが (Pure Event Sourcing を維持するため)、ReadModel および集約再構成後の state には現れない。

### OptOutList の OptOutEntryPurged

`SuppressionList` と対称な evolve を実装する。

## 5. 起動経路

### 5.1. Operator 経路

operator が HTTP API (例: `POST /admin/callers/{id}/purge-pii`、`POST /admin/suppression-lists/{id}/purge-entries`) を呼び出す。詳細仕様は本 ADR の対象外で、follow-up タスクとして UC を起票する。

operator IAM role (`roles/crier.admin`) を保持していることを前提とし、PurgeReason として `OperatorOverride(note)` を指定する。

### 5.2. システム自動経路

ADR-007 で確定した SystemAutomatic フレームワークに準拠する Scheduled Job または Subscriber で実装する。現状の判定は時間ベース (Caller アーカイブ後 36 ヶ月経過) のため event-driven Subscriber では自然に表現できず、ADR-007 §1 の「Scheduled Job への逸脱は個別 ADR で根拠を明記」に該当する。本 ADR が「時間ベース判定のため event-driven 不適」を逸脱根拠として明示し、Scheduled Job (例: 日次の Cloud Run job) で実装することを許容する。

Scheduled Job は以下の処理を行う:

1. `CallerReadRepository` から `state.phase = Archived` かつ `archival.archivedAt < now - 36 months` の Caller を列挙
2. 各 Caller について `Purge` コマンドを `Caller.decide` に渡し `CallerPiiPurged(AutomaticByRetention(36))` を発行 → EventStore append + EventBus publish
3. 当該 Caller 配下の `SuppressionList` / `OptOutList` 集約 (各 Channel ごと) を順次列挙し、各 entry に対して `PurgeEntry` コマンドを発行 → `SuppressionEntryPurged` / `OptOutEntryPurged` を発行 → 永続化

詳細仕様および idempotency / 失敗時挙動は follow-up タスクとして個別 Subscriber/Job 設計書 (`subscribers/caller-pii-purge.md` 等) で確定する。

## 6. ReadModel への反映

各 Tombstone Event の発火後、Read Model のプロジェクションも更新される。

- `/callers/{callerIdentifier}` の `serviceAccountEmail` フィールドは `<purged>` マーカーに置換、`webhook` は `kind: Disabled` に置換 (`webhook.configuration` フィールドは削除)
- `/callerServiceAccountIndex/{normalizedServiceAccountEmail}` document は完全削除 (再加入時の SA email 競合判定対象から外す)
- `/suppressionLists/{suppressionListIdentifier}` の `entries` 配列から該当 entry を削除
- `/optOutLists/{optOutListIdentifier}` の `entries` 配列から該当 entry を削除

ReadModel の物理 document は `state.phase = Archived` で残存する (削除しない)。これにより監査ログ / 統計集計から「過去にこの Caller が存在した」事実は trace 可能。

## 7. 監査ログでの扱い

`CallerPiiPurged` / `SuppressionEntryPurged` / `OptOutEntryPurged` は `AuditLogger` が監査ログに記録する。記録内容:

- イベント自体 (eventIdentifier / aggregateIdentifier / occurredAt / eventVersion)
- payload の `purgeReason` (variant 名と note または retentionMonths)
- payload の `addressDigest` (`SuppressionEntryPurged` / `OptOutEntryPurged` のみ)

PII 平文は監査ログにも記録しない (既に各 Subscriber / UC のレベルで `Address.masked()` / `WebhookSigningSecret.masked()` 等のマスキングが行われている前提)。

## 8. ADR-007 SystemAutomatic フレームワークとの関係

本 ADR の「§5.2 システム自動経路」は ADR-007 §1 で標準化した「event-driven Subscriber」から逸脱する Scheduled Job 採用ケースとなる。逸脱根拠は本 ADR で明示済み (時間ベース判定のため event-driven 不適)。

ADR-007 §2 の trigger 命名規約 (`namespace.suffix` 形式) は、本 ADR の自動消去経路には適用されない (本 ADR は ArchiveSource ではなく PurgeReason の variant で起点を識別する)。`PurgeReason.AutomaticByRetention` の variant 表現で十分で、文字列 trigger 命名は不要。

ADR-006 §8 の SystemAutomatic アーカイブ経路と本 ADR §5.2 の SystemAutomatic 消去経路は責務が異なる (前者は Caller を Archived 状態に遷移、後者は Archived 状態の Caller の PII を消去)。両者は時系列上 (Archive → 36 ヶ月後 Purge) で連続する。

# 影響

Positive:

- ADR-005 §8 および ADR-006 §9 で先送りされた PII 消去フローの設計が確定し、後続実装に着手可能となる。
- Tombstone Event 追加のみの方式により、ADR-001 の Pure Event Sourcing + CQRS 原則を完全に維持。EventStore は append-only を継続し、再ビルド・トレーサビリティ・監査要件が損なわれない。
- 個人情報保護法 / GDPR Article 17 (消去権) / GDPR Article 5(1)(c) (データ最小化) への準拠経路が確立される。operator 経路で個別請求に応答可能、自動消去経路でデータ最小化原則を実装。
- 36 ヶ月という具体的な保持期間が即値で確定したため、自動消去 Scheduled Job の実装に着手可能。

Negative:

- 元 PII (Email / Phone / WebhookURL / Secret 平文) は EventStore に残存するため、GDPR Article 17 の厳密準拠 (バックアップ含めた完全消去) には届かない。法執行機関や規制当局からの「完全削除」要求が来た場合、別 ADR で cryptoshredding 方式への移行を確定する。本 ADR は「個人を特定可能なデータの利用停止」のみを保証する。
- ストレージサイズは減少しない (Tombstone Event は追加のみ)。長期運用で EventStore の document 数が増加するが、`expectedVersion` の楽観的並行制御に影響しない範囲。snapshot 機構の導入時に併せて再評価する。
- `ServiceAccountEmail` 値オブジェクトを sentinel 値 (`<purged>` マーカー) を許容する形に拡張する必要があり、関連するドメイン doc / infrastructure doc / 検証ロジックの更新が follow-up タスクとして発生する。
- 36 ヶ月の保持期間は個別の Caller 業界 / 法令変更で短縮 / 延長が必要となる可能性がある。即値での確定により柔軟性が制限される (将来 ADR での見直しが必要)。
- Caller 本人および受信者本人による消去請求は本 ADR の対象外。GDPR 厳密準拠が必要となった段階で、これら経路を追加する別 ADR の起票が必要。

再評価のトリガ:

- 個人情報保護法 / GDPR / 関連法令の改正により保持期間 36 ヶ月が不適となった場合、または法執行機関 / 規制当局からの「完全消去」要求 (バックアップ含む) が来た場合、本 ADR の「Tombstone Event のみ」方式を再評価し、cryptoshredding 方式への移行を別 ADR で確定する。
- Caller 本人および受信者本人からの消去請求が運用上発生し、自動消去 (36 ヶ月) を待てない緊急ケースが出てきた場合、両者の経路を追加する別 ADR を起票する。

# コンプライアンス

PR レビューにおいて、PII 消去フローに関連する新規実装が以下を満たすことを手動で確認する。

- 物理削除 (`update` / `delete` で EventStore のイベントを書き換え) を行っていない。Tombstone Event の append のみで論理削除を実装している。
- `evolve` 関数が Tombstone Event を反映して PII フィールドを reduce している (`<purged>` マーカー / `entries` から filter / `webhook = Disabled`)。
- `addressDigest` の計算が SHA-256 を使用している (他のハッシュアルゴリズムに置換していない)。
- `PurgeReason` が `OperatorOverride(note)` または `AutomaticByRetention(retentionMonths)` のいずれかである (Caller 本人 / 受信者本人を表現する variant が密かに追加されていない、本 ADR で確定していないため)。
- 自動消去 Scheduled Job の発火条件が `state.phase = Archived` かつ `archival.archivedAt < now - 36 months` である (36 を別の値に書き換えていない、または書き換えがあれば別 ADR の根拠を伴う)。

確認頻度: PII 消去フロー関連の新規 ADR / Subscriber / UC / Scheduled Job を追加する PR ごと。

# 備考
- 著者: lihs
- 承認日: TBD
- 承認者: TBD
- 最終更新日: 2026-05-09
- 変更点: 初版
