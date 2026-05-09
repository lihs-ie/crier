module Main (main) where

import Crier.CallerManagement.UseCase.Placeholder qualified as UC

main :: IO ()
main = do
    putStrLn "crier-caller-management-uc-archive-caller placeholder"
    print UC.placeholder
