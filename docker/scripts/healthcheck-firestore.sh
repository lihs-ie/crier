#!/usr/bin/env sh
# Firestore Emulator healthcheck (container 内から自身に curl)
set -e
curl -fsS "http://localhost:8080/" >/dev/null
