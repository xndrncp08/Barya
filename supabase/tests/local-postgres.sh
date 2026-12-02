#!/bin/sh
set -eu

root=$(CDPATH='' cd -- "$(dirname -- "$0")/../.." && pwd)
sandbox=$(mktemp -d /tmp/barya-db-test.XXXXXX)
cleanup() {
    if test -f "$sandbox/data/postmaster.pid"; then
        pg_ctl -D "$sandbox/data" -m fast -w stop >/dev/null
    fi
    rm -rf "$sandbox"
}
trap cleanup EXIT INT TERM

initdb -D "$sandbox/data" -U postgres -A trust --no-locale --encoding=UTF8 >/dev/null
pg_ctl -D "$sandbox/data" -l "$sandbox/postgres.log" -o "-k $sandbox -p 5432 -c listen_addresses=''" -w start >/dev/null
admin_url="postgresql://postgres@/postgres?host=$sandbox"
psql -X "$admin_url" -v ON_ERROR_STOP=1 -f "$root/supabase/migrations/20261202050000_wallet.sql" >/dev/null
psql -X "$admin_url" -v ON_ERROR_STOP=1 -c 'create role barya_test_runtime login noinherit; grant barya_api to barya_test_runtime;' >/dev/null
psql -X "$admin_url" -v ON_ERROR_STOP=1 -f "$root/supabase/tests/wallet_rls.sql"
cd "$root/services/api"
BARYA_TEST_DATABASE_URL="postgresql://barya_test_runtime@/postgres?host=$sandbox" go test -race -count=1 ./...
