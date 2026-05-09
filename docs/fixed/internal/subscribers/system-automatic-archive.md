# SystemAutomaticArchiver (共通フレームワーク)

## 概要

ADR-006 §8 の SystemAutomatic 経路で Caller を自動アーカイブする Subscriber 群の **共通フレームワーク**。本ファイルは具体的な判定ロジックを持つ個別 Subscriber を定義するのではなく、すべての SystemAutomatic 経路 Subscriber が従うべき共通インターフェース・命名規約・冪等性方針・失敗時挙動を確定する (ADR-007)。

具体的な判定ロジック (バウンス率閃値超過、長期未使用、第三者通報 等) を持つ個別 Subscriber は、本ファイルの規約に従いつつ別 ADR と別 Subscriber 設計書で個別に確定する。本ファイルはそれら個別 Subscriber が継承すべき抽象的な契約を記述する。

## 種別

内部 (集約間整合性、自動アーカイブ判定)

## 共通インターフェース

すべての SystemAutomatic 経路 Subscriber は以下の契約を満たす。

### 必須要件

| 要件 | 内容 |
| - | - |
| 実装パターン | event-driven Subscriber (ADR-007 §1)。Scheduled Job への逸脱は個別 ADR で根拠を明記したうえで採用 |
| 副作用 | 単一 Caller に対する `Archive(source=SystemAutomatic(trigger))` コマンドの発行のみ。他コマンド / 外部 I/O を直接行わない |
| 判定ロジック | 純粋関数として表現可能 (Subscriber 自体は副作用を起こさず、判定結果を返す関数として実装) |
| trigger 文字列 | `namespace.suffix` 形式 (ADR-007 §2 の正規表現に合致)。1〜200 文字 |
| 冪等性 | `eventIdentifier` を冪等性キーとし、`expectedVersion` の楽観的並行制御で重複アーカイブを防止 |
| 監査 | `Archive` コマンドの結果として発行される `CallerArchived` イベントは AuditLogger が trigger 文字列をそのまま記録 |

### trigger 文字列の命名規約

ADR-007 §2 に従う。形式は `<namespace>.<suffix>` のドット区切り 2 セグメント。

- namespace: 1〜50 文字、`^[a-z][a-z_]*$` (trigger カテゴリを表す)
- suffix: 1〜100 文字、`^[a-z][a-z0-9_]*$` (具体的な判定条件を表す)
- 全長: 1〜200 文字

namespace 候補 (本ファイルでは予約しない、個別 trigger 起票時に採番):

| namespace | カテゴリ |
| - | - |
| bounce | バウンス率 / 配送失敗関連 |
| inactive | 長期未使用 |
| abuse | 不正利用 / 規約違反 |
| compliance | コンプライアンス起因 (法令違反 等) |

## 個別 Subscriber の起票プロセス

個別 trigger を追加するには、以下の順序で進める (ADR-007 §4 より)。

1. 新規 ADR を起票し、判定ロジック (起点イベント / 閃値 / 観測期間 / 計算方法 / 誤検知時の運用) と Subscriber/Job パターン選択根拠を確定する
2. `subscribers/<trigger-namespace>-<trigger-suffix>-archive.md` (例: `subscribers/bounce-rate-exceeded-archive.md`) として個別 Subscriber 設計書を作成する。本ファイルの「共通インターフェース」を継承する形で記述する
3. 本ファイルの「個別 trigger 一覧」セクション (下記) に行を追加する

## 個別 trigger 一覧

| trigger | 起票 ADR | Subscriber 設計書 | ステータス |
| - | - | - | - |
| (まだ起票されていない) | - | - | - |

> 注: 個別 trigger は本表に追加されるまで実装しない。MVP 範囲では SystemAutomatic 経路の自動アーカイブは存在せず、Caller アーカイブは RequestedByCaller (Caller 本人 UC) と OperatorOverride (operator UC) の 2 経路のみ稼働する。

## 共通シナリオテンプレート

個別 Subscriber が踏襲する共通シナリオを記述する。具体的な購読イベント・判定ロジックは個別 Subscriber で確定する。

### 共通シーケンス (テンプレート)

```mermaid
sequenceDiagram
    participant Bus as Pub/Sub
    participant Sub as <個別 Subscriber>
    participant ReadModel as <個別 ReadModel>
    participant CStore as CallerEventStore
    participant Caller as Caller (Decider)
    participant CBus as EventBus

    Bus->>Sub: deliver <購読イベント>
    Sub->>ReadModel: 集計値取得 (個別判定に必要なデータ)
    ReadModel-->>Sub: 集計値
    Sub->>Sub: 判定ロジック (純粋関数) → trigger 該当 / 非該当
    Note over Sub: trigger 非該当 → ack (副作用なし)
    Sub->>CStore: load(callerIdentifier)
    CStore-->>Sub: events[]
    Sub->>Caller: evolve(events) → state
    Note over Sub,Caller: state が Active / Suspended 以外 → skip
    Sub->>Caller: decide(Archive(SystemAutomatic(trigger)), state)
    Caller-->>Sub: [CallerArchived(SystemAutomatic(trigger))]
    Sub->>CStore: appends(callerIdentifier, [CallerArchived], expectedVersion)
    Sub->>CBus: publishes([CallerArchived])
```

### 共通詳細ステップ (テンプレート)

