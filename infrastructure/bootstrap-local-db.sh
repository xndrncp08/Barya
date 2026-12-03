#!/bin/sh
set -eu

psql -v ON_ERROR_STOP=1 -v barya_password="$BARYA_DB_PASSWORD" -U "$POSTGRES_USER" -d "$POSTGRES_DB" <<'SQL'
CREATE ROLE barya_runtime LOGIN NOINHERIT PASSWORD :'barya_password';
GRANT barya_api TO barya_runtime;
SQL
