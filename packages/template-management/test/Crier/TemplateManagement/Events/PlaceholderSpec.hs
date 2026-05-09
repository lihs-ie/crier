module Crier.TemplateManagement.Events.PlaceholderSpec (spec) where

import Crier.TemplateManagement.Events.Placeholder (placeholder)
import Test.Hspec (Spec, describe, it, shouldBe)

spec :: Spec
spec =
    describe "placeholder" $
        it "is unit" $
            placeholder `shouldBe` ()
