module Crier.SuppressionAndOptOut.Subscriber.PlaceholderSpec (spec) where

import Crier.SuppressionAndOptOut.Subscriber.Placeholder (placeholder)
import Test.Hspec (Spec, describe, it, shouldBe)

spec :: Spec
spec =
    describe "placeholder" $
        it "is unit" $
            placeholder `shouldBe` ()
