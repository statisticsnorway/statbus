#!/bin/bash
# Arc: rollback-clients-live-install (hug 1395y7, pzrav8)
#
# WHAT THIS PROVES: when an application client is started while a rollback
# restores the database, the rollback holds the site closed in phase
# rollback-clients-live (ROLLBACK_FAILED_SERVICES_NOT_STOPPED), and the
# human-gated retry is plain ./sb install: it restores the snapshot again with
# every client stopped, ends rolled_back at the previous version with the data
# of before, and leaves the upgrader running.
#
# HOW: a real A->B(V_fail) upgrade run by the daemon, with the
# restore-db-stall-watchdog inject parking the rollback right before the
# snapshot rsync. While it is parked, `docker compose start app` brings app up
# (and db with it), as an operator or a stray script would. Releasing the stall
# lets the restore finish; the database-only start then finds app live, and the
# rollback holds. Walked by hand first on a manual box (1395y7 notes,
# 2026-12-16): the hold, then plain ./sb install to rolled_back.
#
# Inputs (env): BASE_SHA, B_FULL (40-hex), B_BRANCH. VM name = $1.
set -euo pipefail
VM_NAME="${1:-statbus-arc-rollback-clients-live-install}"
TICK_WAIT_S="${TICK_WAIT_S:-120}"
INPROGRESS_BUDGET_S="${INPROGRESS_BUDGET_S:-300}"
RESTORE_START_BUDGET_S="${RESTORE_START_BUDGET_S:-600}"
HOLD_BUDGET_S="${HOLD_BUDGET_S:-600}"
INJECT_CLASS=restore-db-stall-watchdog
RELEASE_FILE=/tmp/arc-clients-live-release
RESTORE_MARKER="Restoring database from ~/statbus-upgrade-snapshots/pre-upgrade-active ..."
# Bound literally: this runs before lib/assertions.sh is sourced (see
# rollback-schema-floor-failure-arc.sh).
UPGRADE_UNIT="statbus-upgrader@statbus.service"
: "${BASE_SHA:?BASE_SHA required}"
: "${B_FULL:?B_FULL required}"
: "${B_BRANCH:?B_BRANCH required}"
LIB_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/lib"
# run_accepting_rollback_control_exit (rollback()'s exit 75 is a success here).
source "$LIB_DIR/schema-floor-assertions.sh"
source "$LIB_DIR/vm-bootstrap.sh"
source "$LIB_DIR/data-helpers.sh"
source "$LIB_DIR/wedge-helpers.sh"
source "$LIB_DIR/assertions.sh"
source "$LIB_DIR/arc-helpers.sh"
_arc_cleanup() {
    VM_EXEC bash -c "rm -f $RELEASE_FILE ~/.config/systemd/user/${UPGRADE_UNIT}.d/inject.conf; systemctl --user daemon-reload" 2>/dev/null || true
}
trap 'RC=$?; _arc_cleanup; cleanup_vm "$VM_NAME"; exit $RC' EXIT
row_field() { VM_EXEC bash -c "cd ~/statbus && echo \"SELECT $1 FROM public.upgrade WHERE commit_sha = '$B_FULL' ORDER BY id DESC LIMIT 1;\" | ./sb psql -t -A" 2>/dev/null | tr -d ' \r\n'; }
flag_field() { VM_EXEC bash -c "python3 -c \"import json; print(json.load(open('/home/statbus/statbus/tmp/upgrade-in-progress.json')).get('$1',''))\"" 2>/dev/null | tr -d '\r\n'; }
progress_has() { VM_EXEC bash -c "grep -qF \"$1\" ~/statbus/maintenance/upgrade-progress.log 2>/dev/null && echo yes || echo no" 2>/dev/null | tr -d ' \r\n'; }
service_running() { VM_EXEC bash -c "cd ~/statbus && docker compose ps --status running --services | grep -qx '$1'"; }

arc_prepare_box
DATA_SNAPSHOT=$(snapshot_demo_data_counts "$VM_NAME")
BASELINE_FP=$(capture_db_fingerprint baseline)
VM_EXEC bash -c "cd ~/statbus && git fetch origin '$B_BRANCH' && git cat-file -e '$B_FULL' && ./sb upgrade register '$B_FULL'"
wait_for_upgrade_candidate_ready "$VM_NAME" "$B_FULL" "$TICK_WAIT_S"
arc_install_stall_dropin "$INJECT_CLASS" "$RELEASE_FILE"
VM_EXEC bash -c "cd ~/statbus && ./sb upgrade schedule '$B_FULL' 2>&1 | tail -20"
arc_wait_row_state "$B_FULL" in_progress "$INPROGRESS_BUDGET_S"

