module Crier.Cross.SubscriberBase.PlaceholderSpec (spec) where

import Crier.Cross.SubscriberBase.Placeholder (placeholder)
import Test.Hspec (Spec, describe, it, shouldBe)

spec :: Spec
spec =
    describe "placeholder" $
        it "is unit" $
            placeholder `shouldBe` ()
