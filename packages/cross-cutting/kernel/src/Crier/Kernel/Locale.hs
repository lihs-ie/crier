{-# LANGUAGE DeriveAnyClass #-}
{-# LANGUAGE DerivingStrategies #-}

module Crier.Kernel.Locale (
    Language (..),
    I18nMap,
    newI18nMap,
) where

import Data.HashMap.Strict (HashMap, fromList)
import Data.Hashable (Hashable)
import GHC.Generics (Generic)

data Language
    = Japanese
    | English
    deriving (Show, Eq, Read, Bounded, Enum, Generic)
    deriving anyclass Hashable

newtype I18nMap v = I18nMap (HashMap Language v)

newI18nMap :: [(Language, v)] -> I18nMap v
newI18nMap = I18nMap . fromList
