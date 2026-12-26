#!/bin/bash
# Runs a command with the local test site up: with-test-site.sh <command...>
# The address is in VIDKAP_TEST_SERVER. The site is stopped again afterwards.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
port="${VIDKAP_TEST_PORT:-8765}"

"$root/e2e/make-media.sh" "$root/e2e/.media"
node "$root/e2e/server.mjs" "$port" >/dev/null &
site=$!
trap 'kill $site 2>/dev/null' EXIT
for _ in $(seq 50); do curl -fs "http://localhost:$port/" >/dev/null && break; sleep 0.1; done

VIDKAP_TEST_SERVER="http://localhost:$port" "$@"
