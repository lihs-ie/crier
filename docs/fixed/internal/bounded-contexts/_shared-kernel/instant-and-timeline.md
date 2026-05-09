# タイムスタンプとタイムライン (Instant / Timeline)

# コンテキスト

- 全 BC 横断の共通基盤
- 時刻表現と作成・更新時刻の組
- 一次ソース: `../../domains/common.md` §タイムスタンプ §タイムライン

# 値オブジェクト

## タイムスタンプ (Instant)

UTC に正規化された時刻を表す値オブジェクト。タイムゾーン付きの入力は UTC へ変換して保持する。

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

集約・エンティティの作成日時と最終更新日時の組を表す値オブジェクト。

| フィールド名 | 論理名 | 型 | 保持数 | 備考 |
| - | - | - | - | - |
| createdAt | 作成日時 | Instant | 1 | |
| updatedAt | 更新日時 | Instant | 1 | |

### 不変条件

- `createdAt` は `updatedAt` と同じか前

### 振る舞い

| メソッド名 | 引数 | 戻り値 | 区分 | 事前条件 | 事後条件 | 説明 |
| - | - | - | - | - | - | - |
| withUpdated | at: Instant | Timeline | コマンド (SEF) | at >= createdAt | updatedAt = at | updatedAt を更新した新しい Timeline を返す |
| ageInSeconds | now: Instant | 整数 | クエリ | - | - | createdAt から now までの経過秒数。0 以上 |

## 利用文脈

- 全集約のフィールドとしてイベントに付随する時刻を保持する
- DomainEvent envelope の `occurredAt` フィールドとして利用される
- ReadModel の `timeline.createdAt` / `timeline.updatedAt` で検索条件に使う

## 関連

- ADR-010 §10-3 (Shared Kernel 範囲)
- `../../domains/common.md` §タイムスタンプ §タイムライン (一次ソース)
