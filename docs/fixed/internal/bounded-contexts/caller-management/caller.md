# 呼び出し元 (Caller)

# コンテキスト

- CallerManagement BC が所有する **権威集約 (フル集約)**
- crier を利用するアプリケーションを表す
- 受付サービスは認証された Service Account の email から本集約を解決し、認可・冪等性スコープ・Webhook 通知先の決定に用いる
- ライフサイクル: NoCaller → Active → (Suspended ⇄ Active) → (Revoked / Archived [終端])
- Archived 状態の Caller は PII Tombstone (`CallerPiiPurged`) で `serviceAccountEmail` / `webhook` を論理削除可能 (ADR-008)

本 BC は Caller の真のオーナーであり、論理モデル (`../../domains/caller.md`) と完全一致する。他 BC (Dispatch / Delivery / SuppressionAndOptOut) が参照する `caller-snapshot.md` は本 BC の Published Language からの projection で構成される。

# 集約

## Caller

Caller の状態は `CallerState` 値オブジェクトでライフサイクル各段階を variant として表現する。これにより「`Revoked` 状態なのに Webhook 設定が更新可能」のような illegal state を構造的に排除する。

### 共通フィールド (CallerFields)

`CallerFields` は state の各 variant が共通で保持するフィールドの組。

| フィールド名 | 論理名 | 型 | 保持数 | 備考 |
| - | - | - | - | - |
| identifier | 識別子 | CallerIdentifier | 1 | |
| serviceAccountEmail | サービスアカウントemail | ServiceAccountEmail | 1 | 全 Caller にわたって一意。PurgePii 後は sentinel 値 (`purged@purged.iam.gserviceaccount.com`) に reduce |
| webhook | Webhook 設定 | CallerWebhook | 1 | `Disabled` または `Enabled(WebhookConfiguration)`。PurgePii 後は `Disabled` に reduce |
| timeline | タイムライン | Timeline | 1 | createdAt / updatedAt |

### 状態 (CallerState)

`CallerState` はライフサイクル各段階を表す。以下のいずれかを取る:

| variant | 保持フィールド | 終端 | 備考 |
| - | - | - | - |
| NoCaller | - | | 集約イベント未発生 (`initialState`) |
| Active | fields: CallerFields | | dispatch 利用可 |
| Suspended | fields: CallerFields, suspension: Suspension | | dispatch 等は拒否、Resume で復帰可 |
| Revoked | fields: CallerFields, revocation: Revocation | ✓ | システム側の永久取消、復帰不可 |
| Archived | fields: CallerFields, archival: Archival | ✓ | アカウント閉鎖 (本人意思 / オペレータ / システム自動)、復帰不可 |

### 不変条件

- `serviceAccountEmail` は全 Caller にわたって一意 (同一 SA で複数 Caller を作れない)
- `Archived` 状態のみ `PurgePii` を受理する。`PurgePii` は state を変更せず `Archived` を維持する (ADR-008)
- `Revoked` および `Archived` は終端であり相互遷移しない
- `Active` ↔ `Suspended` の遷移のみ可逆

### Decider

Caller 集約は **Decider パターン** で表現される。`decide` (コマンドからイベントを決定) と `evolve` (イベントで状態を更新) の 2 つの純粋関数で構成され、**Pure Event Sourcing** で永続化される。

#### コマンド (CallerCommand)

| variant | 引数 | 意味 |
| - | - | - |
| Register | identifier: CallerIdentifier, serviceAccountEmail: ServiceAccountEmail, webhook: CallerWebhook | 新規登録 |
| Suspend | reason: 文字列 (0..1) | 一時停止 (Active → Suspended)。reason 指定時は 1〜500 文字 |
| Resume | - | 停止解除 (Suspended → Active) |
| Revoke | - | システム側の永久取消 (Active / Suspended → Revoked) |
| Archive | source: ArchiveSource | アカウント閉鎖 (Active / Suspended → Archived)。本人意思 / オペレータ / システム自動の 3 経路を `source` で識別 |
| PurgePii | purgeReason: PurgeReason | PII (`serviceAccountEmail` / `webhook`) の論理削除 (state は変更されず Archived 状態を維持)。Archived 状態でのみ受け付ける (ADR-008) |
| ConfigureWebhook | configuration: WebhookConfiguration | Webhook 設定の新規登録または上書き |
| ClearWebhook | - | Webhook 設定の解除 |
| RotateWebhookSecret | newSecret: WebhookSigningSecret | 署名 secret のみ rotate (URL は維持) |

