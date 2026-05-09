module Crier.WebhookIngestion.Capabilities.PlaceholderSpec (spec) where

import Crier.WebhookIngestion.Capabilities.Placeholder (placeholder)
import Test.Hspec (Spec, describe, it, shouldBe)

spec :: Spec
spec =
    describe "placeholder" $
        it "is unit" $
            placeholder `shouldBe` ()
