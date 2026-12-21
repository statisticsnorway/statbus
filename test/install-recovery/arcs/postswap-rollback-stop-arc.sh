#!/bin/bash
# Arc: postswap-rollback-stop  (hug rh79ga)
#
# WHAT THIS PROVES: a stop of the upgrade service during a rollback is not a
# rollback failure. systemctl stop (or restart, or a reboot) sends SIGTERM;
# Service.Run's context ends, and the rollback's next context-bound step fails
# because of the stop, not because of the database. That rollback must leave
# its marker for the next start, which continues the rollback to rolled_back
# with maintenance lifted and the site serving. Before the fix the stopped
# process recorded ROLLBACK_FAILED_DB_RESTORE (marker phase
# rollback-restore-failed) and the next start held the site closed until a
# person ran ./sb install (first seen on Kubernetes, tmp/rh79ga-flux/).
#
# HOW: a real A->B(V_fail) upgrade; B's migration fails, B's binary rolls back
# and the restore-db-stall-watchdog inject parks it just before the snapshot
# rsync. With the restore parked: systemctl --user stop (SIGTERM, the unit's
# TimeoutStopSec=15min lets the process finish its step), then release the
# stall. The stopped process runs the rsync and reaches the restored database's
# start with its context cancelled, the exact moment of the Kubernetes report.
# Then systemctl --user start, and the next process must finish the rollback.
#
# Inputs (env): BASE_SHA, B_FULL (40-hex), B_BRANCH, V_VERSION, SB_ARC_TRUSTED_SIGNER. VM name = $1.

set -euo pipefail

VM_NAME="${1:-statbus-arc-postswap-rollback-stop}"
TICK_WAIT_S="${TICK_WAIT_S:-120}"
INPROGRESS_BUDGET_S="${INPROGRESS_BUDGET_S:-300}"
RESTORE_START_BUDGET_S="${RESTORE_START_BUDGET_S:-300}"
STOP_BUDGET_S="${STOP_BUDGET_S:-300}"
SETTLE_WATCH_S="${SETTLE_WATCH_S:-600}"
INJECT_CLASS="restore-db-stall-watchdog"
RELEASE_FILE="/tmp/arc-restore-stall-release"
RESTORE_MARKER="Restoring database from ~/statbus-upgrade-snapshots/pre-upgrade-active ..."
STOP_MARKER="Stopping during the rollback"

: "${BASE_SHA:?BASE_SHA required}"
: "${B_FULL:?B_FULL required}"
: "${B_BRANCH:?B_BRANCH required}"
: "${V_VERSION:?V_VERSION required}"

LIB_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/lib"
source "$LIB_DIR/vm-bootstrap.sh"
source "$LIB_DIR/data-helpers.sh"
source "$LIB_DIR/wedge-helpers.sh"
source "$LIB_DIR/assertions.sh"
source "$LIB_DIR/arc-helpers.sh"

_arc_cleanup() {
    VM_EXEC bash -c "rm -f $RELEASE_FILE 2>/dev/null; rm -f ~/.config/systemd/user/$(upgrade_unit_name).d/inject.conf 2>/dev/null; systemctl --user daemon-reload 2>/dev/null" 2>/dev/null || true
}

_dump_rollback_stop_failure_diagnostics() {
    echo "" >&2
    echo "══════════ failure diagnostics (daemon journal + flag + B's progress log + row state) ══════════" >&2
    echo "── daemon journal ($(upgrade_unit_name), last 400 lines) ──" >&2
    VM_EXEC bash -c "journalctl --user -u $(upgrade_unit_name) --no-pager -n 400 2>/dev/null" >&2 || echo "  (could not read the journal)" >&2
    echo "── flag file at exit ──" >&2
    VM_EXEC bash -c "cat ~/statbus/tmp/upgrade-in-progress.json 2>/dev/null || echo '(flag absent)'" >&2 || true
    local log_rel
    log_rel=$(VM_EXEC bash -c "cd ~/statbus && echo \"SELECT COALESCE(log_relative_file_path,'') FROM public.upgrade WHERE commit_sha = '${B_FULL:-}' ORDER BY id DESC LIMIT 1;\" | ./sb psql -t -A" 2>/dev/null | tr -d ' \r\n') || { echo "  (could not query B's row log path)" >&2; log_rel=""; }
    if [ -n "$log_rel" ]; then
        echo "── B's upgrade progress log (tmp/upgrade-logs/$log_rel) ──" >&2
        VM_EXEC bash -c "cat ~/statbus/tmp/upgrade-logs/'$log_rel' 2>/dev/null" >&2 || echo "  (could not read the progress log)" >&2
    fi
    echo "── row state at exit (B's row) ──" >&2
    VM_EXEC bash -c "cd ~/statbus && echo \"SELECT id, state, recovery_attempts, error FROM public.upgrade WHERE commit_sha = '${B_FULL:-}' ORDER BY id DESC LIMIT 1;\" | ./sb psql" >&2 || echo "  (could not query row state)" >&2
    echo "══════════ end failure diagnostics ══════════" >&2
}

