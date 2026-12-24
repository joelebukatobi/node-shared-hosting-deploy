#!/usr/bin/env bash
# Smoke test: the routes we care about answer with the status codes we expect,
# including the ones that are supposed to fail.
#
# Usage: verify-remote-smoke.sh BASE_URL
set -euo pipefail

BASE_URL="${1:?BASE_URL required (e.g. https://example.com)}"
BASE_URL="${BASE_URL%/}"

expect_status() {
  local path="$1" expected="$2" code
  code="$(curl -sS -o /dev/null --max-time 30 -w '%{http_code}' "${BASE_URL}${path}")"
  if [[ "$code" != "$expected" ]]; then
    echo "::error::GET ${path} returned ${code}, expected ${expected}"
    exit 1
  fi
  echo "GET ${path} -> ${code}"
}

echo "Running smoke checks against ${BASE_URL}..."
expect_status "/" 200
expect_status "/health" 200
expect_status "/demo/400" 400
expect_status "/this-route-does-not-exist" 404
echo "Smoke checks passed"