#### イベント (CallerEvent)

`events.md` の `CallerEvent` を参照。

#### decide

`decide` は受け取った CallerCommand と現在の CallerState から発生すべき CallerEvent のリストを決定する純粋関数。事前条件を満たさないコマンドが渡された場合は `CallerDecideError` を返す。

| コマンド | 事前条件 (state) | 成功時イベント | 事前条件違反時 |
| - | - | - | - |
| Register(identifier, sa, webhook) | NoCaller | CallerRegistered(sa, webhook) | AlreadyRegistered |
| Suspend(reason) | Active | CallerSuspended(reason) | InvalidStateForCommand |
| Resume | Suspended | CallerResumed | InvalidStateForCommand |
| Revoke | Active / Suspended | CallerRevoked | Revoked または Archived なら InvalidStateForCommand |
| Archive(source) | Active / Suspended | CallerArchived(source) | Revoked または Archived なら InvalidStateForCommand |
| PurgePii(purgeReason) | Archived | CallerPiiPurged(purgeReason) | Archived 以外は InvalidStateForCommand。既に Purged 済み (`serviceAccountEmail` が sentinel 値) なら no-op (空イベント列) |
| ConfigureWebhook(config) | Active | CallerWebhookConfigured(config) | InvalidStateForCommand |
| ClearWebhook | Active かつ webhook = Enabled | CallerWebhookCleared | webhook = Disabled なら WebhookNotConfigured、それ以外は InvalidStateForCommand |
| RotateWebhookSecret(newSecret) | Active かつ webhook = Enabled | CallerWebhookSecretRotated(newSecret) | webhook = Disabled なら WebhookNotConfigured、それ以外は InvalidStateForCommand |

> 注: 本 BC の events envelope では `eventType = CallerRegistered` を採用する (ADR-012 §12-2 で論理モデル準拠 `CallerRegistered` に統一済み、`events.md` 参照)。

#### evolve

`evolve` は CallerState とイベントから次の CallerState を決定する純粋関数。イベントは過去の事実なので失敗ケースは持たない。

| イベント | state 遷移 |
| - | - |
| CallerRegistered(sa, webhook) | NoCaller → Active(fields = CallerFields { identifier, serviceAccountEmail = sa, webhook, timeline = Timeline.created(occurredAt) }) |
| CallerSuspended(reason) | Active(f) → Suspended(f, Suspension { suspendedAt = event.occurredAt, reason }) |
| CallerResumed | Suspended(f, _) → Active(f) |
| CallerRevoked | Active(f) → Revoked(f, Revocation { revokedAt = event.occurredAt }) |
| CallerRevoked | Suspended(f, _) → Revoked(f, Revocation { revokedAt = event.occurredAt }) |
| CallerArchived(source) | Active(f) → Archived(f, Archival { archivedAt = event.occurredAt, source }) |
| CallerArchived(source) | Suspended(f, _) → Archived(f, Archival { archivedAt = event.occurredAt, source }) |
| CallerPiiPurged(purgeReason) | Archived(f, archival) → Archived(f に serviceAccountEmail = ServiceAccountEmail.purged() / webhook = Disabled を設定、archival は維持) |
| CallerWebhookConfigured(config) | Active(f) → Active(f に webhook = Enabled(config) を設定) |
| CallerWebhookCleared | Active(f) → Active(f に webhook = Disabled を設定) |
| CallerWebhookSecretRotated(newSecret) | Active(f) → Active(f に f.webhook の secret のみ差し替えた Enabled を設定) |

すべての evolve は対象 variant の `timeline` を `withUpdated(event.occurredAt)` する。

