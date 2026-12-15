#!/bin/sh
# Read-only checks against a deployed API and web app: readiness, refusal without a session, no cross-origin access,
# the web proxy's origin check, security headers and the Apple app-site association. It sends no credentials and
# changes nothing. Usage: scripts/check-staging.sh https://<api host> https://<web host>
set -u
api=${1:?Give the API origin.}
web=${2:?Give the web origin.}
failures=0
check() {
    if [ "$2" = "$3" ]; then echo "pass  $1"; else echo "FAIL  $1 (got $2, want $3)"; failures=$((failures + 1)); fi
}
status() { curl -s -o /dev/null -w '%{http_code}' --max-time 90 "$@"; }
count() { grep -ci "$1" || true; }

# A free instance can take a minute to wake, hence the long first timeout.
check "API is ready (migrations and session checks)" "$(status "$api/readyz")" 200
check "API refuses a request without a session" "$(status "$api/v1/me")" 401
check "API grants no cross-origin access" "$(curl -s -D - -o /dev/null -X OPTIONS -H 'Origin: https://attacker.example' \
    -H 'Access-Control-Request-Method: GET' "$api/v1/me" | count '^access-control-')" 0
check "Web proxy refuses cross-site writes" "$(status -X POST -H 'Origin: https://attacker.example' \
    -H 'Content-Type: application/json' -d '{}' "$web/api/session")" 403
check "Web proxy refuses wallet reads without a session" "$(status "$web/api/wallet")" 401

headers=$(curl -s -D - -o /dev/null "$web/workspace")
for name in content-security-policy x-frame-options x-content-type-options referrer-policy; do
    check "Web sends $name" "$(printf '%s' "$headers" | count "^$name:")" 1
done
case "$web" in
    https://*) check "Web sends strict-transport-security" "$(printf '%s' "$headers" | count '^strict-transport-security:')" 1 ;;
    *) echo "note  $web is not HTTPS; strict transport security is checked only over HTTPS" ;;
esac

# iOS fetches the association without following redirects and needs JSON naming the email-link path.
association=$(mktemp)
trap 'rm -f "$association"' EXIT
response=$(curl -s --max-time 30 -o "$association" -w '%{http_code} %{content_type}' "$web/.well-known/apple-app-site-association")
association_status=${response%% *}
if [ "$association_status" = 404 ] && [ -z "${BARYA_IOS_APP_IDS:-}" ]; then
    echo "note  no app-site association: set BARYA_IOS_APP_IDS on the web project for email links to open the app"
else
    check "App-site association is served directly" "$association_status" 200
    check "App-site association is JSON" "$(printf '%s' "$response" | count ' application/json')" 1
    check "App IDs and email link paths" "$(node - "$association" <<'NODE'
const assert = require("node:assert/strict");
const { applinks, webcredentials } = JSON.parse(require("node:fs").readFileSync(process.argv[2]));
assert.equal(applinks.details.length, 1);
const [{ appIDs, components }] = applinks.details;
assert.ok(appIDs.length);
assert.deepEqual(webcredentials.apps, appIDs);
for (const id of (process.env.BARYA_IOS_APP_IDS || "").split(",").filter(Boolean)) assert.ok(appIDs.includes(id.trim()));
assert.deepEqual(components, ["signup", "recovery"].map(type => ({ "/": "/auth/confirm", "?": { token_hash: "?*", type } })));
console.log("valid");
NODE
)" valid
fi

if [ "$failures" -gt 0 ]; then echo "$failures check(s) failed."; exit 1; fi
echo "All checks passed."
