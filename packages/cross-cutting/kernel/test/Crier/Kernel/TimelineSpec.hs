{-# LANGUAGE OverloadedRecordDot #-}
{-# LANGUAGE OverloadedStrings #-}

module Crier.Kernel.TimelineSpec (spec) where

import Crier.Kernel.Timeline (Timeline (createdAt), createdAt, newTimeline, updatedAt)
import Crier.Kernel.Validation (ValidationError (InvariantViolated, description, path))
import Data.Foldable (forM_)
import Data.Time (addUTCTime, getCurrentTime, nominalDay)
import Test.Hspec (Spec, describe, expectationFailure, it, runIO, shouldBe)

spec :: Spec
spec = do
    describe "Timeline" $ do
        describe "newTimeline" $ do
            describe "successfully with" $ do
                now <- runIO getCurrentTime
                let cases =
                        [ ("same times.", now, now)
                        , ("createdAt before updatedAt.", addUTCTime (-nominalDay) now, now)
                        ]
                forM_ cases $ \(label, createdAt, updatedAt) ->
                    it label $ do
                        let timeline = newTimeline createdAt updatedAt
                        case timeline of
                            Left _ -> expectationFailure "expected Right, got ValidationError."
                            Right value -> do
                                value.createdAt `shouldBe` createdAt
                                value.updatedAt `shouldBe` updatedAt

            describe "unsuccessfully" $ do
                it "when createdAt after updatedAt." $ do
                    createdAt' <- getCurrentTime
                    let updatedAt' = addUTCTime (-nominalDay) createdAt'
                    newTimeline createdAt' updatedAt'
                        `shouldBe` Left InvariantViolated {path = "Timeline", description = "createdAt must be on or before updatedAt"}