#### initialState

`NoCaller`。`CallerRegistered` イベントが evolve されるまでこの値。

#### isTerminal

`Revoked` または `Archived` variant のとき true。`Suspended` は `Resume` で復帰できるため終端ではない。`Archived` は ADR-006 で確定した不可逆のアカウント閉鎖状態。

#### State Query (補助)

`CallerState` 上で副作用なしに参照できる query。`NoCaller` のとき各クエリは未指定扱いの値を返す。

| メソッド名 | 引数 | 戻り値 | 区分 | 説明 |
| - | - | - | - | - |
| canDispatch | - | 真偽値 | クエリ | `Active` variant のみ true |
| webhook | - | CallerWebhook | 0..1 を返すクエリ | 該当 variant の webhook フィールド。`NoCaller` のとき未指定 |
| fields | - | CallerFields | 0..1 を返すクエリ | `Active` / `Suspended` / `Revoked` / `Archived` 各 variant の共通フィールド。`NoCaller` のとき未指定 |
| isPurged | - | 真偽値 | クエリ | `Archived` 状態かつ `fields.serviceAccountEmail.isPurged()` のとき true。それ以外は false |

# 値オブジェクト

## 呼び出し元識別子 (CallerIdentifier)

crier を利用するアプリケーションを一意に識別する値。Shared Kernel の `Identifier` を基底とする (ULID)。

| フィールド名 | 論理名 | 型 | 保持数 | 備考 |
| - | - | - | - | - |
| value | 値 | ULID | 1 | |

### 振る舞い

| メソッド名 | 引数 | 戻り値 | 区分 | 事前条件 | 事後条件 | 説明 |
| - | - | - | - | - | - | - |
| generate | - | CallerIdentifier | ファクトリ | - | - | 新規 ULID で生成 (失敗しない) |
| from | value: 文字列 | CallerIdentifier | ファクトリ | - | - | ULID 形式検証付きで再構成。違反時は ValidationError を返す |
| equals | other: CallerIdentifier | 真偽値 | クエリ | - | - | 値の同一性 |

## サービスアカウントemail (ServiceAccountEmail)

GCP Service Account の email 形式の識別子。受付サービスが認証後に Caller を解決するキーとして用いる。

| フィールド名 | 論理名 | 型 | 保持数 | 備考 |
| - | - | - | - | - |
| value | 値 | 文字列 | 1 | |

### 不変条件

- 形式: `<account-id>@<project-id>.iam.gserviceaccount.com`
- 正規表現: `^[a-z][a-z0-9-]{4,28}[a-z0-9]@[a-z][a-z0-9-]{4,28}[a-z0-9]\.iam\.gserviceaccount\.com$`
- account-id 部分: 6〜30 文字、英小文字始まり、英小文字・数字・ハイフン、ハイフン終端不可
- project-id 部分: 6〜30 文字、同上の規約
- sentinel 値 (`purged@purged.iam.gserviceaccount.com`) は `purged` ファクトリでのみ生成可能 (検証バイパス、ADR-008)

### 振る舞い

| メソッド名 | 引数 | 戻り値 | 区分 | 事前条件 | 事後条件 | 説明 |
| - | - | - | - | - | - | - |
| from | value: 文字列 | ServiceAccountEmail | ファクトリ | - | - | 形式検証付き。違反時は ValidationError を返す |
| purged | - | ServiceAccountEmail | ファクトリ | - | - | PII 消去後を表す sentinel 値 (`purged@purged.iam.gserviceaccount.com`) を返す。形式検証はバイパス (例外ファクトリ、ADR-008 の `CallerPiiPurged` evolve で使用) |
| accountId | - | 文字列 | クエリ | - | - | `@` より前の account-id 部分 |
| projectId | - | 文字列 | クエリ | - | - | project-id 部分 |
| isPurged | - | 真偽値 | クエリ | - | - | sentinel 値と一致するか |
| equals | other: ServiceAccountEmail | 真偽値 | クエリ | - | - | 値の同一性 (大小文字無視で正規化済みの値同士を比較) |

