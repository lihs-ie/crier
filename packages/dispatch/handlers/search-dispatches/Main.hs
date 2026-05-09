module Main (main) where

import Crier.Dispatch.UseCase.Placeholder qualified as UC

main :: IO ()
main = do
    putStrLn "crier-dispatch-uc-search-dispatches placeholder"
    print UC.placeholder
