#!/bin/bash
#
# skvfnn (2026-12-19): V's db.migration row now commits in V's own transaction
# (cli/internal/migrate runMigrationFile), so this stall point sees V committed AND
# recorded; the committed-but-unrecorded state described below no longer exists. The
# kill now leaves the box at the new version, and recovery resumes forward to
# 'completed' with the fixture table and V's ledger row in place. The description of
# the old window below is kept as history of what this cell guarded.
# Arc: postswap-after-commit-kill  (STATBUS-071 §9(5) / doc-017 §3 — 5d CAT-C)
#
# The "after-commit-before-recorded" cell of the migrate commit↔record boundary,
# driven the REAL way (no fabrication): install A → register/schedule B(=working-V)
# via the Albania mechanism → the daemon's applyPostSwap migrate COMMITS V's tx
# (the fixture table) then PARKS at inject.StallHere (migrate.go:845,
# "upgrade-service-parent-killed-after-commit-before-recorded") in the ~ms window
# AFTER the tx commit, BEFORE the db.migration ledger INSERT. The harness SIGKILLs
# the daemon during that stall → V is COMMITTED-but-UNRECORDED. Recovery (systemd
# restart → recoverFromFlag → resumePostSwap; HasPending=true since the ledger row
# is missing → NO self-heal) re-runs migrate.Up → re-applies V → "relation already
# exists" → migrate FAILS → postSwapFailure → rollback → restoreDatabase → the row
# converges to 'rolled_back' (the rune shape). Replaces the FABRICATE-based legacy
# 3-postswap-migrate-killed-after-commit (which abandoned real kill-timing as flaky;
# the StallHere site makes the window a reliable stall, and B=working-V is a real
# pending delta — so both legacy fragilities are gone).
#
# DETERMINISM (doc-017 §3, load-bearing): rolled_back is deterministic ONLY if the
# re-apply RELIABLY conflicts. The existing working-V is `CREATE TABLE
# public.upgrade_arc_fixture` (NO IF NOT EXISTS) → NON-IDEMPOTENT → re-apply errors
# "already exists". So NO construct change — the existing else-branch working-V IS
# the non-idempotent fixture this cell needs. (Contrast mid-tx, where the rollback
# of the uncommitted tx lets the same V re-apply CLEANLY → completed.)
#
# READINESS DETECTION (custom — NOT wait_for_inject_stall_ready): that helper polls
# for a `/sb migrate up` SUBPROCESS (wedge-helpers.sh:366), which does NOT exist on
# the daemon-inline executeUpgrade path (migrate runs IN the daemon). The
# StallHere(:845) parks the DAEMON after V's tx commits, so we detect the
# committed-but-unrecorded stall STATE directly: the fixture table EXISTS (V
# committed) AND db.migration max is still baseline (V unrecorded).
#
# Inputs (env): BASE_SHA, B_FULL (40-hex), B_BRANCH, V_VERSION, SB_ARC_TRUSTED_SIGNER. VM name = $1.

set -euo pipefail

VM_NAME="${1:-statbus-arc-postswap-after-commit-kill}"
TICK_WAIT_S="${TICK_WAIT_S:-120}"
STALL_WAIT_S="${STALL_WAIT_S:-300}"            # budget to reach the after-commit stall
RECOVER_BUDGET_S="${RECOVER_BUDGET_S:-600}"    # budget for autonomous recovery → completed
INPROGRESS_BUDGET_S="${INPROGRESS_BUDGET_S:-300}"
INJECT_CLASS="upgrade-service-parent-killed-after-commit-before-recorded"
RELEASE_FILE="/tmp/arc-after-commit-release"
FIXTURE_TABLE="public.upgrade_arc_fixture"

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

