module Crier.TemplateManagement.Domain.PlaceholderSpec (spec) where

import Crier.TemplateManagement.Domain.Placeholder (placeholder)
import Test.Hspec (Spec, describe, it, shouldBe)

spec :: Spec
spec =
    describe "placeholder" $
        it "is unit" $
            placeholder `shouldBe` ()
