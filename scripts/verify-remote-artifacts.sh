#!/usr/bin/env bash
# Prove the files we uploaded are the ones being served: the build stamp the
# server hands out over HTTP must equal the commit we just deployed.
#
# Usage: verify-remote-artifacts.sh BASE_URL EXPECTED_SHA [INITIAL_WAIT]
set -euo pipefail

BASE_URL="${1:?BASE_URL required (e.g. https://example.com)}"
EXPECTED_SHA="${2:?EXPECTED_SHA required (the deployed git SHA)}"
INITIAL_WAIT="${3:-0}"
BASE_URL="${BASE_URL%/}"

sleep "$INITIAL_WAIT"
echo "Verifying deployed artifacts at ${BASE_URL}..."

SERVED=""
for attempt in 1 2 3 4 5 6; do
  if SERVED="$(curl -sf --max-time 30 "${BASE_URL}/dist/asset-version.txt" 2>/dev/null | tr -d '[:space:]')" && [[ -n "$SERVED" ]]; then
    break
  fi
  SERVED=""
  echo "asset-version.txt not ready (attempt ${attempt}), retrying in 10s..."
  sleep 10
done

if [[ -z "$SERVED" ]]; then
  CODE="$(curl -sS -o /dev/null --max-time 30 -w '%{http_code}' "${BASE_URL}/dist/asset-version.txt" 2>/dev/null || echo 'no response')"
  echo "::error::Could not read /dist/asset-version.txt (last HTTP status: ${CODE})"
  exit 1
fi

if [[ "$SERVED" != "$EXPECTED_SHA" ]]; then
  echo "::error::The server is serving build ${SERVED}, but this deploy is ${EXPECTED_SHA}. The upload did not land, or the app was not restarted."
  exit 1
fi

echo "Build stamp matches the deployed commit"
