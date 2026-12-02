#!/usr/bin/env bash
# STATBUS-389 B3: only the public-DNS recommendation is in scope here.
# A private-certificate selection and working HTTPS are owned by STATBUS-399,
# and this scenario intentionally does not claim those later criteria pass.
set -euo pipefail
VM_NAME="${1:-statbus-recovery-4-install-standalone-no-public-dns}"
HARNESS_DEPLOYMENT_MODE=standalone
HARNESS_SITE_DOMAIN=statbus-no-public-dns.invalid
# This scenario tests the automatic-certificate path, not the harness CA.
# Declare that here so the LXD backend cannot silently supply a certificate
# for statbus-test.local and turn the non-fatal ACME probe into a name mismatch.
HARNESS_NO_CUSTOM_CERT=1
LIB_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/lib"
REPO_ROOT="$(cd "$LIB_DIR/../../.." && pwd)"
source "$LIB_DIR/release-baseline.sh"
source "$LIB_DIR/candidate-ref.sh"
# A commit run of the ladder names its target by INSTALL_TARGET_COMMIT; the
# target's label (INSTALL_TARGET_TAG) is then the commit's 8-hex version.
if [ -n "${INSTALL_TARGET_COMMIT:-}" ]; then
    resolve_commit_install_target "$REPO_ROOT" 4-install-standalone-no-public-dns || exit 1
else
TARGET_TAGS=$(git -C "$REPO_ROOT" tag --points-at HEAD | grep -E '^v[0-9]+\.[0-9]+\.[0-9]+(-rc\.[0-9]+)?$' || true)
INSTALL_TARGET_TAG="${INSTALL_TARGET_TAG:-$(printf '%s\n' "$TARGET_TAGS" | select_release_baseline_from_tags v9999.99.999999)}"
_release_tag_parts "$INSTALL_TARGET_TAG" >/dev/null
TARGET_SHA=$(git -C "$REPO_ROOT" rev-parse "${INSTALL_TARGET_TAG}^{commit}")
[ "$TARGET_SHA" = "$(git -C "$REPO_ROOT" rev-parse HEAD)" ] || { echo 'candidate tag must point at HEAD' >&2; exit 1; }
fi
source "$LIB_DIR/vm-bootstrap.sh"
trap 'rc=$?; cleanup_vm "$VM_NAME"; exit $rc' EXIT
bootstrap_install_test_vm "$VM_NAME" "$INSTALL_TARGET_TAG"
INSTALL_LOG=$(mktemp)
install_statbus_at_sha "$VM_NAME" "$TARGET_SHA" "$INSTALL_TARGET_TAG" >"$INSTALL_LOG" 2>&1 || true
# Public DNS must be queried rather than silently accepting the local hosts file.
grep -Eqi 'not confirmed in public DNS|no public DNS|absent from public DNS' "$INSTALL_LOG" || { cat "$INSTALL_LOG" >&2; echo 'missing public DNS assessment' >&2; exit 1; }
grep -Eqi 'automatic public certificate cannot be promised' "$INSTALL_LOG" || { cat "$INSTALL_LOG" >&2; echo 'missing certificate recommendation' >&2; exit 1; }
! grep -Eqi 'automatic public certificate.*(will|can) (be |now )?issued' "$INSTALL_LOG" || { cat "$INSTALL_LOG" >&2; exit 1; }
# STATBUS-394 AC5: the automatic certificate is issued from outside after
# install, so with no public DNS the install still completes, but in place of
# a plain success it says plainly that HTTPS is not working yet, and why.
grep -Fq 'Installation complete!' "$INSTALL_LOG" || { cat "$INSTALL_LOG" >&2; echo 'install must complete on the automatic-certificate path' >&2; exit 1; }
grep -F 'HTTPS is not working yet: https://statbus-no-public-dns.invalid ' "$INSTALL_LOG" || { cat "$INSTALL_LOG" >&2; echo 'missing the honest HTTPS is not working yet line with the reason' >&2; exit 1; }
rm -f "$INSTALL_LOG"
echo 'PASS: public DNS absence identified, automatic certificate not promised; install completed with "HTTPS is not working yet"; private-certificate HTTPS requires STATBUS-399'
