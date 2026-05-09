# コンテキスト

- 共通概念 (全コンテキスト横断)

# 値オブジェクト

## タイムスタンプ (Instant)

UTC で正規化された日時を表す値。生のタイムゾーン付き日時とは区別し、ドメイン内のすべての時刻はこの型で扱う。

| フィールド名 | 論理名 | 型 | 保持数 | 備考 |
| - | - | - | - | - |
| value | 値 | 日時 | 1 | UTC |

### 不変条件

- タイムゾーンは UTC に正規化されている

### 振る舞い

| メソッド名 | 引数 | 戻り値 | 区分 | 事前条件 | 事後条件 | 説明 |
| - | - | - | - | - | - | - |
| from | value: 日時 | Instant | ファクトリ | - | - | UTC に正規化して構築 |
| isBefore | other: Instant | 真偽値 | クエリ | - | - | 自身が other より前か |
| isAfter | other: Instant | 真偽値 | クエリ | - | - | 自身が other より後か |
| equals | other: Instant | 真偽値 | クエリ | - | - | 値の同一性 |

## タイムライン (Timeline)

集約・値オブジェクトの作成・更新時刻を表す値。

| フィールド名 | 論理名 | 型 | 保持数 | 備考 |
| - | - | - | - | - |
| createdAt | 作成日時 | Instant | 1 | |
| updatedAt | 更新日時 | Instant | 1 | |

### 不変条件

- `createdAt` は `updatedAt` と同じか前

### 振る舞い

| メソッド名 | 引数 | 戻り値 | 区分 | 事前条件 | 事後条件 | 説明 |
| - | - | - | - | - | - | - |
| withUpdated | at: Instant | Timeline | コマンド (SEF) | at >= createdAt | updatedAt = at | updatedAt を更新した新しい Timeline を返す (Closure of Operations) |
| ageInSeconds | now: Instant | 整数 | クエリ | - | - | createdAt から now までの経過秒数。0 以上 |

## 検証エラー (ValidationError)

ドメインモデルの不変条件違反を構造化して表現する値。boundary レイヤーで HTTP ステータス・i18n メッセージへ exhaustive にマッピングできるよう、文字列ではなく variant で区別する。

以下のいずれかを取る:

| variant | 引数 | 意味 |
| - | - | - |
| RequiredFieldMissing | path: 文字列 | 必須フィールドが未設定 |
| OutOfRange | path: 文字列, min: 整数, max: 整数, actual: 整数 | 数値範囲外 |
| LengthOutOfRange | path: 文字列, min: 整数, max: 整数, actual: 整数 | 文字列長範囲外 |
| FormatViolation | path: 文字列, expected: 文字列 | 形式不正 (例: 「ULID 形式」「HTTPS URL」) |
| RegexMismatch | path: 文字列, pattern: 文字列 | 正規表現不一致 |
| ChannelMismatch | expected: Channel, actual: Channel | チャネル種別不一致 |
| UnknownVariableName | path: 文字列, known: 文字列 (1..N) | テンプレート変数名が未宣言 |
| DuplicateVariable | path: 文字列, name: 文字列 | 同名変数の重複 |
| InvariantViolated | path: 文字列, description: 文字列 | 上記に当てはまらない複合不変条件違反 (使用は最小限に留める) |

### 振る舞い

| メソッド名 | 引数 | 戻り値 | 区分 | 事前条件 | 事後条件 | 説明 |
| - | - | - | - | - | - | - |
| path | - | 文字列 | クエリ | - | - | 該当フィールドのパス |

## 拒否理由 (RejectionReason)

検証失敗による拒否の理由を構造化する値。Message / MessageDispatch の `Reject` コマンドおよびイベントの payload で用いる。

以下のいずれかを取る:

| variant | 引数 | 意味 |
| - | - | - |
| CallerInactive | - | Caller が `Active` でない (Suspended / Revoked) |
| TemplateNotActive | template: TemplateIdentifier | 参照テンプレートが `Active` でない |
| ChannelMismatch | expected: Channel, actual: Channel | sender / address / content のチャネル不一致 |
| QuotaExceeded | caller: CallerIdentifier | レート制限・配信枠超過 |
| ValidationFailed | errors: ValidationError (1..N) | 入力検証失敗 |
| AddressFormatInvalid | address: Channel | 宛先形式の検証失敗 (個別 Message 用) |

## キャンセル理由 (CancellationReason)

キャンセルの起点を区別する値。

以下のいずれかを取る:

| variant | 引数 | 意味 |
| - | - | - |
| RequestedByCaller | note: 文字列? | Caller が明示的にキャンセル |
| OperatorOverride | note: 文字列 | 運用者がキャンセル (note 必須) |
| SystemAbort | note: 文字列 | システム要因のキャンセル |

### 不変条件

