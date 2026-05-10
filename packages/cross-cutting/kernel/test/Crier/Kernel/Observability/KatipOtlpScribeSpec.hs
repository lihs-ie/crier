module Crier.Kernel.Observability.KatipOtlpScribeSpec (spec) where

import Crier.Kernel.Observability.KatipOtlpScribe (
    OtlpProtocol (..),
    OtlpScribeConfig (..),
    defaultOtlpScribeConfigFromEnvironment,
    makeOtlpScribe,
 )
import Data.HashMap.Strict qualified as HashMap
import Katip qualified
import System.Environment (setEnv, unsetEnv)
import Test.Hspec

{- | テスト前に OTLP 関連 環境変数 を全 unset する helper。 並列実行されない前提
  (hspec 既定は逐次)。
-}
clearEnvironment :: IO ()
clearEnvironment = do
    unsetEnv "OTEL_EXPORTER_OTLP_ENDPOINT"
    unsetEnv "OTEL_EXPORTER_OTLP_PROTOCOL"
    unsetEnv "OTEL_SERVICE_NAME"
    unsetEnv "OTEL_RESOURCE_ATTRIBUTES"

spec :: Spec
spec = describe "Crier.Kernel.Observability.KatipOtlpScribe" $ do
    describe "defaultOtlpScribeConfigFromEnvironment" $ do
        it "OTEL_EXPORTER_OTLP_ENDPOINT が未設定なら otlpEndpoint == Nothing" $ do
            clearEnvironment
            config <- defaultOtlpScribeConfigFromEnvironment "default-svc"
            otlpEndpoint config `shouldBe` Nothing

        it "OTEL_EXPORTER_OTLP_ENDPOINT が空文字でも otlpEndpoint == Nothing" $ do
            clearEnvironment
            setEnv "OTEL_EXPORTER_OTLP_ENDPOINT" ""
            config <- defaultOtlpScribeConfigFromEnvironment "default-svc"
            otlpEndpoint config `shouldBe` Nothing

        it "OTEL_EXPORTER_OTLP_ENDPOINT に値があれば Just で返る" $ do
            clearEnvironment
            setEnv "OTEL_EXPORTER_OTLP_ENDPOINT" "http://otel-collector:4317"
            config <- defaultOtlpScribeConfigFromEnvironment "default-svc"
            otlpEndpoint config `shouldBe` Just "http://otel-collector:4317"

        it "OTEL_SERVICE_NAME が未設定なら defaultServiceName 引数を採用する" $ do
            clearEnvironment
            config <- defaultOtlpScribeConfigFromEnvironment "fallback-svc"
            otlpServiceName config `shouldBe` "fallback-svc"

        it "OTEL_SERVICE_NAME に値があれば 環境変数値が優先される" $ do
            clearEnvironment
            setEnv "OTEL_SERVICE_NAME" "env-svc"
            config <- defaultOtlpScribeConfigFromEnvironment "fallback-svc"
            otlpServiceName config `shouldBe` "env-svc"

        it "OTEL_EXPORTER_OTLP_PROTOCOL のデフォルトは OtlpGrpc" $ do
            clearEnvironment
            config <- defaultOtlpScribeConfigFromEnvironment "default-svc"
            otlpProtocol config `shouldBe` OtlpGrpc

        it "OTEL_EXPORTER_OTLP_PROTOCOL = http/protobuf を解決する" $ do
            clearEnvironment
            setEnv "OTEL_EXPORTER_OTLP_PROTOCOL" "http/protobuf"
            config <- defaultOtlpScribeConfigFromEnvironment "default-svc"
            otlpProtocol config `shouldBe` OtlpHttpProtobuf

        it "OTEL_EXPORTER_OTLP_PROTOCOL = http/json を解決する" $ do
            clearEnvironment
            setEnv "OTEL_EXPORTER_OTLP_PROTOCOL" "http/json"
            config <- defaultOtlpScribeConfigFromEnvironment "default-svc"
            otlpProtocol config `shouldBe` OtlpHttpJson

        it "OTEL_EXPORTER_OTLP_PROTOCOL に不正値が来ても OtlpGrpc にフォールバック" $ do
            clearEnvironment
            setEnv "OTEL_EXPORTER_OTLP_PROTOCOL" "carrier-pigeon"
            config <- defaultOtlpScribeConfigFromEnvironment "default-svc"
            otlpProtocol config `shouldBe` OtlpGrpc

        it "OTEL_RESOURCE_ATTRIBUTES を HashMap に parse する" $ do
            clearEnvironment
            setEnv "OTEL_RESOURCE_ATTRIBUTES" "deployment.environment=prod,foo=bar"
            config <- defaultOtlpScribeConfigFromEnvironment "default-svc"
            otlpResourceAttributes config
                `shouldBe` HashMap.fromList
                    [ ("deployment.environment", "prod")
                    , ("foo", "bar")
                    ]

        it "OTEL_RESOURCE_ATTRIBUTES の前後 whitespace は trim される" $ do
            clearEnvironment
            setEnv "OTEL_RESOURCE_ATTRIBUTES" "  a = 1 ,  b = 2  "
            config <- defaultOtlpScribeConfigFromEnvironment "default-svc"
            otlpResourceAttributes config `shouldBe` HashMap.fromList [("a", "1"), ("b", "2")]

        it "OTEL_RESOURCE_ATTRIBUTES の value 空ペアは捨てられる" $ do
            clearEnvironment
            setEnv "OTEL_RESOURCE_ATTRIBUTES" "a=1,b=,c=3"
            config <- defaultOtlpScribeConfigFromEnvironment "default-svc"
            otlpResourceAttributes config `shouldBe` HashMap.fromList [("a", "1"), ("c", "3")]

    describe "makeOtlpScribe" $ do
        it "Phase 1 では endpoint = Nothing でも Scribe を構築できる (例外を投げない)" $ do
            let config =
                    OtlpScribeConfig
                        { otlpEndpoint = Nothing
                        , otlpProtocol = OtlpGrpc
                        , otlpServiceName = "test-svc"
                        , otlpResourceAttributes = HashMap.empty
                        }
            _ <- makeOtlpScribe config Katip.InfoS Katip.V0
            pure ()

        it "Phase 1 では endpoint = Just _ でも fallback で Scribe を返す" $ do
            -- Phase 2 で実装差替後はこの test の期待値が変わる予定。
            let config =
                    OtlpScribeConfig
                        { otlpEndpoint = Just "http://otel-collector:4317"
                        , otlpProtocol = OtlpGrpc
                        , otlpServiceName = "test-svc"
                        , otlpResourceAttributes = HashMap.fromList [("environment", "test")]
                        }
            _ <- makeOtlpScribe config Katip.InfoS Katip.V0
            pure ()