trap 'rc=$?; if [ "$rc" -ne 0 ]; then _dump_rollback_stop_failure_diagnostics; fi; _arc_cleanup; cleanup_vm "$VM_NAME"; exit $rc' EXIT

echo "════════════════════════════════════════════════════════════════"
echo "  Arc: postswap-rollback-stop  (a stop during the rollback leaves it for the next start → rolled_back)"
echo "  A=${BASE_SHA:0:8}  B=${B_FULL:0:8}  trigger=V_fail  inject=${INJECT_CLASS}"
echo "════════════════════════════════════════════════════════════════"

row_state()    { VM_EXEC bash -c "cd ~/statbus && echo \"SELECT $UPGRADE_ROW_STATE_SQL FROM public.upgrade WHERE commit_sha = '$B_FULL' ORDER BY id DESC LIMIT 1;\" | ./sb psql -t -A" 2>/dev/null | tr -d ' \r\n' || echo "?"; }
progress_has() { VM_EXEC bash -c "grep -qF \"$1\" ~/statbus/maintenance/upgrade-progress.log 2>/dev/null && echo yes || echo no" 2>/dev/null | tr -d ' \r\n' || echo "no"; }
flag_field()   { VM_EXEC bash -c "jq -r '.$1 // \"\"' ~/statbus/tmp/upgrade-in-progress.json 2>/dev/null || echo '(flag absent)'" 2>/dev/null | tr -d '\r' || echo "?"; }
unit_active()  { VM_EXEC systemctl --user is-active "$(upgrade_unit_name)" 2>/dev/null | tr -d ' \r\n' || true; }

# ── A: install + prepare; baseline; register B(=V_fail) ──
arc_prepare_box
DATA_SNAPSHOT=$(snapshot_demo_data_counts "$VM_NAME")
echo "  pre-trigger data snapshot: $DATA_SNAPSHOT"
BASELINE_FP=$(capture_db_fingerprint baseline)
echo "  baseline fingerprint: $BASELINE_FP"

echo ""
echo "── register B (=A+V_fail) ──"
VM_EXEC bash -c "cd ~/statbus && git fetch origin $B_BRANCH && git cat-file -e $B_FULL"
VM_EXEC bash -c "cd ~/statbus && ./sb upgrade register $B_FULL 2>&1 | tail -20"
wait_for_upgrade_candidate_ready "$VM_NAME" "$B_FULL" "$TICK_WAIT_S"

arc_install_stall_dropin "$INJECT_CLASS" "$RELEASE_FILE"

echo ""
echo "── schedule B (swap → V_fail → rollback → restore parks at the stall) ──"
VM_EXEC bash -c "cd ~/statbus && ./sb upgrade schedule $B_FULL 2>&1 | tail -20"
arc_wait_row_state "$B_FULL" "in_progress" "$INPROGRESS_BUDGET_S"

echo ""
echo "── waiting for the parked restore ('${RESTORE_MARKER}') ──"
RS_TS=$(date +%s)
until [ "$(progress_has "$RESTORE_MARKER")" = "yes" ]; do
    ST=$(row_state)
    case "$ST" in completed|rolled_back|failed) echo "✗ row reached '$ST' before the restore parked (inject not armed?)" >&2; exit 1 ;; esac
    [ $(( $(date +%s) - RS_TS )) -lt "$RESTORE_START_BUDGET_S" ] || { echo "✗ the rollback never reached the restore within ${RESTORE_START_BUDGET_S}s (row '$ST')" >&2; exit 1; }
    sleep 5