# _dump_postswap_after_commit_kill_failure_diagnostics — STATBUS-155 rider
# (mirrors postswap-health-park-arc.sh's _dump_health_park_failure_diagnostics):
# on ANY non-zero exit, pull B's own upgrade progress log + the daemon journal
# + its row state to STDERR BEFORE _arc_cleanup removes the release marker /
# inject drop-in and cleanup_vm reaps the VM, so a red run is self-sufficient
# without needing a kept VM. Best-effort throughout (|| true) — a diagnostics
# failure must never mask the real assertion error that triggered this trap.
_dump_postswap_after_commit_kill_failure_diagnostics() {
    echo "" >&2
    echo "══════════ failure diagnostics (daemon journal + flag + B's progress log + row state) ══════════" >&2
    # STATBUS-296: SSH-only captures first — db-dependent captures (log_rel
    # query, row state) last and individually guarded, so a down/unreachable
    # db reports itself as a datum instead of aborting the rest under this
    # file's set -e.
    echo "── daemon journal ($(upgrade_unit_name), last 400 lines) ──" >&2
    VM_EXEC bash -c "journalctl --user -u $(upgrade_unit_name) --no-pager -n 400 2>/dev/null" >&2 || echo "  (could not read the journal)" >&2
    echo "── flag file at exit ──" >&2
    VM_EXEC bash -c "cat ~/statbus/tmp/upgrade-in-progress.json 2>/dev/null || echo '(flag absent)'" >&2 || true
    local log_rel
    log_rel=$(VM_EXEC bash -c "cd ~/statbus && echo \"SELECT COALESCE(log_relative_file_path,'') FROM public.upgrade WHERE commit_sha = '${B_FULL:-}' ORDER BY id DESC LIMIT 1;\" | ./sb psql -t -A" 2>/dev/null | tr -d ' \r\n') || { echo "  (could not query B's row log path — VM/DB unreachable)" >&2; log_rel=""; }
    if [ -n "$log_rel" ]; then
        echo "── B's upgrade progress log (tmp/logs/$log_rel) ──" >&2
        VM_EXEC bash -c "{ cat ~/statbus/tmp/logs/'$log_rel' 2>/dev/null || cat ~/statbus/tmp/upgrade-logs/'$log_rel'; } 2>/dev/null" >&2 || echo "  (could not read the progress log)" >&2
    else
        echo "  (no log_relative_file_path found for B's row — row absent or DB unreachable)" >&2
    fi
    echo "── row state at exit (B's row, commit_sha = ${B_FULL:-?}) ──" >&2
    VM_EXEC bash -c "cd ~/statbus && echo \"SELECT id, state, recovery_attempts, recovery_parked_at IS NOT NULL AS parked, COALESCE(recovery_parked_reason,''), error FROM public.upgrade WHERE commit_sha = '${B_FULL:-}' ORDER BY id DESC LIMIT 1;\" | ./sb psql" >&2 || echo "  (could not query row state — VM/DB unreachable)" >&2
    echo "══════════ end failure diagnostics ══════════" >&2
}

trap 'rc=$?; if [ "$rc" -ne 0 ]; then _dump_postswap_after_commit_kill_failure_diagnostics; fi; _arc_cleanup; cleanup_vm "$VM_NAME"; exit $rc' EXIT

echo "════════════════════════════════════════════════════════════════"
echo "  Arc: postswap-after-commit-kill  (doc-017 §3 — V committed with its row → completed)"
echo "  A=${BASE_SHA:0:8}  B=${B_FULL:0:8}  V=${V_VERSION}  inject=${INJECT_CLASS}"
echo "════════════════════════════════════════════════════════════════"

row_state()     { VM_EXEC bash -c "cd ~/statbus && echo \"SELECT $UPGRADE_ROW_STATE_SQL FROM public.upgrade WHERE commit_sha = '$B_FULL' ORDER BY id DESC LIMIT 1;\" | ./sb psql -t -A" 2>/dev/null | tr -d ' \r\n' || echo "?"; }
table_exists()  { VM_EXEC bash -c "cd ~/statbus && echo \"SELECT (to_regclass('$FIXTURE_TABLE') IS NOT NULL);\" | ./sb psql -t -A" 2>/dev/null | tr -d ' \r\n' || echo "?"; }
migration_max() { VM_EXEC bash -c "cd ~/statbus && echo 'SELECT COALESCE(MAX(version),0) FROM db.migration;' | ./sb psql -t -A" 2>/dev/null | tr -d ' \r\n' || echo "?"; }

# ── A: install + prepare; register B(=working-V, non-idempotent) ──
arc_prepare_box
DATA_SNAPSHOT=$(snapshot_demo_data_counts "$VM_NAME")
echo "  pre-trigger data snapshot: $DATA_SNAPSHOT"
BASELINE_MAX_VERSION=$(migration_max)
echo "  baseline db.migration max_version: $BASELINE_MAX_VERSION"


echo ""
echo "── register B (daemon up) ──"
VM_EXEC bash -c "cd ~/statbus && git fetch origin $B_BRANCH && git cat-file -e $B_FULL"
VM_EXEC bash -c "cd ~/statbus && ./sb upgrade register $B_FULL 2>&1 | tail -20"
wait_for_upgrade_candidate_ready "$VM_NAME" "$B_FULL" "$TICK_WAIT_S"

# ── arm the after-commit StallHere via dropin + RESTART the unit (before scheduling) ──
arc_install_stall_dropin "$INJECT_CLASS" "$RELEASE_FILE"

echo ""
echo "── schedule B (daemon runs it → backup → swap → applyPostSwap migrate → V commits → StallHere :845) ──"
VM_EXEC bash -c "cd ~/statbus && ./sb upgrade schedule $B_FULL 2>&1 | tail -20"

