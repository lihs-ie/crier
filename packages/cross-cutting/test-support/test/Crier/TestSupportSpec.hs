module Crier.TestSupportSpec (spec) where

import Crier.TestSupport (forgeWithSeed, stringMold)
import Test.Hspec

spec :: Spec
spec = describe "Crier.TestSupport" $ do
    it "Forger を再 export している (stringMold + forgeWithSeed)" $ do
        -- 同じ seed なら同じ値を返す forger 契約を smoke test。
        let value1 = forgeWithSeed (stringMold Nothing Nothing Nothing) Nothing 42
            value2 = forgeWithSeed (stringMold Nothing Nothing Nothing) Nothing 42
        value1 `shouldBe` value2

    it "異なる seed では異なる値が返る (確率的、 厳密同値ではないことを期待)" $ do
        let value1 = forgeWithSeed (stringMold Nothing Nothing Nothing) Nothing 1
            value2 = forgeWithSeed (stringMold Nothing Nothing Nothing) Nothing 2
        value1 `shouldNotBe` value2
