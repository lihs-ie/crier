{-# LANGUAGE OverloadedStrings #-}

module Crier.Kernel.ChannelSpec (spec) where

import Crier.Kernel.Channel
import Data.Foldable (forM_)
import Data.Text (pack)
import Test.Hspec (Spec, describe, it, shouldBe)

spec :: Spec
spec = do
    describe "Channel" $ do
        describe "name" $ do
            let cases =
                    [ ("Email", Email)
                    , ("SMS", SMS)
                    , ("PushFCM", PushFCM)
                    , ("PushAPNs", PushAPNs)
                    , ("LINE", LINE)
                    , ("Slack", Slack)
                    ]
            forM_ cases $ \(expected, channel) ->
                it ("returns " <> expected <> " for " <> show channel) $ do
                    name channel `shouldBe` pack expected