# The rollback parks right before the snapshot rsync.
T0=$(date +%s)
until [ "$(progress_has "$RESTORE_MARKER")" = yes ]; do
    [ $(( $(date +%s) - T0 )) -lt "$RESTORE_START_BUDGET_S" ] || { echo "✗ the rollback did not reach the restore within ${RESTORE_START_BUDGET_S}s (row '$(row_field state)')" >&2; exit 1; }
    sleep 5
done
service_running app && { echo '✗ app is already running before the hand start; the rollback did not stop it' >&2; exit 1; }
echo "  ✓ rollback parked at the restore with app stopped"

# A client comes up during the restore, then the stall is released.
VM_EXEC bash -c "cd ~/statbus && docker compose start app"
service_running app || { echo '✗ docker compose start app did not leave app running' >&2; exit 1; }
VM_EXEC rm -f "$RELEASE_FILE"
echo "  released the stall with app running"

# The hold: what ROLLBACK_FAILED_SERVICES_NOT_STOPPED leaves for the human.
T0=$(date +%s)
until [ "$(flag_field phase)" = rollback-clients-live ]; do
    [ $(( $(date +%s) - T0 )) -lt "$HOLD_BUDGET_S" ] || { echo "✗ no rollback-clients-live hold within ${HOLD_BUDGET_S}s (marker phase '$(flag_field phase)', row '$(row_field state)')" >&2; exit 1; }
    sleep 5
done
[ "$(flag_field rollback_failure_code)" = ROLLBACK_FAILED_SERVICES_NOT_STOPPED ] || { echo "✗ marker failure code '$(flag_field rollback_failure_code)', want ROLLBACK_FAILED_SERVICES_NOT_STOPPED" >&2; exit 1; }
[ "$(flag_field step)" = rollback ] || { echo "✗ marker step '$(flag_field step)', want rollback" >&2; exit 1; }
for svc in app worker rest; do ! service_running "$svc" || { echo "✗ $svc is running during the hold" >&2; exit 1; }; done
VM_EXEC bash -c 'test -e ~/statbus/maintenance/active' || { echo '✗ maintenance is off during the hold' >&2; exit 1; }
VM_EXEC bash -c 'grep -qF "ROLLBACK_FAILED_SERVICES_NOT_STOPPED" ~/statbus/maintenance/upgrade-progress.log' || { echo '✗ the progress log does not name ROLLBACK_FAILED_SERVICES_NOT_STOPPED' >&2; exit 1; }
echo "  ✓ held: marker rollback-clients-live (ROLLBACK_FAILED_SERVICES_NOT_STOPPED), clients stopped, maintenance on"
# The maintenance page shows the live log from /upgrade-progress.log: during
# the hold that is this row's own log, served by Caddy with the app stopped.
assert_progress_log_serves_row_log "during the hold" "$(row_field log_relative_file_path)" || exit 1

# The human-gated retry: remove the inject, run plain ./sb install once.
INSTALL_T0=$(VM_EXEC date +%s | tr -d ' \r\n')
run_accepting_rollback_control_exit VM_EXEC bash -c "rm -f ~/.config/systemd/user/${UPGRADE_UNIT}.d/inject.conf; systemctl --user daemon-reload; cd ~/statbus && ./sb install" || {
  RC=$?
  echo "✗ ./sb install exited $RC (want 0 or the rollback control exit 75)" >&2
  exit "$RC"
}
echo "  ./sb install exit: $ROLLBACK_CONTROL_EXIT_RC (0 or 75 = rolled back)"
[ "$(row_field state)" = rolled_back ] || { echo "✗ after ./sb install the row is '$(row_field state)', want rolled_back" >&2; exit 1; }
assert_flag_file_absent "$VM_NAME"
# Install quiesced the enabled upgrader before recovery; it owns starting it
# again, also when the rollback ends in exit 75 (pzrav8).
arc_wait_unit_active 90 "$UPGRADE_UNIT" "$INSTALL_T0" || exit 1
VM_EXEC bash -c 'test ! -e ~/statbus/maintenance/active' || { echo '✗ maintenance still on after the retry' >&2; exit 1; }
assert_health_passes "$VM_NAME"
[ "$(site_status_code /rest/rpc/auth_status)" = 200 ] || { echo "✗ /rest/rpc/auth_status answers $(site_status_code /rest/rpc/auth_status), want 200" >&2; exit 1; }
[ "$(VM_EXEC bash -c 'cd ~/statbus && git rev-parse HEAD')" = "$BASE_SHA" ] || { echo '✗ the source tree was not restored' >&2; exit 1; }
assert_demo_data_counts_match_snapshot "$VM_NAME" "$DATA_SNAPSHOT"
assert_fingerprint_matches "post-retry == post-A" "$BASELINE_FP" baseline
echo 'PASS: rollback-clients-live-install — a client started during the restore held the site closed, and plain ./sb install rolled back to the source with the data of before and the upgrader running.'
