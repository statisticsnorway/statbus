#!/bin/bash
# Scenario: 0-recreate-same-sha
# LXD_START=installed-candidate
# HARNESS_SKIP_DEFAULT (on demand: run with --scenario 0-recreate-same-sha)
#
# Plain goal: an upgrade with --recreate (delete and recreate the database) to
# the version already installed ends with the API serving the new schema, in
# minutes, without compiling images on the server. Task mwrsva (ck1crs
# 0-no-egress 2026-12-03: the recreate built the db image from source for
# 19 minutes, then rest answered PGRST202 for public.auth_status because the
# seed restore never told PostgREST to reload its schema cache).
#
# Shape, on the installed candidate:
#   schedule the installed commit with --recreate -> the row completes within
#   the budget; the upgrade log has no image build lines; rest/rpc/auth_status
#   answers 200; the health check passes.
# The cross-version form (a release recreated into the candidate) is
# 0-recreate-upgrade.
#
# Usage:
#   ./test/install-recovery/scenarios/0-recreate-same-sha.sh <vm_name>

set -euo pipefail

VM_NAME="${1:-statbus-recovery-0-recreate-same-sha}"
HARNESS_DEPLOYMENT_MODE=standalone
HARNESS_UPGRADE_CHANNEL=stable

LIB_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/lib"
REPO_ROOT="$(cd "$LIB_DIR/../../.." && pwd)"
source "$LIB_DIR/release-baseline.sh"
source "$LIB_DIR/candidate-ref.sh"
if [ -n "${INSTALL_TARGET_COMMIT:-}" ]; then
    resolve_commit_install_target "$REPO_ROOT" 0-recreate-same-sha || exit 1
else
    : "${INSTALL_TARGET_TAG:?0-recreate-same-sha needs INSTALL_TARGET_TAG or INSTALL_TARGET_COMMIT}"
    TARGET_SHA=$(git -C "$REPO_ROOT" rev-parse "${INSTALL_TARGET_TAG}^{commit}")
    [ "$TARGET_SHA" = "$(git -C "$REPO_ROOT" rev-parse HEAD)" ] || { echo 'ERROR: candidate tag must point at HEAD' >&2; exit 1; }
fi
source "$LIB_DIR/vm-bootstrap.sh"
source "$LIB_DIR/assertions.sh"
source "$LIB_DIR/recreate.sh"

trap 'rc=$?; cleanup_vm "$VM_NAME"; exit $rc' EXIT

bootstrap_install_test_vm "$VM_NAME" "$INSTALL_TARGET_TAG"
install_statbus_at_sha "$VM_NAME" "$TARGET_SHA" "$INSTALL_TARGET_TAG"
assert_health_passes "$VM_NAME"
echo "── same-sha recreate ${TARGET_SHA:0:8} ──"
run_recreate_upgrade "$VM_NAME" "$TARGET_SHA"
echo "PASS: 0-recreate-same-sha"
