#!/usr/bin/env sh
# Pub/Sub Emulator healthcheck (container 内から自身に curl)
set -e
curl -fsS "http://localhost:8085/" >/dev/null
