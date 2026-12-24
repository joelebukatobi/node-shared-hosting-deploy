#!/usr/bin/env bash
# Prove the deployed app is up, stays up, and is running the commit we shipped.
#
# Usage: verify-remote-health.sh HEALTH_URL [INITIAL_WAIT] [INTERVAL_WAIT] [MIN_UPTIME_GROWTH] [BOOT_TIMEOUT] [BOOT_RETRY_INTERVAL]
# Reads EXPECTED_ASSET_VERSION (the git SHA) and EXPECTED_ENV from the environment.
set -euo pipefail

HEALTH_URL="${1:?HEALTH_URL required}"
INITIAL_WAIT="${2:-20}"
INTERVAL_WAIT="${3:-15}"
MIN_UPTIME_GROWTH="${4:-10}"
# How long to keep waiting for the app to answer at all after a restart.
# Passenger cold-boots on shared hosting; the first request starts the app, and
# that can take well over a minute, so a short fixed retry count reports a
# perfectly good release as a failed deploy.
BOOT_TIMEOUT="${5:-300}"
BOOT_RETRY_INTERVAL="${6:-10}"

EXPECTED_ASSET_VERSION="${EXPECTED_ASSET_VERSION:-}"
EXPECTED_ENV="${EXPECTED_ENV:-}"

echo "Waiting ${INITIAL_WAIT}s for the app to settle after deploy..."
sleep "$INITIAL_WAIT"

is_valid_json() {
  node -e "
    let data = '';
    process.stdin.on('data', (chunk) => { data += chunk; });
    process.stdin.on('end', () => {
      try { JSON.parse(data); process.exit(0); } catch { process.exit(1); }
    });
  "
}

# Succeeds only if the response is valid JSON. It deliberately does NOT gate on
# the HTTP status: the app answers 503 with a real JSON body when it is unhealthy,
# and that body is the diagnosis. A non-JSON body (an HTML gateway error page while
# Passenger is still booting) counts as "not up yet".
fetch_health() {
  local response
  response=$(curl -sS --max-time 30 "$HEALTH_URL") || return 1
  echo "$response" | is_valid_json || return 1
  echo "$response"
}

# One line saying what the URL actually returned, so a red run shows whether it
# was a timeout, an error page from the host, or the wrong site entirely.
describe_response() {
  local out status body
  out=$(curl -sS --max-time 30 -w $'\n%{http_code}' "$HEALTH_URL" 2>&1) || {
    echo "no response (${out//$'\n'/ })"
    return
  }
  status="${out##*$'\n'}"
  body="${out%$'\n'*}"
  body=$(printf '%s' "$body" | tr '\n' ' ' \
    | sed -E -e 's/<(style|script)[^>]*>[^<]*<\/(style|script)>/ /g' -e 's/<[^>]*>/ /g' \
    | tr -s '[:space:]' ' ' | cut -c1-160)
  echo "HTTP ${status}: ${body}"
}

BODY=""
LAST_RESPONSE=""
attempt=0
boot_deadline=$((SECONDS + BOOT_TIMEOUT))
while :; do
  attempt=$((attempt + 1))
  if BODY=$(fetch_health 2>/dev/null); then
    echo "Health answered on attempt ${attempt} after ${SECONDS}s."
    break
  fi
  BODY=""
  LAST_RESPONSE=$(describe_response)
  if (( SECONDS + BOOT_RETRY_INTERVAL >= boot_deadline )); then
    break
  fi
  echo "Health attempt ${attempt} failed (${SECONDS}s elapsed, giving it up to ${BOOT_TIMEOUT}s): ${LAST_RESPONSE}"
  sleep "$BOOT_RETRY_INTERVAL"
done

if [[ -z "$BODY" ]]; then
  echo "::error::No valid JSON from ${HEALTH_URL} after ${SECONDS}s (${attempt} attempts). Last response: ${LAST_RESPONSE}"
  echo "Check the app's stderr.log. Common causes: missing node_modules, an app that crashes on boot, the app paused in cPanel, or an Application URL that does not match this domain (requests never reach Passenger)."
  exit 1
fi

read_field() {
  node -e "
    let data = '';
    process.stdin.on('data', (chunk) => { data += chunk; });
    process.stdin.on('end', () => {
      const value = JSON.parse(data)['$1'];
      if (value === undefined || value === null || value === '') process.exit(2);
      process.stdout.write(String(value));
    });
  "
}

validate_checks() {
  node -e "
    let data = '';
    process.stdin.on('data', (chunk) => { data += chunk; });
    process.stdin.on('end', () => {
      const body = JSON.parse(data);
      const [expectedAsset, expectedEnv] = [process.argv[1], process.argv[2]];

      if (body.status !== 'healthy') {
        console.error('::error::Health status is not healthy:', body.status, body.checks || {});
        process.exit(1);
      }
      for (const [name, value] of Object.entries(body.checks || {})) {
        if (value === 'error') {
          console.error('::error::Health check failed:', name);
          process.exit(1);
        }
      }
      if (expectedAsset && body.build?.assetVersion !== expectedAsset) {
        console.error('::error::Running the wrong build. Expected', expectedAsset, 'but the app reports', body.build?.assetVersion);
        process.exit(1);
      }
      if (expectedEnv && body.environment !== expectedEnv) {
        console.error('::error::Wrong environment. Expected', expectedEnv, 'but the app reports', body.environment);
        process.exit(1);
      }
      console.log('Deep health checks passed');
    });
  " "$EXPECTED_ASSET_VERSION" "$EXPECTED_ENV"
}

U1=$(echo "$BODY" | read_field 'uptime')
echo "First uptime: ${U1}s"

# A crash loop answers once and then dies, so one good response proves little.
# Sample again and require the uptime to climb.
STABLE=0
for stability_attempt in 1 2 3 4 5 6; do
  sleep "$INTERVAL_WAIT"

  BODY2=$(fetch_health 2>/dev/null) || {
    echo "Sample failed on stability attempt ${stability_attempt}, retrying in 10s..."
    sleep 10
    continue
  }

  U2=$(echo "$BODY2" | read_field 'uptime')
  echo "Next uptime: ${U2}s (stability attempt ${stability_attempt})"

  GROWTH_OK=$(node -e "
    const growth = parseFloat(process.argv[2]) - parseFloat(process.argv[1]);
    process.stdout.write(String(Number.isFinite(growth) && growth >= parseFloat(process.argv[3])));
  " "$U1" "$U2" "$MIN_UPTIME_GROWTH")

  if [[ "$GROWTH_OK" == "true" ]]; then
    echo "Health stable: uptime grew ${U1}s -> ${U2}s"
    STABLE=1
    break
  fi

  # Passenger can hand over to a fresh process, which resets uptime. Re-baseline.
  U1="$U2"
  BODY="$BODY2"
done

if [[ "$STABLE" -ne 1 ]]; then
  echo "::error::Uptime did not stabilize (possible crash loop)."
  exit 1
fi

echo "$BODY2" | validate_checks
