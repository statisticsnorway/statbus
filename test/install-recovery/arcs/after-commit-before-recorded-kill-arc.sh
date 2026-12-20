#!/bin/bash
#
# skvfnn (2026-12-19): V's db.migration row now commits in V's own transaction
# (cli/internal/migrate runMigrationFile), so at this stall V is committed AND recorded:
# the committed-but-unrecorded state described below no longer exists, and the stall
# check asserts the new state. B carries a second migration (V_VERSION_2) that is still
# pending at the kill, so recovery finds the box behind the target and restores the
# snapshot: the row still ends rolled_back, now because V_VERSION_2 is pending, not because
# a re-applied V conflicts. Observed: arc run 50437041416. The text below describes the
# window as it was before skvfnn.
# Arc: after-commit-before-recorded-kill  (STATBUS-071 §9(5) / doc-017 §3 — 5d CAT-C, Layer 0)
#
# The SUBPROCESS variant of the "after-commit-before-recorded" cell.
# install A → register/schedule B(=working-V, non-idempotent) → the daemon's
# applyPostSwap spawns `./sb migrate up` (subprocess); the subprocess COMMITS
# V's migration tx (the fixture table) then PARKS at inject.StallHere
# (migrate.go:844, "migrate-subprocess-killed-after-commit-before-recorded") in
# the ~ms window AFTER the tx commit, BEFORE the db.migration ledger INSERT.
# The harness SIGKILLs the migrate SUBPROCESS only — the parent daemon stays
# alive. The parent's runCommandToLog(migrate) returns the subprocess's
# kill-signal error; applyPostSwap calls postSwapFailure → ground truth check
# → GroundTruthBehind (V committed but unrecorded = HasPending=true) → rollback
# → restoreDatabase (snapshot restore, V's effects erased) → os.Exit(75).
# Systemd restarts the daemon; the restarted daemon boots clean (no flag, no
# pending migrations, no uncommitted state). Terminal: row=rolled_back.
#
# Layer 0 in-process recovery: the SAME daemon process that ran applyPostSwap
# handles the rollback WITHOUT a prior systemd restart — only the subprocess
# dies. The parent daemon exits via os.Exit(75) after completing rollback, so
# exactly ONE systemd restart follows (contrast: the parent-kill arc requires
# TWO restarts: SIGKILL + post-recovery rollback exit-75).
#
# DETERMINISM (doc-017 §3, load-bearing): rolled_back is deterministic ONLY if
# the re-apply RELIABLY conflicts. The existing working-V is `CREATE TABLE
# public.upgrade_arc_fixture` (NO IF NOT EXISTS) → NON-IDEMPOTENT → snapshot
# restore removes the fixture table → db.migration has no V entry → boot-migrate
# finds nothing pending. Rollback is clean, no re-wedge.
#
# READINESS DETECTION (custom — same as postswap-after-commit-kill-arc.sh): the
# stall fires IN the migrate subprocess (migrate.go:844); `wait_for_inject_stall_ready`
# also works here (pgrep /sb migrate up finds the subprocess), but the custom
# state check is preferred for consistency: fixture table EXISTS (V committed)
# AND db.migration max is still baseline (V unrecorded).
#
# Inputs (env): BASE_SHA, B_FULL (40-hex), B_BRANCH, V_VERSION, SB_ARC_TRUSTED_SIGNER. VM name = $1.

set -euo pipefail

VM_NAME="${1:-statbus-arc-after-commit-subprocess-kill}"
TICK_WAIT_S="${TICK_WAIT_S:-120}"
STALL_WAIT_S="${STALL_WAIT_S:-300}"            # budget to reach the after-commit stall
RECOVER_BUDGET_S="${RECOVER_BUDGET_S:-600}"    # budget for autonomous Layer 0 recovery → rolled_back
INPROGRESS_BUDGET_S="${INPROGRESS_BUDGET_S:-300}"
INJECT_CLASS="migrate-subprocess-killed-after-commit-before-recorded"
RELEASE_FILE="/tmp/arc-after-commit-subprocess-release"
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

# _dump_after_commit_before_recorded_failure_diagnostics — STATBUS-155 rider
# (mirrors postswap-health-park-arc.sh's _dump_health_park_failure_diagnostics):
# on ANY non-zero exit, pull B's own upgrade progress log + the daemon journal
# + its row state to STDERR BEFORE _arc_cleanup removes the release marker /
# inject drop-in and cleanup_vm reaps the VM, so a red run is self-sufficient
# without needing a kept VM. Best-effort throughout (|| true) — a diagnostics
# failure must never mask the real assertion error that triggered this trap.
_dump_after_commit_before_recorded_failure_diagnostics() {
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
        echo "── B's upgrade progress log (maintenance/logs/$log_rel) ──" >&2
        VM_EXEC bash -c "{ cat ~/statbus/maintenance/logs/'$log_rel' 2>/dev/null || cat ~/statbus/tmp/upgrade-logs/'$log_rel'; } 2>/dev/null" >&2 || echo "  (could not read the progress log)" >&2
    else
        echo "  (no log_relative_file_path found for B's row — row absent or DB unreachable)" >&2
    fi
    echo "── row state at exit (B's row, commit_sha = ${B_FULL:-?}) ──" >&2
    VM_EXEC bash -c "cd ~/statbus && echo \"SELECT id, state, recovery_attempts, recovery_parked_at IS NOT NULL AS parked, COALESCE(recovery_parked_reason,''), error FROM public.upgrade WHERE commit_sha = '${B_FULL:-}' ORDER BY id DESC LIMIT 1;\" | ./sb psql" >&2 || echo "  (could not query row state — VM/DB unreachable)" >&2
    echo "══════════ end failure diagnostics ══════════" >&2
}

