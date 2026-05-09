module Main (main) where

import Crier.Delivery.UseCase.Placeholder qualified as UC

main :: IO ()
main = do
    putStrLn "crier-delivery-uc-retry-message placeholder"
    print UC.placeholder
