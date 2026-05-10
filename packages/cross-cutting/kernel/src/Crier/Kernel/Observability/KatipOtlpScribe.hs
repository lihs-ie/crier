{- | katip の 'Scribe' を OTLP (OpenTelemetry Protocol) で OTel Collector へ
  送信するための実装。 ADR-010 §10-6 サイドカーパターンに従い、
  アプリ本体は katip API のみを使用し、 Cloud Logging / Cloud Trace 等の
  sink には直接依存しない。

  実装は段階的に進める (cross-cutting-implementation-spec.md §1-2.1):

  * Phase 1 (本 module 現状): stdout への 'mkHandleScribe' フォールバック。
    'OTEL_EXPORTER_OTLP_ENDPOINT' 環境変数の有無に関わらず stdout 出力。
  * Phase 2: 'otlpEndpoint = Just _' の場合に OTLP exporter を使い
    OTel Collector に push (同期 push)。
  * Phase 3: 'BatchLogRecordProcessor' + worker thread + drop counter +
    trace context 関連付け。

  公開シグネチャ ('makeOtlpScribe') は Phase 1〜3 で固定し、 内部実装のみ差替可能とする。
-}
module Crier.Kernel.Observability.KatipOtlpScribe (
    OtlpScribeConfig (..),
    OtlpProtocol (..),
    defaultOtlpScribeConfigFromEnvironment,
    makeOtlpScribe,
) where

import Data.HashMap.Strict (HashMap)
import Data.HashMap.Strict qualified as HashMap
import Data.Text (Text)
import Data.Text qualified as Text
import Katip (
    ColorStrategy (ColorIfTerminal),
    Scribe,
    Severity,
    Verbosity,
    mkHandleScribe,
    permitItem,
 )
import System.Environment (lookupEnv)
import System.IO (stdout)

-- | OTLP exporter プロトコル選択。 Phase 2 で OTLP gRPC / HTTP の差替に使う。
data OtlpProtocol
    = OtlpGrpc
    | OtlpHttpProtobuf
    | OtlpHttpJson
    deriving stock (Eq, Show)

{- | OTLP scribe の設定。

  * 'otlpEndpoint' が 'Nothing' (環境変数 未設定 or 空文字) の場合、
    'makeOtlpScribe' は katip 標準の stdout 出力 scribe にフォールバックする。
  * 'Just url' の場合、 Phase 2 実装で OTLP exporter (gRPC / HTTP) で
    OTel Collector に push する想定 (現状は同じく stdout フォールバック)。
-}
data OtlpScribeConfig = OtlpScribeConfig
    { otlpEndpoint :: Maybe Text
    -- ^ 例: @http://otel-collector:4317@ (gRPC) / @http://otel-collector:4318@ (HTTP)
    , otlpProtocol :: OtlpProtocol
    -- ^ デフォルト 'OtlpGrpc'
    , otlpServiceName :: Text
    -- ^ Resource attribute @service.name@ に対応 (Cloud Run service 名)
    , otlpResourceAttributes :: HashMap Text Text
    -- ^ 追加 resource attribute (例: @deployment.environment=prod@)
    }
    deriving stock Show

{- | 環境変数から 'OtlpScribeConfig' を構築する。

  解決対象:

  * @OTEL_EXPORTER_OTLP_ENDPOINT@ — 空文字 / 未設定 → 'Nothing'
  * @OTEL_EXPORTER_OTLP_PROTOCOL@ — @grpc@ / @http\/protobuf@ / @http\/json@、
    未設定 / 不正値は 'OtlpGrpc'
  * @OTEL_SERVICE_NAME@ — 未設定なら引数 'defaultServiceName' を使用
  * @OTEL_RESOURCE_ATTRIBUTES@ — @key=value,key=value@ 形式
-}
defaultOtlpScribeConfigFromEnvironment :: Text -> IO OtlpScribeConfig
defaultOtlpScribeConfigFromEnvironment defaultServiceName = do
    endpoint <- lookupEnv "OTEL_EXPORTER_OTLP_ENDPOINT"
    protocol <- lookupEnv "OTEL_EXPORTER_OTLP_PROTOCOL"
    service <- lookupEnv "OTEL_SERVICE_NAME"
    attributes <- lookupEnv "OTEL_RESOURCE_ATTRIBUTES"
    pure
        OtlpScribeConfig
            { otlpEndpoint = nonEmpty (Text.pack <$> endpoint)
            , otlpProtocol = parseProtocol (Text.pack <$> protocol)
            , otlpServiceName = maybe defaultServiceName Text.pack service
            , otlpResourceAttributes = maybe HashMap.empty (parseResourceAttributes . Text.pack) attributes
            }

nonEmpty :: Maybe Text -> Maybe Text
nonEmpty (Just t) | not (Text.null t) = Just t
nonEmpty _ = Nothing

parseProtocol :: Maybe Text -> OtlpProtocol
parseProtocol = \case
    Just "http/protobuf" -> OtlpHttpProtobuf
    Just "http/json" -> OtlpHttpJson
    _ -> OtlpGrpc

{- | @key1=value1,key2=value2@ 形式の文字列を 'HashMap' に変換する。
  key と value の前後 whitespace は trim する。 value が空のペアは捨てる。
-}
parseResourceAttributes :: Text -> HashMap Text Text
parseResourceAttributes raw =
    HashMap.fromList
        [ (Text.strip key, Text.strip value)
        | pair <- Text.splitOn "," raw
        , let (key, valueRaw) = Text.breakOn "=" pair
        , not (Text.null (Text.strip key))
        , not (Text.null valueRaw)
        , let value = Text.drop 1 valueRaw
        , not (Text.null (Text.strip value))
        ]

{- | katip 'Scribe' を構築する。 Phase 1 では stdout 出力にフォールバック。

  __公開シグネチャは Phase 1〜3 で固定__:
  呼び出し側 (各 BC handler の Main.hs) は本関数の signature 変更無しに
  Phase 進行で内部実装の差替を享受できる。
-}
makeOtlpScribe :: OtlpScribeConfig -> Severity -> Verbosity -> IO Scribe
makeOtlpScribe config minSeverity verbosity = case otlpEndpoint config of
    -- TODO Phase 2: 'Just _' のとき hs-opentelemetry-exporter-otlp 経由で
    --   OTel Collector に push する。 'config.otlpResourceAttributes' を OTLP
    --   Resource attributes に詰める。
    Just _ -> stdoutFallback
    Nothing -> stdoutFallback
  where
    stdoutFallback =
        mkHandleScribe ColorIfTerminal stdout (permitItem minSeverity) verbosity
