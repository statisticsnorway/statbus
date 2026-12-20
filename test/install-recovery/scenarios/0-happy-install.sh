#!/bin/bash
# Scenario: 0-happy-install
#
# Fresh Ubuntu VM → the candidate's real install.sh → a healthy StatBus at
# the candidate, using its tagged sb-linux-<arch> release asset and published
# images at its commit, in standalone mode with a supplied TLS certificate.
# Then apply operator tuning in a labelled second phase and verify consumers.
# Proves release-ladder.md rung 4, not a baseline hop.
# This is "install-works" in STATBUS-359's pending naming scheme.
# Assert the installed binary identity, newest public.upgrade row, and health
# on the box. Explicit deployment/trust input preserves an absent ~/statbus until
# install.sh itself clones it through FRESH. No pre-clone or custom procurement.
#
# STATBUS-429 AC4: the supplied TLS certificate reaches the box ONLY through
# the product's own installer inputs (STATBUS_TLS_CERT_FILE /
# STATBUS_TLS_KEY_FILE, the harness's existing CA-signed material), never
# through the answer file's container paths or the harness's manual
# caddy/data/custom-certs staging. The installer's Certificate step — the
# same code path as ./sb cert install — must place the files and write
# .env.config itself, so this scenario proves a fresh install is born
# serving the supplied certificate.
#
# Usage:
#   ./test/install-recovery/scenarios/0-happy-install.sh <vm_name>
#
# Optional env:
#   KEEP_VM=1             Leave VM running on failure for debugging
#   INSTALL_TARGET_TAG=... Release-shaped tag at HEAD (default: newest at HEAD)

set -euo pipefail

VM_NAME="${1:-statbus-recovery-0-happy-install}"
# Standalone is the NSO deployment. Supply a certificate without public DNS.
HARNESS_DEPLOYMENT_MODE="${HARNESS_DEPLOYMENT_MODE:-standalone}"
HARNESS_UPGRADE_CHANNEL="${HARNESS_UPGRADE_CHANNEL:-stable}"
if [ "$HARNESS_DEPLOYMENT_MODE" != standalone ] || [ "$HARNESS_UPGRADE_CHANNEL" != stable ]; then
    echo "ERROR: 0-happy-install requires standalone mode and the default stable channel" >&2
    exit 1
fi
# The certificate goes through the product installer inputs (see header).
HARNESS_CERT_THROUGH_INSTALLER=1


LIB_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/lib"
REPO_ROOT="$(cd "$LIB_DIR/../../.." && pwd)"
source "$LIB_DIR/release-baseline.sh"
source "$LIB_DIR/candidate-ref.sh"
# Validate the candidate BEFORE provisioning. A tag target proves the
# release-asset install; a commit target (INSTALL_TARGET_COMMIT, a commit run
# of the ladder) proves install.sh --commit through the same FRESH path.
# An old INSTALL_VERSION override must not select a baseline.
if [ -n "${INSTALL_TARGET_COMMIT:-}" ]; then
    resolve_commit_install_target "$REPO_ROOT" 0-happy-install || exit 1
else
TARGET_TAGS=$(git -C "$REPO_ROOT" tag --points-at HEAD | grep -E '^v[0-9]+\.[0-9]+\.[0-9]+(-rc\.[0-9]+)?$' || true)
INSTALL_TARGET_TAG="${INSTALL_TARGET_TAG:-$(printf '%s\n' "$TARGET_TAGS" | select_release_baseline_from_tags v9999.99.999999)}"
_release_tag_parts "$INSTALL_TARGET_TAG" >/dev/null || {
    echo "ERROR: 0-happy-install needs a release-shaped INSTALL_TARGET_TAG at HEAD (or INSTALL_TARGET_COMMIT for a commit run)" >&2
    exit 1
}
TARGET_SHA=$(git -C "$REPO_ROOT" rev-parse "${INSTALL_TARGET_TAG}^{commit}")
if [ "$TARGET_SHA" != "$(git -C "$REPO_ROOT" rev-parse HEAD)" ]; then
    echo "ERROR: INSTALL_TARGET_TAG '$INSTALL_TARGET_TAG' does not point at HEAD" >&2
    exit 1
