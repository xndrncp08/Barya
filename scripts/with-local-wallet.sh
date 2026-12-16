#!/bin/sh
set -eu

if [ "$#" -eq 0 ]; then
    echo "Usage: $0 command [arguments...]" >&2
    exit 2
fi
root=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
sandbox=$(mktemp -d /tmp/barya-wallet.XXXXXX)
api_pid=
cleanup() {
    if [ -n "$api_pid" ]; then
        kill "$api_pid" 2>/dev/null || true
        wait "$api_pid" 2>/dev/null || true
    fi
    if [ -f "$sandbox/db/postmaster.pid" ]; then
        pg_ctl -D "$sandbox/db" -m fast -w stop >/dev/null || return
    fi
    rm -rf -- "$sandbox"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

export PORT="${BARYA_LOCAL_PORT:-8841}"
if ! node -e '
    const port = Number(process.argv[1]);
    if (!Number.isInteger(port) || port < 1024 || port > 65535) process.exit(1);
    require("node:net").createServer().once("error", () => process.exit(1))
        .listen(port, process.argv[2], function () { this.close(); });
' "$PORT" "${BARYA_LISTEN_HOST:-127.0.0.1}"; then
    echo "Choose a free loopback port with BARYA_LOCAL_PORT (current: $PORT)." >&2
    exit 1
fi
# Loopback by default; a private LAN address lets a physical iPhone on the same network reach it.
export BARYA_LISTEN_HOST="${BARYA_LISTEN_HOST:-127.0.0.1}"
case "$BARYA_LISTEN_HOST" in
    127.0.0.1|10.*|192.168.*|172.1[6-9].*|172.2[0-9].*|172.3[01].*) ;;
    *) echo "BARYA_LISTEN_HOST must be loopback or a private network address." >&2; exit 1 ;;
esac
export BARYA_API_URL="http://$BARYA_LISTEN_HOST:$PORT"
# BARYA_LOCAL_AUTH=supabase signs in through a local Supabase stack (`supabase start`) instead of the demo token.
if [ "${BARYA_LOCAL_AUTH:-demo}" = supabase ]; then
    : "${SUPABASE_URL:?Export SUPABASE_URL, SUPABASE_PUBLISHABLE_KEY and SUPABASE_SECRET_KEY from supabase status}"
    : "${SUPABASE_PUBLISHABLE_KEY:?Export SUPABASE_PUBLISHABLE_KEY from supabase status}"
    export BARYA_AUTH_VERIFY="${BARYA_AUTH_VERIFY:-user}"
    export BARYA_WEB_URL="${BARYA_WEB_URL:-http://127.0.0.1:${BARYA_BROWSER_PORT:-3317}}"
    unset BARYA_DEMO_TOKEN BARYA_ENABLE_DEMO
else
    export BARYA_DEMO_TOKEN="${BARYA_DEMO_TOKEN:-$(openssl rand -hex 32)}"
    export BARYA_ENABLE_DEMO=1
    unset SUPABASE_URL SUPABASE_PUBLISHABLE_KEY SUPABASE_SECRET_KEY
fi
initdb -D "$sandbox/db" -U postgres -A trust --no-locale --encoding=UTF8 >/dev/null
pg_ctl -D "$sandbox/db" -l "$sandbox/postgres.log" -o "-k $sandbox -p 5432 -c listen_addresses=''" -w start >/dev/null
admin="postgresql://postgres@/postgres?host=$sandbox"
for migration in "$root"/supabase/migrations/*.sql; do
    psql -X "$admin" -v ON_ERROR_STOP=1 -f "$migration" >/dev/null
done
psql -X "$admin" -v ON_ERROR_STOP=1 -c 'create role barya_local login noinherit; grant barya_api to barya_local;' >/dev/null
(cd "$root/services/api" && go build -o "$sandbox/barya-api" .)
DATABASE_URL="postgresql://barya_local@/postgres?host=$sandbox" "$sandbox/barya-api" >"$sandbox/api.log" 2>&1 &
api_pid=$!
for attempt in 1 2 3 4 5 6 7 8 9 10; do
    if ! kill -0 "$api_pid" 2>/dev/null; then cat "$sandbox/api.log" >&2; exit 1; fi
    if curl --max-time 1 -fsS "$BARYA_API_URL/healthz" >/dev/null 2>&1; then break; fi
    sleep 1
done
curl --max-time 2 -fsS "$BARYA_API_URL/healthz" >/dev/null
[ "${BARYA_LOCAL_AUTH:-demo}" = supabase ] || node "$root/packages/test-fixtures/seed-wallet.mjs"
"$@"
