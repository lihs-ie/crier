module Main (main) where

import Crier.TemplateManagement.UseCase.Placeholder qualified as UC

main :: IO ()
main = do
    putStrLn "crier-template-management-uc-create-template placeholder"
    print UC.placeholder