## Caller の Webhook (CallerWebhook)

Caller が Webhook 通知を希望するか否かを variant で表現する値。

以下のいずれかを取る:

| variant | 引数 | 意味 |
| - | - | - |
| Disabled | - | Webhook 通知を希望しない (caller-webhook-notify-subscriber はスキップ) |
| Enabled | configuration: WebhookConfiguration | URL と署名 secret を保持 |

## Webhook 設定 (WebhookConfiguration)

Webhook の URL と署名 secret の組。両者を同時に保持することで「URL があるのに secret がない」「secret があるのに URL がない」状態を構造的に排除する。

| フィールド名 | 論理名 | 型 | 保持数 | 備考 |
| - | - | - | - | - |
| url | URL | WebhookURL | 1 | |
| signingSecret | 署名 secret | WebhookSigningSecret | 1 | |

### 振る舞い

| メソッド名 | 引数 | 戻り値 | 区分 | 事前条件 | 事後条件 | 説明 |
| - | - | - | - | - | - | - |
| from | url: WebhookURL, signingSecret: WebhookSigningSecret | WebhookConfiguration | ファクトリ | - | - | 両 VO を組として生成。個別検証は VO に閉じる |
| withRotatedSecret | newSecret: WebhookSigningSecret | WebhookConfiguration | クエリ (SEF) | - | - | url を維持し signingSecret のみ差し替えた新 VO を返す |
| sign | body: バイト列 | HmacSignature | クエリ | - | - | `signingSecret` を鍵に HMAC-SHA256 で `body` に署名 |
| equals | other: WebhookConfiguration | 真偽値 | クエリ | - | - | url と signingSecret の同一性 |

## Webhook URL (WebhookURL)

Webhook の送信先 URL を表す値。HTTPS のみ許容する。

| フィールド名 | 論理名 | 型 | 保持数 | 備考 |
| - | - | - | - | - |
| value | 値 | 文字列 | 1 | |

### 不変条件

- スキーマは `https://` のみ (平文 HTTP は拒否)
- RFC 3986 に準拠した URL 形式
- ホスト部は FQDN (IP アドレス直指定は拒否)
- 全長は 2048 文字以下
- フラグメント (`#...`) を含まない

### 振る舞い

| メソッド名 | 引数 | 戻り値 | 区分 | 事前条件 | 事後条件 | 説明 |
| - | - | - | - | - | - | - |
| from | value: 文字列 | WebhookURL | ファクトリ | - | - | 形式検証付き。違反時は ValidationError を返す |
| host | - | 文字列 | クエリ | - | - | URL のホスト部 |
| equals | other: WebhookURL | 真偽値 | クエリ | - | - | 正規化された URL の同一性 |

## Webhook 署名 secret (WebhookSigningSecret)

Webhook 配信時の HMAC 署名に用いる共有 secret。

| フィールド名 | 論理名 | 型 | 保持数 | 備考 |
| - | - | - | - | - |
| value | 値 | 文字列 | 1 | base64url 表現 |

### 不変条件

- 値は 32 バイト (256 bit) 以上のエントロピーを base64url で表現した文字列
- 正規表現: `^[A-Za-z0-9_-]{43,}$` (32 バイトを base64url で表現すると padding なしで 43 文字以上)

### 振る舞い

| メソッド名 | 引数 | 戻り値 | 区分 | 事前条件 | 事後条件 | 説明 |
| - | - | - | - | - | - | - |
| generate | - | WebhookSigningSecret | ファクトリ | - | - | 暗号学的乱数 (CSPRNG) で 32 バイトを生成し base64url で符号化 (port `SecretGenerator` の委譲、失敗しない) |
| from | value: 文字列 | WebhookSigningSecret | ファクトリ | - | - | 形式検証付き。違反時は ValidationError を返す |
| masked | - | 文字列 | クエリ | - | - | ログ・audit 用に完全マスクした文字列を返す (`***`) |
| equals | other: WebhookSigningSecret | 真偽値 | クエリ | - | - | constant-time 比較で値の同一性を判定 (タイミング攻撃対策) |