fi
fi
if [ -n "${INSTALL_VERSION:-}" ] && [ "$INSTALL_VERSION" != "$INSTALL_TARGET_TAG" ]; then
    echo "ERROR: 0-happy-install installs the candidate, not INSTALL_VERSION=$INSTALL_VERSION" >&2
    exit 1
fi
source "$LIB_DIR/vm-bootstrap.sh"
source "$LIB_DIR/assertions.sh"

trap 'rc=$?; cleanup_vm "$VM_NAME"; exit $rc' EXIT

echo "════════════════════════════════════════════════════════════════"
echo "  Scenario: 0-happy-install"
echo "  Release selected for clean install: $INSTALL_TARGET_TAG"
echo "════════════════════════════════════════════════════════════════"

# Phase 1: NSO first install with explicit answers, before any operator tuning.
echo "Phase 1: fresh NSO install with explicit questionnaire input"
# 1. Bootstrap VM
bootstrap_install_test_vm "$VM_NAME" "$INSTALL_TARGET_TAG"

# 2. Install (no wedge)
install_statbus_at_sha "$VM_NAME" "$TARGET_SHA" "$INSTALL_TARGET_TAG"

# STATBUS-429 AC4: the certificate arrived ONLY through the product inputs,
# so the installer's Certificate step must have done the whole job. Provenance
# is provable: the answer file on the box carries no TLS_CERT_FILE, while
# .env.config ends up with the container paths — only the step (the
# ./sb cert install code path) writes those.
INSTALL_CAPTURE="${HARNESS_ROOT:-$REPO_ROOT}/tmp/install-recovery-${VM_NAME}-install.log"
if VM_EXEC bash -c 'grep -q ^TLS_CERT_FILE= ~/install-input.env'; then
    echo 'FAIL: answer file carries TLS_CERT_FILE; the installer-input provenance proof is void' >&2
    exit 1
fi
grep -Eq '^\[[0-9]+/[0-9]+\] Certificate +DONE' "$INSTALL_CAPTURE" || { echo 'FAIL: the Certificate step did not run to completion' >&2; exit 1; }
# The terminal filter intentionally omits the step's file-placement details.
# Assert the installed state below, then prove CA-verified HTTPS with it.
TLS_CERT=$(VM_EXEC bash -c "cd ~/statbus && ./sb dotenv -f .env.config get TLS_CERT_FILE")
TLS_KEY=$(VM_EXEC bash -c "cd ~/statbus && ./sb dotenv -f .env.config get TLS_KEY_FILE")
[ "$TLS_CERT" = /data/custom-certs/domain.crt ] && [ "$TLS_KEY" = /data/custom-certs/domain.key ] || {
    echo "FAIL: .env.config has TLS_CERT_FILE=$TLS_CERT TLS_KEY_FILE=$TLS_KEY (expected the installer-written container paths)" >&2; exit 1; }
CERT_OWNER=$(VM_EXEC bash -c "stat -c '%U:%G' ~/statbus/caddy/data/custom-certs ~/statbus/caddy/data/custom-certs/domain.crt ~/statbus/caddy/data/custom-certs/domain.key | sort -u")
[ "$CERT_OWNER" = "statbus:statbus" ] || { echo "FAIL: custom-certs not placed as the install user: $CERT_OWNER" >&2; exit 1; }
echo '  ✓ fresh install born serving the supplied certificate through the product inputs (STATBUS-429 AC4)'
# assert_harness_https_passes below then proves CA-verified HTTPS against
# exactly that certificate.

# STATBUS-401: unattended configured-file creation still works, without the
# fixture password in terminal capture, installer log, or support output.
FIXTURE_PASSWORD=test-install-password-2026
if grep -qF "$FIXTURE_PASSWORD" "$INSTALL_CAPTURE" ||
    VM_EXEC bash -c 'cd ~/statbus && grep -F -q test-install-password-2026 tmp/install-last-run-output.txt maintenance/logs/*.log tmp/install-logs/*.log tmp/upgrade-logs/*.log 2>/dev/null'; then
    echo 'administrator password leaked to installation output or support log' >&2
    exit 1
