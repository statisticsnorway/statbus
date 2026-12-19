#!/usr/bin/env bash
# skvfnn check 9: a killed ./sb migrate up leaves its migration's psql session running until that
# session ends; the worker starts no task until it has. Runs against this checkout's running slot
# (database and worker up, ./sb configured), as a developer or the slot's operator runs it.
#
# It adds a throwaway pending migration that runs 15 s, starts ./sb migrate up, SIGKILLs it by PID
# while the migration runs, requests a recalculation, and records on the database clock when the
# migration's session ended and when the worker started the requested task. The task must start
# after that session ended. The throwaway migration never commits (its session dies with the
# killed sb's pipe, or rolls back), and its files are removed on exit.
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION=29991231235959
UP="migrations/${VERSION}_test_killed_migrate_holds_the_worker.up.sql"
DOWN="migrations/${VERSION}_test_killed_migrate_holds_the_worker.down.sql"
cleanup() {
  rm -f "$UP" "$DOWN"
}
trap cleanup EXIT

psql_at() { ./sb psql -At 2>/dev/null; }

printf -- "-- Throwaway (test/migrate-killed-worker-waits-test.sh): runs 15 s.\nBEGIN;\nSELECT pg_sleep(15);\nEND;\n" > "$UP"
printf "BEGIN;\nSELECT 1;\nEND;\n" > "$DOWN"

./sb migrate up >/dev/null 2>&1 &
SB_PID=$!

# Wait until the migration's own session runs the migration.
for _ in $(seq 1 100); do
  running=$(echo "SELECT count(*) FROM pg_stat_activity WHERE application_name LIKE 'statbus-migrate-sql%' AND query LIKE '%pg_sleep(15)%'" | psql_at)
  [ "$running" = "1" ] && break
  sleep 0.2
done
[ "$running" = "1" ] || { echo "FAIL: the migration never started"; kill -KILL "$SB_PID" 2>/dev/null || true; exit 1; }

kill -KILL "$SB_PID"
wait "$SB_PID" 2>/dev/null || true
KILLED_AT=$(echo "SELECT clock_timestamp()" | psql_at)

TASK_ID=$(echo "SELECT worker.enqueue_derive_statistical_unit_all()" | psql_at)
[ -n "$TASK_ID" ] || { echo "FAIL: no recalculation was requested (empty database?)"; exit 1; }

SESSION_ENDED_AT=""
for _ in $(seq 1 150); do
  if [ -z "$SESSION_ENDED_AT" ]; then
    left=$(echo "SELECT count(*) FROM pg_stat_activity WHERE application_name LIKE 'statbus-migrate-sql%' AND query LIKE '%pg_sleep(15)%'" | psql_at)
    [ "$left" = "0" ] && SESSION_ENDED_AT=$(echo "SELECT clock_timestamp()" | psql_at)
  fi
  started=$(echo "SELECT process_start_at IS NOT NULL FROM worker.tasks WHERE id = $TASK_ID" | psql_at)
  [ -n "$SESSION_ENDED_AT" ] && [ "$started" = "t" ] && break
  sleep 0.2
done

STARTED_AT=$(echo "SELECT process_start_at FROM worker.tasks WHERE id = $TASK_ID" | psql_at)
APPLIED=$(echo "SELECT count(*) FROM db.migration WHERE version = $VERSION" | psql_at)
echo "sb killed:                  $KILLED_AT"
echo "migration session ended:    ${SESSION_ENDED_AT:-still running}"
echo "worker started task $TASK_ID: ${STARTED_AT:-not started}"
echo "throwaway migration recorded: $APPLIED"

[ -n "$SESSION_ENDED_AT" ] || { echo "FAIL: the migration's session never ended"; exit 1; }
[ -n "$STARTED_AT" ] || { echo "FAIL: the worker never started the task"; exit 1; }
[ "$APPLIED" = "0" ] || { echo "FAIL: the killed migration is recorded as applied"; exit 1; }
ok=$(echo "SELECT '$STARTED_AT'::timestamptz >= '$SESSION_ENDED_AT'::timestamptz - interval '0.3 seconds'" | psql_at)
# The session's end is sampled every 0.2 s, so it is known to within the polling step.
[ "$ok" = "t" ] || { echo "FAIL: the worker started a task while the killed migration's session still ran"; exit 1; }
echo "PASS: the worker waited for the killed migration's session to end"
