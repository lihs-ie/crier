module Crier.WebhookIngestion.Domain.PlaceholderSpec (spec) where

import Crier.WebhookIngestion.Domain.Placeholder (placeholder)
import Test.Hspec (Spec, describe, it, shouldBe)

spec :: Spec
spec =
    describe "placeholder" $
        it "is unit" $
            placeholder `shouldBe` ()