- `note` (指定時) は 1〜500 文字
- `OperatorOverride` および `SystemAbort` の `note` は必須

## 消去理由 (PurgeReason)

PII 消去 (Tombstone Event) の起点を区別する値 (ADR-008)。Caller / SuppressionList / OptOutList の 3 集約共通で `CallerPiiPurged` / `SuppressionEntryPurged` / `OptOutEntryPurged` の payload に含まれる。

以下のいずれかを取る:

| variant | 引数 | 意味 |
| - | - | - |
| OperatorOverride | note: 文字列 | 運用者が運用判断で消去を実行 (裁判所命令 / 規制当局請求 / セキュリティインシデント等)。note 必須 |
| AutomaticByRetention | retentionMonths: 整数 | データ保持期間経過による自動消去 (ADR-008 §3 で 36 ヶ月確定) |

### 不変条件

- `OperatorOverride.note` は 1〜500 文字
- `AutomaticByRetention.retentionMonths` は 1 以上の整数

## 言語コード (Language)

言語コードを表す値。以下のいずれかを取る:

| 物理名 | 論理名 | 備考 |
| - | - | - |
| Japanese | 日本語 | |
| English | 英語 | |

## 言語マップ (I18nMap)

言語コードごとに対応する値を持つ写像。利用側で値の型を固定する (例: 多言語化された件名なら値型は `テンプレート名` 等のドメイン特有値オブジェクト)。

| フィールド名 | 論理名 | 型 | 保持数 | 備考 |
| - | - | - | - | - |
| entries | エントリ | (Language, 値) のペア | 1..N | 言語ごとに 1 件、重複不可 |

### 不変条件

- `entries` の `Language` は重複しない
- `entries` は少なくとも 1 件

### 振る舞い

| メソッド名 | 引数 | 戻り値 | 区分 | 事前条件 | 事後条件 | 説明 |
| - | - | - | - | - | - | - |
| from | entries: (Language, 値) のペア (1..N) | I18nMap | ファクトリ | - | - | 重複検証付き。違反時は ValidationError を返す |
| lookup | language: Language | 値 | クエリ | - | - | 該当言語の値を返す。未登録時は 0..1 として未指定扱い |
| languages | 1..N | Language | クエリ | - | - | 登録済み言語の集合 |

## タイムゾーン (Timezone)

タイムゾーンを表す値。

| フィールド名 | 論理名 | 型 | 保持数 | 備考 |
| - | - | - | - | - |
| value | 値 | 文字列 | 1 | |

### 不変条件

- 値は IANA Time Zone Database に登録されたゾーン名 (例: `Asia/Tokyo`, `America/Los_Angeles`, `UTC`)
- 1〜64 文字

### 振る舞い

| メソッド名 | 引数 | 戻り値 | 区分 | 事前条件 | 事後条件 | 説明 |
| - | - | - | - | - | - | - |
| from | value: 文字列 | Timezone | ファクトリ | - | - | IANA ゾーン名検証付き。違反時は ValidationError を返す |
| equals | other: Timezone | 真偽値 | クエリ | - | - | 値の同一性 |

## スケジュール (Schedule)

メッセージの予約配信スケジュールを表す値。

| フィールド名 | 論理名 | 型 | 保持数 | 備考 |
| - | - | - | - | - |
| scheduledAt | 配信予定時刻 | Instant | 1 | |
| timezone | タイムゾーン | Timezone | 0..1 | QuietHours 判定など、受信者ローカル時刻が必要な場合に指定 |
| latestAcceptableAt | 最終許容配信時刻 | Instant | 0..1 | この時刻を超えても未配信の場合は失敗扱い (TTL) |

### 不変条件

- `latestAcceptableAt` が指定される場合、`scheduledAt` 以降の時刻

### 振る舞い

| メソッド名 | 引数 | 戻り値 | 区分 | 事前条件 | 事後条件 | 説明 |
| - | - | - | - | - | - | - |
| from | scheduledAt: Instant, timezone: Timezone (0..1), latestAcceptableAt: Instant (0..1) | Schedule | ファクトリ | - | - | 範囲整合検証付き。違反時は ValidationError を返す |
| isReadyAt | now: Instant | 真偽値 | クエリ | - | - | `now >= scheduledAt` |
| isExpired | now: Instant | 真偽値 | クエリ | - | - | `latestAcceptableAt` 指定時、`now > latestAcceptableAt`。未指定時は常に false |
| postponed | by: 期間 | Schedule | クエリ (SEF) | - | - | scheduledAt += by, latestAcceptableAt += by (指定時) を反映した新 Schedule を返す (Closure of Operations) |

> 注: コンテンツ (Content) はチャネル別の構造が必要なため、`message.md` 側で channel ごとの variant を持つ値オブジェクトとして定義する。
