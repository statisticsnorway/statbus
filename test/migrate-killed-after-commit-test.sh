#!/usr/bin/env bash
# skvfnn check 9: a migration and its db.migration row commit together. ./sb migrate up is killed
# (SIGKILL) at the test seam right after the migration's psql run returned, the point where the row
# used to be written by a second psql run. The migration's change and its row must both be there,
# or neither; and the next migrate up must not run the migration again.
# Runs against this checkout's running slot (database up, ./sb built from this checkout).
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION=29991231235958
NAME="${VERSION}_test_migration_and_its_row_commit_together"
UP="migrations/${NAME}.up.sql"
DOWN="migrations/${NAME}.down.sql"
RELEASE="$(mktemp -u "${TMPDIR:-/tmp}/skvfnn-release.XXXXXX")"
LOG="$(mktemp "${TMPDIR:-/tmp}/skvfnn-migrate.XXXXXX")"
psql_at() { ./sb psql -At 2>/dev/null; }
cleanup() {
  rm -f "$UP" "$DOWN" "$RELEASE"
  echo "DROP TABLE IF EXISTS public.skvfnn_ledger_probe; DELETE FROM db.migration WHERE version = $VERSION;" | psql_at >/dev/null || true
}
trap cleanup EXIT
cleanup

# Not idempotent on purpose: a second run fails on the existing table.
printf -- "-- Throwaway (test/migrate-killed-after-commit-test.sh).\nBEGIN;\nCREATE TABLE public.skvfnn_ledger_probe (id integer);\nEND;\n" > "$UP"
printf "BEGIN;\nDROP TABLE public.skvfnn_ledger_probe;\nEND;\n" > "$DOWN"
touch "$RELEASE"

STATBUS_INJECT_AT=migrate-subprocess-killed-after-commit-before-recorded \
STATBUS_INJECT_STALL_UNTIL_REMOVED_FILE="$RELEASE" \
  ./sb migrate up >"$LOG" 2>&1 &
SB_PID=$!
for _ in $(seq 1 300); do
  grep -q "INJECT: stalling" "$LOG" && break
  sleep 0.2
done
grep -q "INJECT: stalling" "$LOG" || { cat "$LOG"; echo "FAIL: migrate up never reached the seam"; kill -KILL "$SB_PID" 2>/dev/null || true; exit 1; }
kill -KILL "$SB_PID"
wait "$SB_PID" 2>/dev/null || true

TABLE=$(echo "SELECT to_regclass('public.skvfnn_ledger_probe') IS NOT NULL" | psql_at)
ROW=$(echo "SELECT count(*) FROM db.migration WHERE version = $VERSION" | psql_at)
echo "after the kill: migration's table exists=$TABLE, its db.migration rows=$ROW"

set +e
./sb migrate up >"$LOG" 2>&1
RERUN=$?
set -e
echo "next migrate up: exit $RERUN"
grep -E "already exists|applied|pending|failed" "$LOG" | head -3

HASH_OK=$(echo "SELECT content_hash = '$(shasum -a 256 "$UP" | cut -d' ' -f1)' AND filename = '$(basename "$UP")' AND duration_ms >= 0 FROM db.migration WHERE version = $VERSION" | psql_at)
echo "its row: content_hash, filename and duration as recorded before=$HASH_OK"
if ! { [ "$TABLE" = "t" ] && [ "$ROW" = "1" ] && [ "$HASH_OK" = "t" ] && [ "$RERUN" = "0" ] && ! grep -q "$NAME" "$LOG"; }; then
  echo "FAIL: the migration committed without its row (or the next migrate up ran it again)"
  exit 1
fi
echo "PASS: the migration and its row committed together, and the next migrate up did not run it again"

# Neither: the migration's session ends before its COMMIT (the database side of a kill).
cleanup
printf -- "-- Throwaway (test/migrate-killed-after-commit-test.sh).\nBEGIN;\nCREATE TABLE public.skvfnn_ledger_probe (id integer);\nSELECT pg_sleep(30);\nEND;\n" > "$UP"
printf "BEGIN;\nDROP TABLE public.skvfnn_ledger_probe;\nEND;\n" > "$DOWN"
./sb migrate up >"$LOG" 2>&1 &
SB_PID=$!
for _ in $(seq 1 150); do
  running=$(echo "SELECT count(*) FROM pg_stat_activity WHERE application_name LIKE 'statbus-migrate-sql%' AND query LIKE '%pg_sleep(30)%'" | psql_at)
  [ "$running" = "1" ] && break
  sleep 0.2
done
echo "SELECT pg_terminate_backend(pid) FROM pg_stat_activity WHERE application_name LIKE 'statbus-migrate-sql%' AND query LIKE '%pg_sleep(30)%'" | psql_at >/dev/null
wait "$SB_PID" 2>/dev/null || true
TABLE=$(echo "SELECT to_regclass('public.skvfnn_ledger_probe') IS NOT NULL" | psql_at)
ROW=$(echo "SELECT count(*) FROM db.migration WHERE version = $VERSION" | psql_at)
echo "after the session ended mid-migration: table exists=$TABLE, rows=$ROW"
if [ "$TABLE" = "f" ] && [ "$ROW" = "0" ]; then
  echo "PASS: a migration ended before its COMMIT left neither its change nor its row"
  exit 0
fi
echo "FAIL: a migration ended before its COMMIT left part of itself"
exit 1
