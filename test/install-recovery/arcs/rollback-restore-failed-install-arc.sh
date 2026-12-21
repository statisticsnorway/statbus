#!/bin/bash
# Arc: rollback-restore-failed-install (hug 1395y7)
#
# WHAT THIS PROVES: after ROLLBACK_FAILED_DB_RESTORE, the human-gated retry is
# plain ./sb install, and it re-attempts the rollback: the site ends rolled_back
# at the previous version with the data of before. The hold writes the row
# 'failed', so install's un-park matches it (state != in_progress) and clears
# the marker's death history; before 1395y7 that also cleared Step rollback,
# the marker fell to phase routing and install stopped at FLAG_PHASE_UNKNOWN
# on "rollback-restore-failed", leaving the site closed with no way out.
#
# HOW: a real A->B(V_fail) upgrade with the rollback-restored-db-route inject
# armed: the snapshot restore succeeds and the restored database starts, then
# the route fails. The database is up, so the hold's row write lands 'failed'
# (as on flux). With rollback-snapshot-restore instead, the database stays
# stopped, the row write cannot land, the row stays in_progress and install's
# un-park never matches it (run 47143059309), so that inject cannot show the
# defect. Then remove the inject and run ./sb install once.
#
# Inputs (env): BASE_SHA, B_FULL (40-hex), B_BRANCH. VM name = $1.
set -euo pipefail
VM_NAME="${1:-statbus-arc-rollback-restore-failed-install}"
TICK_WAIT_S="${TICK_WAIT_S:-120}"
INJECT_CLASS=rollback-restored-db-route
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
trap 'RC=$?; cleanup_vm "$VM_NAME"; exit $RC' EXIT
row_field() { VM_EXEC bash -c "cd ~/statbus && echo \"SELECT $1 FROM public.upgrade WHERE commit_sha = '$B_FULL' ORDER BY id DESC LIMIT 1;\" | ./sb psql -t -A" 2>/dev/null | tr -d ' \r\n'; }
flag_field() { VM_EXEC bash -c "python3 -c \"import json; print(json.load(open('/home/statbus/statbus/tmp/upgrade-in-progress.json')).get('$1',''))\"" 2>/dev/null | tr -d '\r\n'; }

arc_prepare_box
DATA_SNAPSHOT=$(snapshot_demo_data_counts "$VM_NAME")
BASELINE_FP=$(capture_db_fingerprint baseline)
VM_EXEC bash -c "cd ~/statbus && git fetch origin '$B_BRANCH' && git cat-file -e '$B_FULL' && ./sb upgrade register '$B_FULL'"
wait_for_upgrade_candidate_ready "$VM_NAME" "$B_FULL" "$TICK_WAIT_S"
arc_schedule_daemon_down "$B_FULL"
arc_install_dispatch_with_inject "$INJECT_CLASS" || true
# A held rollback leaves the site closed: ./sb install exits 1, never the
# clean-rollback exit 75 that install.sh reports as 'rolled back' (pzrav8).
[ "$ARC_DISPATCH_RC" = 1 ] || { echo "✗ ./sb install exited $ARC_DISPATCH_RC on a held rollback, want 1" >&2; exit 1; }

# The hold: what ROLLBACK_FAILED_DB_RESTORE leaves for the human.
[ "$(row_field state)" = failed ] || { echo "✗ restore failure left row state '$(row_field state)', want failed" >&2; exit 1; }
[ "$(row_field failure_code)" = ROLLBACK_FAILED_DB_RESTORE ] || { echo "✗ failure code '$(row_field failure_code)', want ROLLBACK_FAILED_DB_RESTORE" >&2; exit 1; }
[ "$(flag_field phase)" = rollback-restore-failed ] || { echo "✗ marker phase '$(flag_field phase)', want rollback-restore-failed" >&2; exit 1; }
[ "$(flag_field step)" = rollback ] || { echo "✗ marker step '$(flag_field step)', want rollback" >&2; exit 1; }
for svc in app worker rest; do VM_EXEC bash -c "cd ~/statbus && ! docker compose ps --status running --services | grep -qx '$svc'" || { echo "✗ $svc is running during the hold" >&2; exit 1; }; done
VM_EXEC bash -c 'test -e ~/statbus/maintenance/active' || { echo '✗ maintenance is off during the hold' >&2; exit 1; }
echo "  ✓ held: row failed (ROLLBACK_FAILED_DB_RESTORE), marker rollback-restore-failed, clients stopped, maintenance on"
# The maintenance page shows the live log from /upgrade-progress.log: during
# the hold that is this row's own log, served by Caddy with the app stopped.
assert_progress_log_serves_row_log "during the hold" "$(row_field log_relative_file_path)" || exit 1

# The human-gated retry: remove the inject, run plain ./sb install once.
INSTALL_T0=$(VM_EXEC date +%s | tr -d ' \r\n')
run_accepting_rollback_control_exit VM_EXEC bash -c "rm -f ~/.config/systemd/user/${UPGRADE_UNIT}.d/90-statbus-inject.conf; systemctl --user daemon-reload; cd ~/statbus && ./sb install" || {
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
echo 'PASS: rollback-restore-failed-install — ROLLBACK_FAILED_DB_RESTORE held the site closed, and plain ./sb install re-attempted the rollback to rolled_back at the source with the data of before.'