## HMAC 署名 (HmacSignature)

HMAC-SHA256 の出力を表す値。

| フィールド名 | 論理名 | 型 | 保持数 | 備考 |
| - | - | - | - | - |
| value | 値 | 文字列 | 1 | hex 表現 |

### 不変条件

- 値は 64 文字の小文字 16 進数文字列 (32 バイト = 256 bit を hex 表現)
- 正規表現: `^[0-9a-f]{64}$`

### 振る舞い

| メソッド名 | 引数 | 戻り値 | 区分 | 事前条件 | 事後条件 | 説明 |
| - | - | - | - | - | - | - |
| from | value: 文字列 | HmacSignature | ファクトリ | - | - | 形式検証付き。違反時は ValidationError を返す |
| equals | other: HmacSignature | 真偽値 | クエリ | - | - | constant-time 比較 |

## 一時停止 (Suspension)

Caller の一時停止情報を表す値。

| フィールド名 | 論理名 | 型 | 保持数 | 備考 |
| - | - | - | - | - |
| suspendedAt | 停止時刻 | Instant | 1 | |
| reason | 停止理由 | 文字列 | 0..1 | 任意 |

### 不変条件

- `reason` が指定される場合、1〜500 文字

## 取消 (Revocation)

Caller の永久取消情報を表す値。システム側からの取消 (規約違反 / 不正利用等) を表す。

| フィールド名 | 論理名 | 型 | 保持数 | 備考 |
| - | - | - | - | - |
| revokedAt | 取消時刻 | Instant | 1 | |

## アーカイブ (Archival)

Caller のアカウント閉鎖情報を表す値。Caller 本人の任意閉鎖、オペレータによる強制閉鎖、システム自動判断による閉鎖の 3 経路をすべて統一して保持する (ADR-006)。

| フィールド名 | 論理名 | 型 | 保持数 | 備考 |
| - | - | - | - | - |
| archivedAt | 閉鎖時刻 | Instant | 1 | |
| source | 起点 | ArchiveSource | 1 | 本人意思 / オペレータ / システム自動 のいずれか |

## アーカイブ起点 (ArchiveSource)

アカウント閉鎖の起点を識別する値 (本 BC 独自定義、Shared Kernel に含めない)。以下のいずれかを取る:

| variant | 引数 | 意味 |
| - | - | - |
| RequestedByCaller | - | Caller 本人によるアカウント閉鎖 (任意オプトアウト) |
| OperatorOverride | note: 文字列 | 運用側からの強制アーカイブ (規約違反 / 長期未使用 / 不正利用 等)。note は閉鎖理由の説明 |
| SystemAutomatic | trigger: 文字列 | システム判断による自動アーカイブ。trigger は判定根拠を示す機械可読な短い識別子 (例: `bounce.rate_exceeded`、`inactive.36months`、ADR-007 §2 の `namespace.suffix` 形式) |

### 不変条件

- `OperatorOverride.note` は 1 文字以上 500 文字以下
- `SystemAutomatic.trigger` は 1 文字以上 200 文字以下、ADR-007 §2 の `namespace.suffix` 形式に合致

## PII 消去理由 (PurgeReason)

`CallerPiiPurged` イベントの payload として用いる消去理由 (本 BC 独自定義、Shared Kernel に含めない、ADR-008 で確定)。以下のいずれかを取る:

| variant | 引数 | 意味 |
| - | - | - |
| OperatorOverride | note: 文字列 | operator が運用判断で消去を実行 (裁判所命令 / 規制当局請求 / セキュリティインシデント等) |
| AutomaticByRetention | retentionMonths: 整数 | データ保持期間経過による自動消去 (ADR-008 §3 で `retentionMonths = 36` を確定) |

### 不変条件

- `OperatorOverride.note` は 1 文字以上 500 文字以下
- `AutomaticByRetention.retentionMonths` は 1 以上の整数 (ADR-008 で 36 を確定値として運用)

## 検索条件 (Criteria)

