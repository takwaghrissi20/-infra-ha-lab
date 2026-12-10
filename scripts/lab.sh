#!/usr/bin/env bash
# Runs a Makefile target inside the toolbox container: ./scripts/lab.sh up
set -euo pipefail
cd "$(dirname "$0")/.."
docker network inspect kind >/dev/null 2>&1 || docker network create kind >/dev/null
exec docker compose run --rm toolbox make "$@"
