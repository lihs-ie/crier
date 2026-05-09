module MainSpec (spec) where

import Test.Hspec (Spec, describe, it, shouldBe)

spec :: Spec
spec =
    describe "placeholder" $
        it "compiles" $
            True `shouldBe` True