echo ""
echo "── waiting for B → in_progress ──"
arc_wait_row_state "$B_FULL" "in_progress" "$INPROGRESS_BUDGET_S"
NRESTARTS_BASELINE=$(arc_nrestarts)   # post the dispatch reset-failed (service.go:3926)
echo "  baseline NRestarts (post-claim): $NRESTARTS_BASELINE"

# ── CUSTOM readiness: detect the committed-but-unrecorded stall STATE directly ──
echo ""
echo "── waiting for the after-commit stall (fixture table and V's db.migration row committed together) ──"
elapsed=0; STALL_OK=0
while [ "$elapsed" -lt "$STALL_WAIT_S" ]; do
    TBL=$(table_exists); MX=$(migration_max); ST=$(row_state)
    if [ "$TBL" = "t" ] && [ "$MX" = "$V_VERSION" ] && [ "$ST" = "in_progress" ]; then
        echo "  ✓ after-commit stall engaged at t+${elapsed}s: $FIXTURE_TABLE committed with its db.migration row (max=$MX), row in_progress"
        STALL_OK=1; break
    fi
    [ $((elapsed % 20)) -eq 0 ] && echo "    [t+${elapsed}s] table=$TBL db.migration=$MX (V=$V_VERSION) row=$ST"
    sleep 5; elapsed=$((elapsed + 5))
done
[ "$STALL_OK" = "1" ] || { echo "✗ after-commit stall never engaged within ${STALL_WAIT_S}s (table=$TBL db.migration=$MX V=$V_VERSION row=$ST) — V did not commit with its row and park (dropin/restart/inject-site failed, or the row did not commit with V)" >&2; exit 1; }

# ── SIGKILL the daemon during the stall → V left COMMITTED-but-UNRECORDED ──
echo ""
echo "── SIGKILL the upgrader parent during the after-commit stall (V committed, ledger INSERT not yet run) ──"
# STATBUS-021 / U1 fix: SIGKILL the daemon's CURRENT systemd MainPID (captured FRESH
# — it survives the exit-42 handoff respawn that made the old pgrep'd/captured PID
# stale, so the SIGKILL no longer hits 'No such process') and CONFIRM the death BEFORE
# releasing. arc_kill_confirmed aborts loudly on a miss → the release below runs ONLY
# on a confirmed kill (releasing after a miss manufactured the U1 false 'completed').
arc_kill_confirmed "$VM_NAME" daemon-mainpid || exit 1

# Remove the release file + dropin so the AUTONOMOUS recovery re-run does NOT re-park
# (the StallHere needs the release file; gone → re-run proceeds to the conflict).
echo "── removing the inject release file + dropin (recovery re-run must not re-stall) ──"
VM_EXEC bash -c "rm -f $RELEASE_FILE; rm -f ~/.config/systemd/user/$(upgrade_unit_name).d/inject.conf; systemctl --user daemon-reload 2>/dev/null" || true

# ── autonomous recovery: systemd restart → recoverFromFlag → re-apply → conflict → rollback → rolled_back ──
echo ""
echo "── waiting for autonomous recovery → completed (V recorded, nothing to re-apply; recovery resumes forward) ──"
arc_wait_row_state "$B_FULL" "completed" "$RECOVER_BUDGET_S"

echo ""
echo "── convergence checks (forward completion: V and its row committed together) ──"
FIXTURE=$(table_exists)
[ "$FIXTURE" = "t" ] || { echo "✗ $FIXTURE_TABLE absent after completion (fixture=$FIXTURE) — V's change was lost" >&2; exit 1; }
echo "  ✓ $FIXTURE_TABLE present — V's change kept"
POST_MAX=$(migration_max)
[ "$POST_MAX" = "$V_VERSION" ] || { echo "✗ db.migration max is $POST_MAX, want V=$V_VERSION — V's row is missing or another version was recorded" >&2; exit 1; }
echo "  ✓ db.migration max = V ($POST_MAX) — V recorded once, not re-applied"

assert_demo_data_present "$VM_NAME"
assert_demo_data_counts_match_snapshot "$VM_NAME" "$DATA_SNAPSHOT"
assert_flag_file_absent "$VM_NAME"
assert_systemd_restart_counter_bounded "$VM_NAME" "$(upgrade_unit_name)" "$((NRESTARTS_BASELINE + 3))"
assert_health_passes "$VM_NAME"

echo ""
echo "PASS: postswap-after-commit-kill (V committed with its db.migration row → SIGKILL upgrader → recovery resumes forward → completed; V kept and recorded once; data intact; healthy)"
