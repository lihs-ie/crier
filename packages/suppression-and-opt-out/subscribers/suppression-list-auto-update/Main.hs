module Main (main) where

import Crier.SuppressionAndOptOut.Subscriber.Placeholder qualified as Sub

main :: IO ()
main = do
    putStrLn "crier-suppression-and-opt-out-sub-suppression-list-auto-update placeholder"
    print Sub.placeholder