`CallerReadRepository.search` の引数として用いる検索条件を表す値オブジェクト。指定されないフィールドはフィルタなし扱い。BC の命名規則に従い接頭辞は付けない (`Criteria`)。

| フィールド名 | 論理名 | 型 | 保持数 | 備考 |
| - | - | - | - | - |
| phase | 状態フェーズ | CallerStatePhase | 0..N | 指定状態のいずれかに該当する Caller を絞る |
| serviceAccountEmailDomain | SA email ドメイン | 文字列 | 0..1 | `@` 以降のドメイン部一致 |
| limit | 取得上限 | 整数 | 0..1 | 結果件数の上限 |
| offset | 取得開始位置 | 整数 | 0..1 | ページング用 |

### 不変条件

- `limit` が指定される場合、1 以上
- `offset` が指定される場合、0 以上
- `phase` のリストは空でない (指定する場合、最低 1 件)
- `serviceAccountEmailDomain` が指定される場合、1 文字以上

### 振る舞い

| メソッド名 | 引数 | 戻り値 | 区分 | 事前条件 | 事後条件 | 説明 |
| - | - | - | - | - | - | - |
| empty | - | Criteria | ファクトリ | - | - | 全フィールドが未指定の Criteria |
| isEmpty | - | 真偽値 | クエリ | - | - | 全フィールドが未指定か |

## 状態フェーズ (CallerStatePhase)

`CallerState` の variant 名を識別する軽量 enum。検索条件・ログ・状態の文字列化など、フィールドを伴わない参照に用いる。

以下のいずれかを取る:

| 物理名 | 論理名 | 終端 |
| - | - | - |
| Active | 有効 | |
| Suspended | 一時停止 | |
| Revoked | 取消 (システム側) | ✓ |
| Archived | アーカイブ (アカウント閉鎖) | ✓ |

### 振る舞い

| メソッド名 | 引数 | 戻り値 | 区分 | 説明 |
| - | - | - | - | - |
| canDispatch | - | 真偽値 | クエリ | `Active` のみ true |
| canTransitionTo | other: CallerStatePhase | 真偽値 | クエリ | 状態機械の遷移許容判定。Active → Suspended/Revoked/Archived、Suspended → Active/Revoked/Archived のみ true |
| isTerminal | - | 真偽値 | クエリ | `Revoked` または `Archived` のとき true |

## decide エラー (CallerDecideError)

`Caller.decide` が事前条件違反で失敗した際に返すエラー (本 BC 独自定義)。以下のいずれかを取る:

| variant | 引数 | 意味 |
| - | - | - |
| InvalidStateForCommand | currentPhase: CallerStatePhase, command: CallerCommand | 現状態でこのコマンドは適用不能 |
| AlreadyRegistered | - | NoCaller 以外で Register を要求 |
| WebhookNotConfigured | - | webhook 未設定なのに ClearWebhook / RotateWebhookSecret を要求 |

# 仕様 (Specification)

本 BC では Specification は使用しない (認可判定は `CallerStatePhase.canDispatch()` および `CallerState.canDispatch()` に集約される)。
将来 `RateLimitPolicy` / `QuotaPolicy` を Caller に追加した段階で `RateLimitSpec` 等の Specification を導入する余地がある。

# Shared Kernel 利用

| 利用箇所 | Shared Kernel 型 |
|---|---|
| CallerIdentifier の基底 | `Identifier` (`../_shared-kernel/identifier.md`) |
| timeline / archivedAt / suspendedAt / revokedAt フィールド | `Instant` / `Timeline` (`../_shared-kernel/instant-and-timeline.md`) |
| 入力検証 | `ValidationError` (`../_shared-kernel/validation-error.md`) |

# 関連

- 論理モデル: `../../domains/caller.md` (本 BC は完全一致)
- Published Language: `events.md`
- 永続化: `repositories.md`
- ADR-006: Archived 状態 / ArchiveSource / 3 経路
- ADR-008: PurgeReason / CallerPiiPurged Tombstone
- ADR-009 §9-7: 本 BC の 5 サービス
- ADR-010 §10-2: BC ごとモデル独立 (本 BC は論理モデル一致)
