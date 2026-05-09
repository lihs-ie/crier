# crier ローカル開発用 Docker 環境

本番 (Cloud Run + Firestore + Pub/Sub + Eventarc) と同じイベントフローをローカルで再現する。

## 構成

```
docker/
├── compose.yaml               # 全 service 定義 + profiles
├── .env.local                 # ports / project id / builder tag
├── Dockerfile.builder         # 共通 cabal builder (一度だけ build)
├── firebase/                  # Firebase Emulator Suite (Firestore + Functions)
│   ├── firebase.json
│   ├── functions/             # Eventarc 代替: onDocumentWritten トリガー
│   └── ...
├── pubsub/init-pubsub.sh      # topic + push subscription 一括作成
├── packages/                  # source tree と対称、 35 binary 用 Dockerfile
│   ├── dispatch/{handlers,subscribers}/<name>/Dockerfile
│   ├── delivery/{handlers,subscribers}/<name>/Dockerfile
│   ├── caller-management/{handlers,subscribers}/<name>/Dockerfile
│   ├── template-management/handlers/<name>/Dockerfile
│   ├── suppression-and-opt-out/{handlers,subscribers}/<name>/Dockerfile
│   ├── webhook-ingestion/handlers/<name>/Dockerfile
│   └── cross-cutting/{outbox-publisher,audit-log-record-subscriber}/Dockerfile
└── scripts/                   # healthcheck / publish helper
```

## 前提

- Docker Desktop / Docker Engine v25 以降 (BuildKit + cache mount を使用)
- `just` (オプション、 各 task wrapper)
- `curl` + `python3` (Pub/Sub topic/sub 確認、 publish; macOS / Linux で標準同梱)

> Pub/Sub Emulator は REST API を直接叩いて操作するため `gcloud` CLI は不要。 `gcloud pubsub` は本番 API を見にいくため emulator には接続できない。

## 初回セットアップ

```bash
# 1. 共通 builder image を build (初回 20-40 分、 Haskell 全 35 binary を一気にビルド)
just rebuild-builder
# あるいは: docker compose -f docker/compose.yaml --profile build build crier-builder

# 2. core stack (emulators + firebase functions + pubsub-init) を起動
just up
# あるいは: docker compose -f docker/compose.yaml --profile core up -d

# 3. 起動確認
just ps
just topics      # 9 topics 表示されれば pubsub-init は成功
just ui          # http://localhost:4000 が開く
```

## profile 設計

| profile | 含む service | 用途 |
|---|---|---|
| `core` | firestore-emulator / pubsub-emulator / pubsub-init / firebase-functions | エミュレータのみ起動 (default) |
| `dispatch` | Dispatch BC handler 6 + subscriber 1 | BC 単位の app 起動 |
| `delivery` | Delivery BC handler 5 + subscriber 3 | 同上 |
| `caller-management` | CallerManagement BC handler 7 + subscriber 3 | 同上 |
| `template-management` | TemplateManagement BC handler 3 | 同上 |
| `suppression-and-opt-out` | SuppressionAndOptOut BC handler 1 + subscriber 3 | 同上 |
| `webhook-ingestion` | WebhookIngestion BC handler 1 | 同上 |
| `cross-cutting` | outbox-publisher + audit-log-record-subscriber | Eventarc/audit の app |
| `apps` | 上記 BC profile + `cross-cutting` の superset | 全 35 app を一括起動 |
| `build` | crier-builder image build 用 | run しない |

## 主要 host port

| service | host port | 説明 |
|---|---|---|
| firestore-emulator | 8080 | Firestore Native Emulator |
| pubsub-emulator | 8085 | Pub/Sub Emulator |
| firebase-functions (UI) | 4000 | Firebase Emulator UI (Firestore inspector) |
| firebase-functions (Hub) | 4400 | Emulator Hub |
| firebase-functions (Logging) | 4500 | Emulator log feed |
| firebase-functions (Functions) | 5001 | Functions Emulator HTTP |
| outbox-publisher | 18080 | cross-cutting outbox publisher |
| audit-log-record-subscriber | 18081 | cross-cutting audit log subscriber |
| 23 UC handler / 10 subscriber | 未公開 | 内部 DNS のみで他 service から到達 |

## イベントフローのローカル動作

```
[Domain code]
   ↓ Firestore write (Aggregate__<BC>__<Aggregate>/<id>/Events__Outbox/<eventId>)
[Firestore Emulator]
   ↓ onDocumentWritten (Firebase Functions Emulator: 6 trigger を fan-out)
[outbox-publisher container]   :18080
   ↓ HTTP POST → Pub/Sub publish
[Pub/Sub Emulator]
   ↓ push subscription
[各 Subscriber container] / [audit-log-record-subscriber]
```

`docker/firebase/functions/src/index.ts` の `aggregates` 配列が production Eventarc filter の代替。 Domain 設計で Aggregate 名が確定したら同期すること。

## end-to-end smoke test

```bash
# 1. core stack 起動
just up

# 2. cross-cutting + 検証したい BC を起動
just up-bc cross-cutting
just up-bc dispatch

# 3. Firebase UI から Firestore document を手動作成
#    Aggregate__Dispatch__MessageDispatch/test01/Events__Outbox/e1
just ui

# 4. Function trigger 発火と outbox-publisher への POST を確認
just logs firebase-functions
just logs crier-outbox-publisher

# 5. 直接 Pub/Sub publish して subscriber 動作確認
just publish dispatch.events '{"event":"smoke-test"}'
just logs crier-audit-log-record-subscriber

# 6. 停止
just down
```

## 高速イテレーションフロー

```bash
# Haskell ソース編集
vim packages/dispatch/src/Crier/Dispatch/UseCase/Foo.hs

# 変更影響を受ける binary だけ rebuild (cache mount で 30s〜3min)
just rebuild crier-dispatch-uc-message-dispatch

# restart
docker compose -f docker/compose.yaml restart crier-dispatch-uc-message-dispatch
```

cabal file (`*.cabal` / `cabal.project*`) を変更した場合は dependency graph が変わるため `just rebuild-builder` が必要。

## 既知の制約 / TODO

1. **Placeholder workaround**: 各 binary は `Main.hs` が即 exit するため entrypoint を `<bin>; exec sleep infinity` で wrap している。 各 Main.hs が Warp 起動 + `/healthz` を実装した時点で `docker/packages/**/Dockerfile` から `; exec sleep infinity` を削除し、 `compose.yaml` の `app-base` healthcheck を実 endpoint チェックに切り替える。
2. **Eventarc semantic gap**: 本番 Eventarc は collection prefix で filter 可能だが Firebase Functions Emulator は concrete document path を要求するため `aggregates` 配列を hard-code している。 新 Aggregate 追加時は `docker/firebase/functions/src/index.ts` も同期更新が必要。
3. **Push subscription auth**: 本番は OIDC bearer token 付きで push される。 ローカルは emulator 上の subscription なので token 無しで POST が来る。 各 Subscriber Main.hs は `PUBSUB_EMULATOR_HOST` 環境変数が set されている場合に token 検証を skip する慣用に従う想定。
4. **OTel collector 未配置**: `OTEL_EXPORTER_OTLP_ENDPOINT` を空文字で渡している。 ADR-009/010 のサイドカー観測性実装フェーズで `otel-collector` service を追加予定。
5. **初回 builder build 時間**: GHC 9.10.3 + Stackage LTS 24.38 の依存解決で 20-40 分掛かる。 BuildKit cache mount により 2 回目以降は 30s〜3min に短縮。
