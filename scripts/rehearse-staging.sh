#!/bin/sh
# Rehearses hosted staging on a local Supabase stack: asymmetric signing keys, migrations applied as the
# `postgres` owner, the runtime login provisioned with the grants in supabase/README.md, the API binary started in
# hosted mode until /readyz passes, and the Supabase tests run in hosted mode. Everything lives in
# .barya-local/rehearsal and stops on exit. Stop the everyday stack first (they share ports). Needs Docker (or
# Colima), psql, openssl and Go.
set -eu

root=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
work="$root/.barya-local/rehearsal"
port=${BARYA_REHEARSAL_PORT:-9301}
supabase() { npx --yes supabase@latest "$@" --workdir "$work"; }

rm -rf "$work"
mkdir -p "$work"
cp -R "$root/supabase" "$work/supabase"
# Migrations are applied below as `postgres`, the owner hosted projects provide, not by the CLI as a superuser.
rm -rf "$work/supabase/migrations" "$work/supabase/tests"
# The private signing key stays in the rehearsal directory (untracked) and is deleted with it.
key=$(cd "$work" && npx --yes supabase@latest gen signing-key --algorithm ES256 2>/dev/null)
case "$key" in *'"kty":"EC"'*) ;; *) echo "Could not generate a signing key." >&2; exit 1 ;; esac
printf '[%s]\n' "$key" > "$work/supabase/signing_keys.json"
# A separate project ID keeps the rehearsal's containers and volumes apart from the everyday local stack.
awk '/^project_id = / { print "project_id = \"barya-rehearsal\""; next }
     { print } /^\[auth\]$/ { print "signing_keys_path = \"./signing_keys.json\"" }' \
  "$root/supabase/config.toml" > "$work/supabase/config.toml"

api_pid=""
cleanup() {
    test -n "$api_pid" && kill "$api_pid" 2>/dev/null || true
    supabase stop --no-backup >/dev/null 2>&1 || true
    rm -f "$work/supabase/signing_keys.json"
}
trap cleanup EXIT INT TERM

supabase start -x studio,storage-api,realtime,imgproxy,edge-runtime,logflare,vector,supavisor,postgres-meta >/dev/null
eval "$(supabase status -o env | grep -E '^(API_URL|DB_URL|PUBLISHABLE_KEY|SECRET_KEY|MAILPIT_URL)=')"
# Right after start, Auth loads the email templates before the gateway serving them is up and sends the default
# templates, whose links carry no token hash; wait until a throwaway sign-up arrives with Barya's template.
delivered=""
for attempt in $(seq 1 20); do
    probe="warmup-$attempt-$(date +%s)@barya.test"
    curl -fsS -o /dev/null -H "apikey: $PUBLISHABLE_KEY" -H 'Content-Type: application/json' \
      -d "{\"email\":\"$probe\",\"password\":\"$(openssl rand -hex 16)\"}" "$API_URL/auth/v1/signup" 2>/dev/null || true
    sleep 2
    if curl -fsS "$MAILPIT_URL/api/v1/search?query=to:$probe" 2>/dev/null | grep -q 'Confirm your Barya account'; then delivered=1; break; fi
done
test -n "$delivered" || { echo "Local Supabase never sent Barya's email templates." >&2; exit 1; }

for migration in "$root"/supabase/migrations/*.sql; do
    psql -X "$DB_URL" -v ON_ERROR_STOP=1 -q -f "$migration" >/dev/null
done
runtime_password=$(openssl rand -hex 24)
psql -X "$DB_URL" -v ON_ERROR_STOP=1 -q -v password="$runtime_password" >/dev/null <<'SQL'
create role barya_runtime login noinherit password :'password';
grant barya_api to barya_runtime;
SQL
runtime_url=$(printf '%s' "$DB_URL" | sed -E "s|//postgres:[^@]*@|//barya_runtime:$runtime_password@|")

(cd "$root/services/api" && go build -o "$work/barya-api" .)
DATABASE_URL="$runtime_url" SUPABASE_URL="$API_URL" SUPABASE_PUBLISHABLE_KEY="$PUBLISHABLE_KEY" \
  SUPABASE_SECRET_KEY="$SECRET_KEY" BARYA_SESSION_CHECK=supabase BARYA_LISTEN_HOST=127.0.0.1 PORT="$port" \
  "$work/barya-api" >"$work/api.log" 2>&1 &
api_pid=$!
ready=""
for _ in $(seq 1 60); do
    if curl -fsS "http://127.0.0.1:$port/readyz" >/dev/null 2>&1; then ready=1; break; fi
    sleep 0.5
done
test -n "$ready" || { echo "The API never became ready; see $work/api.log" >&2; exit 1; }
echo "API ready in hosted mode on Supabase Postgres (session check on, local token verification)."

cd "$root/services/api"
BARYA_HOSTED_DATABASE_URL="$runtime_url" SUPABASE_URL="$API_URL" SUPABASE_PUBLISHABLE_KEY="$PUBLISHABLE_KEY" \
  SUPABASE_SECRET_KEY="$SECRET_KEY" MAILPIT_URL="$MAILPIT_URL" \
  go test -count=1 -run 'TestHostedModeAgainstSupabase|TestTwoFactorSecurityAgainstSupabase|TestAccountDeletionAgainstSupabase' ${BARYA_GO_TEST_FLAGS:-} .