1. Pub/Sub message を受信
2. 個別 ReadModel または 別 EventStore から判定に必要な集計値を取得
3. 純粋関数として判定ロジックを実行し、trigger 該当 / 非該当を決定
   - 非該当 → ack して終了 (副作用なし)
4. `CallerEventStore.load(callerIdentifier)` で events を取得
5. evolve で `state` を復元
6. `state` を判定
   - `Active` または `Suspended` 以外 → 代替: **既終端 / 状態不適合**
7. `Caller.decide(Archive(source=SystemAutomatic(trigger)), state)` を呼ぶ
8. 戻り値: `[CallerArchived(source=SystemAutomatic(trigger))]`
9. `CallerEventStore.appends(callerIdentifier, [CallerArchived], expectedVersion=events.length)` で永続化
10. `EventBus.publishes([CallerArchived])` で発行

## 共通代替シナリオ

### 既終端 / 状態不適合

- **発生条件**: 詳細ステップ 6 で `state = NoCaller` / `Revoked` / `Archived` (理論上は判定対象外のはずだが、ReadModel と EventStore の eventual consistency によって観測しうる)
- **動作**: skip して ack
- **結果**: 副作用なし

### state 不整合 (InvalidStateForCommand)

- **発生条件**: 詳細ステップ 7 で `Caller.decide` が `CallerDecideError.InvalidStateForCommand` を返却 (ステップ 6 で先回り捕捉済みだが防御的に handling)
- **動作**: skip して ack
- **結果**: 副作用なし

### expectedVersion 競合

- **発生条件**: 詳細ステップ 9 で `CallerEventStore.appends` が `AppendError.ConcurrencyConflict` を返却 (並列で `archive-caller` UC、`operator-archive-caller` UC、別の SystemAutomatic Subscriber が同時実行)
- **動作**: 当該 Caller のみ最新 events を再 load → state 判定 → 既終端なら skip、`Active` / `Suspended` なら再度判定ロジックを実行 (個別 Subscriber の判定値が変わっている可能性があるため)
- **結果**: 楽観的同時実行制御で正しく解決

## 共通冪等性

- `eventIdentifier` (購読イベントの識別子) を冪等性キーとして扱う。
- 各 Caller レベルでは、状態判定 (既終端なら skip) と `expectedVersion` の楽観的同時実行制御により、`Archive` コマンドの重複発行を防ぐ。
- 同一 Caller に対し複数の SystemAutomatic Subscriber (例: `bounce.*` と `inactive.*` の両方) が判定 hit した場合、先勝ちでアーカイブが確定し、後勝ち側は `expectedVersion` 競合 → 既終端で skip する。後勝ち側の trigger 文字列は AuditLogger に記録されない (`CallerArchived` event 自体が発行されないため)。

## 共通失敗時挙動

| 失敗種別 | 対応 |
| - | - |
| ReadModel 取得エラー (一時的) | nack して Pub/Sub の自動 retry |
| Firestore load / append エラー (一時的) | nack して retry |
| expectedVersion mismatch | 当該 Caller を再 load して再評価 |
| 永続失敗 (DLQ 退避) | オペレータ通知 (重要度: 中、自動アーカイブの取りこぼしは Caller への通知不能 / プロバイダ評判悪化につながる可能性) |
| 個別判定ロジックの永続的エラー | DLQ + operator アラート (重要度: 高、判定ロジックバグの可能性、即時対応) |

## 共通関連集約 / Repository / Port

| 種別 | 名前 | メソッド | 用途 |
| - | - | - | - |
| EventStore | `CallerEventStore` | `load`, `appends` | Caller events 復元 + `CallerArchived` 永続化 |
| EventBus | (port) | `publishes` | ドメインイベント配信 |
| ReadRepository | (個別 Subscriber が指定) | (個別) | 判定に必要な集計値の取得 (例: 当該 Caller の bounce 数、最終 send-message 時刻 等) |

## 共通発行ドメインイベント

### 主シナリオ (trigger 該当)

- 各 Caller について `CallerArchived(eventIdentifier, callerIdentifier, occurredAt, eventVersion=1, source=SystemAutomatic(trigger))`

### 代替シナリオ (trigger 非該当 / 既終端 / 競合)

- なし

### 購読する Subscriber

`CallerArchived` event を購読する Subscriber は ADR-006 §7 / `domains/subscribers.md` を参照 (本ファイルから新たに購読関係を変更しない)。

## 備考

- 本ファイルは ADR-006 §8 / ADR-007 で確定した SystemAutomatic 経路の共通フレームワーク。個別 trigger ごとの Subscriber 設計書は本ファイルを継承する形で別途作成する。
- MVP 範囲では SystemAutomatic 経路の自動アーカイブは稼働しない。Caller アーカイブは RequestedByCaller (`archive-caller.md`) と OperatorOverride (`operator-archive-caller.md`) の 2 経路のみで運用する。
- 個別 trigger を追加する際は ADR-007 §4 のプロセスに従うこと。本ファイルの「個別 trigger 一覧」表を更新することで一覧性を保つ。
- 誤検知時の救済策は無く、`Archived` は不可逆 (ADR-006 §1)。誤検知された Caller は新規 SA email で再加入する必要があるため、閃値設計は十分に保守的に行う責任が個別 trigger ADR にある。