done
echo "[OBSERVE] restore parked; marker step=$(flag_field step) phase=$(flag_field phase)"

# ── the stop, while the restore is parked ──
echo ""
echo "── systemctl --user stop (SIGTERM while the rollback is parked), then release the stall ──"
VM_EXEC systemctl --user --no-block stop "$(upgrade_unit_name)"
sleep 3
VM_EXEC bash -c "rm -f $RELEASE_FILE"
ST_TS=$(date +%s)
while [ "$(unit_active)" != "inactive" ] && [ "$(unit_active)" != "failed" ]; do
    [ $(( $(date +%s) - ST_TS )) -lt "$STOP_BUDGET_S" ] || { echo "✗ the stopped service did not exit within ${STOP_BUDGET_S}s (state $(unit_active))" >&2; exit 1; }
    sleep 3
done
echo "[OBSERVE] the stopped process exited after $(( $(date +%s) - ST_TS ))s; unit $(unit_active)"
echo "[OBSERVE] marker after the stop: step=$(flag_field step) phase=$(flag_field phase) rollback_failure_code=$(flag_field rollback_failure_code)"
VM_EXEC bash -c "cd ~/statbus && tail -8 maintenance/upgrade-progress.log" || true

# The stopped process left the rollback for its successor: no failure recorded.
[ "$(flag_field step)" = "rollback" ] || { echo "✗ marker step is '$(flag_field step)', want 'rollback' (the successor continues the rollback)" >&2; exit 1; }
[ -z "$(flag_field rollback_failure_code)" ] || { echo "✗ the stop was recorded as a rollback failure: $(flag_field rollback_failure_code) ($(flag_field rollback_failure))" >&2; exit 1; }
[ "$(progress_has "$STOP_MARKER")" = "yes" ] || { echo "✗ the progress log does not say the rollback was stopped ('$STOP_MARKER')" >&2; exit 1; }
echo "  ✓ the stopped rollback recorded no failure and left its marker (step rollback) for the next start"

# ── the next start finishes the rollback ──
echo ""
echo "── systemctl --user start; the next process must finish the rollback ──"
VM_EXEC systemctl --user start "$(upgrade_unit_name)"
REL_TS=$(date +%s); FINAL=""
while [ $(( $(date +%s) - REL_TS )) -lt "$SETTLE_WATCH_S" ]; do
    ST=$(row_state)
    case "$ST" in
        rolled_back) FINAL="$ST"; break ;;
        completed|failed) echo "✗ row reached '$ST' after the restart, want rolled_back" >&2; exit 1 ;;
    esac
    sleep 5
done
[ "$FINAL" = "rolled_back" ] || { echo "✗ row did not reach rolled_back within ${SETTLE_WATCH_S}s of the restart (last '$(row_state)')" >&2; exit 1; }
echo "[OBSERVE] row rolled_back $(( $(date +%s) - REL_TS ))s after the restart"

echo ""
echo "── assert the source version serves again, with the data of before ──"
assert_health_passes "$VM_NAME"
assert_flag_file_absent "$VM_NAME"
VM_EXEC bash -c "test ! -e /home/statbus/statbus/maintenance/active" || { echo "✗ maintenance is still on" >&2; exit 1; }
echo "  ✓ maintenance off"
[ "$(site_status_code /rest/rpc/auth_status)" = "200" ] || { echo "✗ /rest/rpc/auth_status answers $(site_status_code /rest/rpc/auth_status), want 200" >&2; exit 1; }
echo "  ✓ /rest/rpc/auth_status 200"
MROWS=$(migration_row_count)
[ "$MROWS" = "0" ] || { echo "✗ V_fail left a ledger row (count=$MROWS)" >&2; exit 1; }
assert_fingerprint_matches "post-rollback == post-A (rollback stopped once, finished by the next start)" "$BASELINE_FP" baseline
assert_demo_data_present "$VM_NAME"
assert_demo_data_counts_match_snapshot "$VM_NAME" "$DATA_SNAPSHOT"
assert_no_orphan_backup "$VM_NAME"

echo ""
echo "PASS: postswap-rollback-stop — a stop during the rollback recorded no failure; the next start finished it: rolled_back, maintenance off, /rest 200, data byte-identical to before."
