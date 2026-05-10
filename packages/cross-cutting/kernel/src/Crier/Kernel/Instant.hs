module Crier.Kernel.Instant (
    Instant,
    from,
) where

import Data.Time (UTCTime)

newtype Instant = Instant UTCTime deriving (Show, Eq, Ord)

from :: UTCTime -> Instant
from = Instant
