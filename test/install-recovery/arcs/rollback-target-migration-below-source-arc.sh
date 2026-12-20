#!/bin/bash
# Arc: rollback-target-migration-below-source (k7ajs4)
#
# An upgrade A -> B has two ways out, forward to B or back to A, and nothing of
# B runs on the way back. B adds a failing migration V versioned BELOW A's
# newest migration and below A's daemon schema floor (lineage failingbelow), the
# shape of a release whose migration was written before the source's newest
# landed. Forward fails on V, so the box rolls back. The rollback restores A's
# snapshot and checks that its db.migration equals A's migration set; it runs no
# migration, so V never runs on A's database.
#
# Before k7ajs4 the rollback replayed `migrate up --to <floor>` with B's files on
# disk, ran V again on A's restored database and held at
# ROLLBACK_SCHEMA_FLOOR_FAILED (seen on flux 2026-12-17 16:38).
#
# Terminal: rolled_back, V unrecorded, byte-identical clean slate, data intact,
# A's tree and ./sb serving.
#
# Inputs (env): BASE_SHA, B_FULL, B_BRANCH, V_VERSION, SB_ARC_TRUSTED_SIGNER.
set -euo pipefail

VM_NAME="${1:-statbus-arc-rollback-below-source}"
UPGRADE_BUDGET_S="${UPGRADE_BUDGET_S:-1200}"
TICK_WAIT_S="${TICK_WAIT_S:-120}"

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
source "$LIB_DIR/schema-floor-assertions.sh"

_dump_below_source_diagnostics() {
    echo "══════════ failure diagnostics ══════════" >&2
    VM_EXEC bash -c "journalctl --user -u $(upgrade_unit_name) --no-pager -n 300 2>/dev/null" >&2 || true
    VM_EXEC bash -c "cat ~/statbus/tmp/upgrade-in-progress.json 2>/dev/null || echo '(flag absent)'" >&2 || true
    local log_rel
    log_rel=$(VM_EXEC bash -c "cd ~/statbus && echo \"SELECT COALESCE(log_relative_file_path,'') FROM public.upgrade WHERE commit_sha = '${B_FULL}' ORDER BY id DESC LIMIT 1;\" | ./sb psql -t -A" 2>/dev/null | tr -d ' \r\n') || log_rel=""
    [ -z "$log_rel" ] || VM_EXEC bash -c "cat ~/statbus/maintenance/logs/'$log_rel'" >&2 || true
    VM_EXEC bash -c "cd ~/statbus && echo \"SELECT id, state, failure_code, error FROM public.upgrade WHERE commit_sha = '${B_FULL}' ORDER BY id;\" | ./sb psql" >&2 || true
}
trap 'rc=$?; if [ "$rc" -ne 0 ]; then _dump_below_source_diagnostics; fi; cleanup_vm "$VM_NAME"; exit $rc' EXIT

echo "  Arc: rollback-target-migration-below-source  A=${BASE_SHA:0:8}  B=${B_FULL:0:8}  V=${V_VERSION}"

# V sorts below A's newest migration: the case this arc exists for.
A_NEWEST=$(git ls-tree --name-only "$BASE_SHA" -- migrations/ | sed -nE 's#^migrations/([0-9]{14})_.*\.up\.sql$#\1#p' | sort -n | tail -1)
[ "$V_VERSION" -lt "$A_NEWEST" ] || { echo "✗ fixture V=$V_VERSION does not sort below A's newest $A_NEWEST" >&2; exit 1; }

arc_prepare_box
DATA_SNAPSHOT=$(snapshot_demo_data_counts "$VM_NAME")
BASELINE_FP=$(capture_db_fingerprint baseline)
BASE_SB=$(VM_EXEC bash -c 'cd ~/statbus && ./sb --version 2>/dev/null | head -1')

arc_to "$B_FULL" "$B_BRANCH" "B (V below source fails, rolls back)" "rolled_back"

[ "$(migration_row_count)" = 0 ] || { echo "✗ V=$V_VERSION is recorded in db.migration after the rollback" >&2; exit 1; }
assert_fingerprint_matches "post-rollback == post-A" "$BASELINE_FP" baseline
assert_demo_data_counts_match_snapshot "$VM_NAME" "$DATA_SNAPSHOT"
assert_flag_file_absent "$VM_NAME"
assert_health_passes "$VM_NAME"
[ "$(VM_EXEC bash -c 'cd ~/statbus && git rev-parse HEAD' | tr -d ' \r\n')" = "$BASE_SHA" ] || { echo '✗ source tree not restored' >&2; exit 1; }
[ "$(VM_EXEC bash -c 'cd ~/statbus && ./sb --version 2>/dev/null | head -1')" = "$BASE_SB" ] || { echo '✗ source ./sb not restored' >&2; exit 1; }
LOG_REL=$(VM_EXEC bash -c "cd ~/statbus && echo \"SELECT log_relative_file_path FROM public.upgrade WHERE commit_sha = '$B_FULL' ORDER BY id DESC LIMIT 1;\" | ./sb psql -t -A" | tr -d ' \r\n')
LOG=$(VM_EXEC bash -c "cat ~/statbus/maintenance/logs/'$LOG_REL'")
assert_rollback_retry_order "$LOG"
echo "PASS: rollback-target-migration-below-source (rolled_back; restored db.migration equals A's set; V never ran on A; data intact; A serving)"
