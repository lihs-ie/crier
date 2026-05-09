module Main (main) where

import Crier.SuppressionAndOptOut.UseCase.Placeholder qualified as UC

main :: IO ()
main = do
    putStrLn "crier-suppression-and-opt-out-uc-operator-purge-suppression-entries placeholder"
    print UC.placeholder
