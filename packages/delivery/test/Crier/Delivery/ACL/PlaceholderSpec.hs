module Crier.Delivery.ACL.PlaceholderSpec (spec) where

import Crier.Delivery.ACL.Placeholder (placeholder)
import Test.Hspec (Spec, describe, it, shouldBe)

spec :: Spec
spec =
    describe "placeholder" $
        it "is unit" $
            placeholder `shouldBe` ()
