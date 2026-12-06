#!/bin/sh
# Fails when a migration recorded as applied to a persistent environment has changed or disappeared.
set -eu
root=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
manifest="$root/supabase/migrations/applied.sha256"
status=0
grep -v '^#' "$manifest" | while read -r digest file; do
    [ -n "$digest" ] || continue
    path="$root/supabase/migrations/$file"
    if [ ! -f "$path" ]; then
        echo "Applied migration $file is missing." >&2
        exit 1
    fi
    actual=$(shasum -a 256 "$path" | cut -d' ' -f1)
    if [ "$actual" != "$digest" ]; then
        echo "Applied migration $file has changed. Add a new migration instead." >&2
        exit 1
    fi
done || status=$?
exit "$status"
