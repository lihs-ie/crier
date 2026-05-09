module Crier.WebhookIngestion.Subscriber.PlaceholderSpec (spec) where

import Crier.WebhookIngestion.Subscriber.Placeholder (placeholder)
import Test.Hspec (Spec, describe, it, shouldBe)

spec :: Spec
spec =
    describe "placeholder" $
        it "is unit" $
            placeholder `shouldBe` ()