fi

# 3. Assertions against the box, never inferred from installer exit status.
MODE=$(VM_EXEC bash -c "cd ~/statbus && ./sb dotenv -f .env.config get CADDY_DEPLOYMENT_MODE")
[ "$MODE" = standalone ] || { echo "unexpected installed mode: '$MODE' (expected standalone)" >&2; exit 1; }
# The daemon's loadConfig reads this generated key with the same dotenv parser.
# Require it explicitly: never accept the daemon's missing-key fallback.
CHANNEL=$(VM_EXEC bash -c "cd ~/statbus && ./sb dotenv -f .env get UPGRADE_CHANNEL")
[ "$CHANNEL" = stable ] || { echo "unexpected resolved channel: '$CHANNEL' (expected stable)" >&2; exit 1; }

BINARY_IDENTITY=$(VM_EXEC bash -c "cd ~/statbus && ./sb --version")
EXPECTED_BINARY="sb version $INSTALL_TARGET_TAG (commit ${TARGET_SHA:0:8})"
if [ "$BINARY_IDENTITY" != "$EXPECTED_BINARY" ]; then
    echo "✗ installed binary mismatch: expected='$EXPECTED_BINARY' actual='$BINARY_IDENTITY'" >&2
    exit 1
fi
echo "  ✓ installed binary: $BINARY_IDENTITY"

# Deliberately inspect the newest row, not a WHERE that could hide an install
# of the wrong candidate. Empty rows, query/SSH failures, and rollback all fail.
UPGRADE_IDENTITY=$(VM_EXEC bash -c "cd ~/statbus && ./sb psql -X -v ON_ERROR_STOP=1 -t -A -c \"SELECT commit_version, commit_sha, state FROM public.upgrade ORDER BY id DESC LIMIT 1;\"")
EXPECTED_UPGRADE="$INSTALL_TARGET_TAG|$TARGET_SHA|completed"
if [ "$UPGRADE_IDENTITY" != "$EXPECTED_UPGRADE" ]; then
    echo "✗ newest public.upgrade row mismatch: expected='$EXPECTED_UPGRADE' actual='$UPGRADE_IDENTITY'" >&2
    exit 1
fi
echo "  ✓ newest public.upgrade row: $UPGRADE_IDENTITY"

assert_health_passes "$VM_NAME"
assert_harness_https_passes "$VM_NAME"
assert_step9_completed "$VM_NAME"
assert_only_maintenance_folder
assert_step_upgrade_service_completed "$VM_NAME"
assert_systemd_active "$VM_NAME"
# STATBUS-392 AC5: the installed stack runs the published images (registry
# digests on every StatBus service image), never quietly built ones.
assert_service_images_pulled_from_registry "$VM_NAME"

echo "── green-box rerun is entirely quiet ──"
RERUN_LOG=$(mktemp)
if [ "${INSTALL_TARGET_KIND:-tag}" = commit ]; then
    VM_EXEC bash -c "export STATBUS_ENV_CONFIG=\"\$HOME/install-input.env\" STATBUS_USERS_FILE=/tmp/users.yml; bash /tmp/statbus-install.sh --commit '$TARGET_SHA' --non-interactive" >"$RERUN_LOG" 2>&1 || {
        cat "$RERUN_LOG" >&2
        exit 1
    }
    # install.sh --commit procures sb from the commit's image before handing
    # over to ./sb install; the quiet-rerun contract below is ./sb install's.
    awk 'found; /^Installed program: /{found=1}' "$RERUN_LOG" > "$RERUN_LOG.sb" && mv "$RERUN_LOG.sb" "$RERUN_LOG"