trap 'rc=$?; if [ "$rc" -ne 0 ]; then _dump_after_commit_before_recorded_failure_diagnostics; fi; _arc_cleanup; cleanup_vm "$VM_NAME"; exit $rc' EXIT

echo "════════════════════════════════════════════════════════════════"
echo "  Arc: after-commit-before-recorded-kill  (doc-017 §3 — Layer 0 subprocess kill)"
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
echo "── schedule B (daemon runs it → backup → swap → applyPostSwap migrate → V commits → StallHere :844) ──"
VM_EXEC bash -c "cd ~/statbus && ./sb upgrade schedule $B_FULL 2>&1 | tail -20"

echo ""
echo "── waiting for B → in_progress ──"
arc_wait_row_state "$B_FULL" "in_progress" "$INPROGRESS_BUDGET_S"
NRESTARTS_BASELINE=$(arc_nrestarts)   # post the dispatch reset-failed (service.go:3926)
echo "  baseline NRestarts (post-claim): $NRESTARTS_BASELINE"

# ── CUSTOM readiness: detect the committed-but-unrecorded stall STATE directly ──
# The migrate subprocess (./sb migrate up under applyPostSwap) stalls at
# migrate.go:844 AFTER V's tx commits. Custom detection: fixture table EXISTS
# (V committed) AND db.migration max still = baseline (V unrecorded).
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
[ "$STALL_OK" = "1" ] || { echo "✗ after-commit stall never engaged within ${STALL_WAIT_S}s (table=$TBL db.migration=$MX V=$V_VERSION row=$ST) — V did not commit with its db.migration row and park (dropin/restart/inject-site failed, or the row did not commit with V)" >&2; exit 1; }

# ── SIGKILL the migrate SUBPROCESS (NOT the daemon parent) → V left COMMITTED-but-UNRECORDED ──
# The subprocess cmdline is /home/statbus/statbus/sb migrate up --verbose
# (service.go:4751 runCommandToLog); pgrep -nf '/sb migrate up' matches it.
echo ""
echo "── SIGKILL the migrate subprocess during the after-commit stall (V committed, ledger INSERT not yet run) ──"
# STATBUS-021 / U1 fix: capture the migrate-subprocess PID FRESH at kill time and
# CONFIRM it is dead BEFORE releasing the stall. The old path captured the PID into a
# variable and released the stall unconditionally; a stale-PID miss then let the
# un-killed subprocess finish → a FALSE 'completed'. arc_kill_confirmed aborts loudly
# on a miss, so the release below is reached ONLY on a confirmed kill.
arc_kill_confirmed "$VM_NAME" migrate-subprocess || exit 1

# Remove the release file + dropin so the parent daemon's Layer 0 recovery
# (postSwapFailure → rollback → os.Exit(75)) does not re-stall on exit-75's
# systemd-restart boot path. The restarted daemon's boot-migrate-up finds
# nothing pending (rollback restored the snapshot) and proceeds cleanly.
echo "── removing the inject release file + dropin (recovery path must not re-stall) ──"
VM_EXEC bash -c "rm -f $RELEASE_FILE; rm -f ~/.config/systemd/user/$(upgrade_unit_name).d/inject.conf; systemctl --user daemon-reload 2>/dev/null" || true

# ── Layer 0 autonomous recovery: parent daemon catches subprocess death →
#    postSwapFailure → GroundTruthBehind → rollback → restoreDatabase → os.Exit(75)
#    → systemd restart → daemon boots clean → rolled_back ──
echo ""
echo "── waiting for autonomous Layer 0 recovery → rolled_back (parent handles in-process, then exit-75 → restart → clean boot) ──"
arc_wait_row_state "$B_FULL" "rolled_back" "$RECOVER_BUDGET_S"

echo ""
echo "── convergence checks (deterministic rolled_back — Layer 0 subprocess-kill recovery) ──"
# CONTRACT: the rollback restored the pre-upgrade snapshot — the orphan fixture
# table (committed by V after the backup) must be GONE (faithful restore, not hollow).
ORPHAN=$(table_exists)
[ "$ORPHAN" = "f" ] || { echo "✗ faithful-restore: $FIXTURE_TABLE still present after rollback (orphan=$ORPHAN) — DB not actually restored (hollow rolled_back)" >&2; exit 1; }
echo "  ✓ orphan $FIXTURE_TABLE gone — the pre-upgrade snapshot was actually restored"

# CONTRACT: V was NOT recorded (rolled back, not forward-completed).
POST_MAX=$(migration_max)
[ "$POST_MAX" = "$BASELINE_MAX_VERSION" ] || { echo "✗ db.migration max changed ($BASELINE_MAX_VERSION → $POST_MAX) — V was recorded; expected rolled-back-to-baseline" >&2; exit 1; }
echo "  ✓ db.migration max back at baseline ($POST_MAX) — V unrecorded (rolled back, not forward-completed)"

assert_demo_data_present "$VM_NAME"
assert_demo_data_counts_match_snapshot "$VM_NAME" "$DATA_SNAPSHOT"
assert_flag_file_absent "$VM_NAME"
# Layer 0: one rollback exit-75 → one systemd restart → clean boot. Allow baseline+3 for headroom.
assert_systemd_restart_counter_bounded "$VM_NAME" "$(upgrade_unit_name)" "$((NRESTARTS_BASELINE + 3))"
assert_health_passes "$VM_NAME"

echo ""
echo "PASS: after-commit-before-recorded-kill (V committed-but-unrecorded → SIGKILL migrate subprocess → parent Layer 0 in-process recovery → rollback → rolled_back; orphan restored away; data intact; healthy)"
