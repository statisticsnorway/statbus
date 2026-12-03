#!/bin/bash
# Scenario: 0-recreate-upgrade
# HARNESS_SKIP_DEFAULT (on demand: run with --scenario 0-recreate-upgrade)
#
# Plain goal: a released server upgraded with --recreate to the candidate ends
# with the API serving the candidate's schema, in minutes, without compiling
# images on the server. Task mwrsva; the same-version form is
# 0-recreate-same-sha.
#
# Shape: install the baseline release (HARNESS_FROM_REF when the runner pins
# FROM, else the newest release before the candidate); register the candidate,
# wait for ready, schedule it with --recreate -> the row completes within the
# budget; no image build lines in the upgrade log; rest/rpc/auth_status 200;
# health passes.
#
# Usage:
#   ./test/install-recovery/scenarios/0-recreate-upgrade.sh <vm_name>

set -euo pipefail

VM_NAME="${1:-statbus-recovery-0-recreate-upgrade}"
HARNESS_DEPLOYMENT_MODE=standalone
HARNESS_UPGRADE_CHANNEL=stable

LIB_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/lib"
REPO_ROOT="$(cd "$LIB_DIR/../../.." && pwd)"
source "$LIB_DIR/release-baseline.sh"
source "$LIB_DIR/candidate-ref.sh"
if [ -n "${INSTALL_TARGET_COMMIT:-}" ]; then
    resolve_commit_install_target "$REPO_ROOT" 0-recreate-upgrade || exit 1
else
    : "${INSTALL_TARGET_TAG:?0-recreate-upgrade needs INSTALL_TARGET_TAG or INSTALL_TARGET_COMMIT}"
    TARGET_SHA=$(git -C "$REPO_ROOT" rev-parse "${INSTALL_TARGET_TAG}^{commit}")
    [ "$TARGET_SHA" = "$(git -C "$REPO_ROOT" rev-parse HEAD)" ] || { echo 'ERROR: candidate tag must point at HEAD' >&2; exit 1; }
fi
INSTALL_VERSION=$(select_release_baseline_from_repo "$REPO_ROOT" "$INSTALL_TARGET_TAG")
source "$LIB_DIR/vm-bootstrap.sh"
source "$LIB_DIR/assertions.sh"
source "$LIB_DIR/data-helpers.sh"
source "$LIB_DIR/recreate.sh"

trap 'rc=$?; cleanup_vm "$VM_NAME"; exit $rc' EXIT

bootstrap_install_test_vm "$VM_NAME" "$INSTALL_VERSION"
install_statbus_in_vm "$VM_NAME" "$INSTALL_VERSION"
assert_health_passes "$VM_NAME"
echo "── recreate upgrade $INSTALL_VERSION -> ${TARGET_SHA:0:8} ──"
VM_EXEC bash -c "cd ~/statbus && ./sb upgrade register $TARGET_SHA 2>&1 | tail -5"
wait_for_upgrade_candidate_ready "$VM_NAME" "$TARGET_SHA" 900
run_recreate_upgrade "$VM_NAME" "$TARGET_SHA"
echo "PASS: 0-recreate-upgrade"