else
VM_EXEC bash -c "export STATBUS_ENV_CONFIG=\"\$HOME/install-input.env\" STATBUS_USERS_FILE=/tmp/users.yml STATBUS_INSTALL_VERSION='$INSTALL_TARGET_TAG'; bash /tmp/statbus-install.sh --non-interactive" >"$RERUN_LOG" 2>&1 || {
    cat "$RERUN_LOG" >&2
    exit 1
}
fi
# The step total is derived from the rerun's own output, never hardcoded:
# STATBUS-431 added the Directories step (17 → 18) and rc.05's run 36913891287
# failed here on the stale 17 pin while every step was OK. The invariants are
# the quiet-rerun contract, not the count: one consistent denominator, every
# index OK exactly once, Seed present, no RUNNING/DONE, no image pulls.
STEP_TOTALS=$(grep -Eo '^\[[0-9]+/[0-9]+\] .+ +OK$' "$RERUN_LOG" | sed -E 's|^\[[0-9]+/([0-9]+)\].*|\1|' | sort -u)
[ "$(printf '%s\n' "$STEP_TOTALS" | grep -c .)" -eq 1 ] || { cat "$RERUN_LOG" >&2; echo "green rerun reported inconsistent step totals: $STEP_TOTALS" >&2; exit 1; }
STEP_TOTAL="$STEP_TOTALS"
STEP_OK_COUNT=$(grep -Ec "^\[[0-9]+/$STEP_TOTAL\] .+ +OK$" "$RERUN_LOG" || true)
[ "$STEP_OK_COUNT" -eq "$STEP_TOTAL" ] || { cat "$RERUN_LOG" >&2; echo "green rerun reported $STEP_OK_COUNT/$STEP_TOTAL steps OK" >&2; exit 1; }
for step_index in $(seq 1 "$STEP_TOTAL"); do
    INDEX_COUNT=$(grep -Ec "^\\[$step_index/$STEP_TOTAL\\] .+ +OK$" "$RERUN_LOG" || true)
    [ "$INDEX_COUNT" -eq 1 ] || { cat "$RERUN_LOG" >&2; echo "green rerun reported step $step_index OK $INDEX_COUNT times" >&2; exit 1; }
done
grep -Eq "^\[[0-9]+/$STEP_TOTAL\] Seed +OK$" "$RERUN_LOG" || { cat "$RERUN_LOG" >&2; echo "green rerun did not report Seed OK" >&2; exit 1; }
! grep -Eqi '(^|[[:space:]])(pull|pulling|pulled)([[:space:]]|$)' "$RERUN_LOG" || { cat "$RERUN_LOG" >&2; echo "green rerun pulled images" >&2; exit 1; }
! grep -Eq "^\[[0-9]+/$STEP_TOTAL\].* +(RUNNING|DONE)$" "$RERUN_LOG" || { cat "$RERUN_LOG" >&2; echo "green rerun changed a step" >&2; exit 1; }
rm -f "$RERUN_LOG"

# Smoke owns the candidate checkpoint. Capture the proven installer state
# before the separate operator-tuning phase changes its configuration.
if [ "${HARNESS_LXD_CHECKPOINT:-0}" = 1 ]; then
    [ "${HARNESS_LXD_BACKEND:-0}" = 1 ] || { echo 'checkpoint requested without LXD backend' >&2; exit 2; }
    lxd_snapshot_installed "$INSTALL_TARGET_TAG" "$VM_NAME"
fi

# Phase 2 is deliberately separate and visible: the installed product owns its
# config now. Apply tuning as an operator would, then prove generated and live
# consumers picked it up. The helper never participates in first installation.
echo "Phase 2: operator edits, config generate, restart, effective-setting assertions"
VM_SCRIPT "$LIB_DIR/configure-smoke-instance.sh"
assert_health_passes "$VM_NAME"
assert_harness_https_passes "$VM_NAME"
assert_systemd_active "$VM_NAME"

# The scenario's LAST act, only after every assertion above has passed:
# promote the provisional checkpoint captured mid-scenario to the one forks
# and base-reuse will actually see. A red Phase 2 leaves only
# checkpoint-pending, which no fork accepts (STATBUS-425 M2', review §1a.2).
if [ "${HARNESS_LXD_CHECKPOINT:-0}" = 1 ]; then
    lxd_promote_checkpoint "$INSTALL_TARGET_TAG"
fi

echo ""
echo "PASS: 0-happy-install"
