#!/bin/bash
# Interrupt the web entry point after Services, before the first migration.
# The database remains healthy. Recovery must complete seed, migration and readiness.
set -euo pipefail
VM_NAME="${1:-statbus-recovery-5-install-database-route-interrupted}"
LIB_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/lib"
source "$LIB_DIR/vm-bootstrap.sh"
source "$LIB_DIR/assertions.sh"
trap 'rc=$?; cleanup_vm "$VM_NAME"; exit $rc' EXIT
bootstrap_install_test_vm "$VM_NAME" ""
LOG="${HARNESS_ROOT}/tmp/install-recovery-${VM_NAME}-install.log"
MARKER="${HARNESS_ROOT}/tmp/install-recovery-${VM_NAME}-route-stopped"
FIRST_LOG="${HARNESS_ROOT}/tmp/install-recovery-${VM_NAME}-first.log"
SECOND_LOG="${HARNESS_ROOT}/tmp/install-recovery-${VM_NAME}-recovery.log"
rm -f "$MARKER" "$LOG" "$FIRST_LOG" "$SECOND_LOG"
WATCH_LOG="${HARNESS_ROOT}/tmp/install-recovery-${VM_NAME}-route-watcher.log"
# The installer holds before Seed (holdBeforeSeedForTest in cli/cmd/install.go)
# until RELEASE exists in the guest. The watcher stops only the route provider
# while the installer holds, then releases it: the interruption lands after
# Services and before Seed every time, however long the image pulls take.
RELEASE=/tmp/statbus-install-route-hold-release
VM_EXEC rm -f "$RELEASE"
harness_register_log db-route-watcher "$WATCH_LOG" "$(_hcloud_server_ip "$VM_NAME")"
(
  trap 'VM_EXEC touch "$RELEASE" || true' EXIT
  echo "$(date -u +%FT%TZ) waiting for the installer's hold before Seed"
  # install.sh's display filter drops the hold line, so read sb's unfiltered
  # output in the guest (install.sh's install_output file).
  OUT='~/statbus/tmp/install-last-run-output.txt'
  until VM_EXEC bash -c "grep -q '^INSTALL_TEST_HOLD: before Seed' $OUT" 2>/dev/null; do sleep 2; done
  echo "$(date -u +%FT%TZ) installer holds before Seed"
  VM_EXEC bash -c "cat $OUT" > "$WATCH_LOG.output" || true
  grep -Eq '^\[[0-9]+/[0-9]+\] Services +(DONE|OK)' "$WATCH_LOG.output" || { echo 'hold reached without Services DONE/OK'; exit 1; }
  if grep -Eq '^\[[0-9]+/[0-9]+\] (Seed|Migrations) ' "$WATCH_LOG.output"; then echo 'Seed or Migrations already started at the hold'; exit 1; fi
  VM_EXEC bash -c 'cd ~/statbus && docker compose --profile all stop proxy' || { echo 'docker compose stop proxy failed'; exit 1; }
  date +%s > "$MARKER"
  echo "$(date -u +%FT%TZ) proxy stopped, releasing the installer"
) > "$WATCH_LOG" 2>&1 &
watcher=$!
# The detached long-stage runner reports a nonzero remote exit as
# remote-stage-failed[install]. That is the expected result of this first
# invocation, not a harness failure. Capture its status and only accept it
# after checking the specific route diagnosis below.
if HARNESS_INSTALL_HOLD_BEFORE_SEED="$RELEASE" install_statbus_in_vm "$VM_NAME" 2>"$FIRST_LOG.wrapper"; then
  first_rc=0
else
  first_rc=$?
fi
kill "$watcher" 2>/dev/null || true
wait "$watcher" 2>/dev/null || true
echo "---- route watcher log ----"; cat "$WATCH_LOG" 2>/dev/null || true
test -f "$MARKER" || { echo 'route interruption did not occur' >&2; exit 1; }
stopped_at=$(cat "$MARKER")
if (( $(date +%s) - stopped_at > 300 )); then
  echo 'interrupted install did not fail within five minutes of route stop' >&2
  exit 1
fi
cp "$LOG" "$FIRST_LOG"
test "$first_rc" -ne 0 || { echo 'interrupted install unexpectedly succeeded' >&2; exit 1; }
grep -F 'remote-stage-failed[install]' "$FIRST_LOG.wrapper" >/dev/null || { cat "$FIRST_LOG.wrapper" >&2; echo 'missing remote install exit classification' >&2; exit 1; }
grep -F 'web entry point' "$FIRST_LOG" >/dev/null || { echo 'missing route provider diagnosis (first install failed for another reason)' >&2; tail -80 "$FIRST_LOG" >&2; exit 1; }
grep -E '(127\.0\.0\.1|localhost):[0-9]+' "$FIRST_LOG" >/dev/null || { echo 'missing route address' >&2; exit 1; }
grep -Ei '(retry|rerun)' "$FIRST_LOG" >/dev/null || { echo 'missing recovery action' >&2; exit 1; }
# The harness appends to LOG; isolate each invocation before checking progress.
rm -f "$LOG"
# The installer repairs the stopped route on rerun.
install_statbus_in_vm "$VM_NAME"
cp "$LOG" "$SECOND_LOG"
grep -E '^\[[0-9]+/[0-9]+\] Seed +(DONE|OK)' "$SECOND_LOG" >/dev/null
grep -E '^\[[0-9]+/[0-9]+\] Migrations +(DONE|OK)' "$SECOND_LOG" >/dev/null
assert_step_upgrade_service_completed "$VM_NAME"
assert_health_passes "$VM_NAME"
VM_EXEC bash -c 'cd ~/statbus && echo "SELECT 1" | ./sb psql' | grep -q 1
echo 'PASS: database route interrupted and recovered through seed, migrations, and readiness'
