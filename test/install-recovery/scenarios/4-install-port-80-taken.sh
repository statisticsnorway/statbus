#!/usr/bin/env bash
# STATBUS-385: Apache owns port 80 before the candidate's first install.
# Requires a tagged candidate. The harness provisions a certificate for its
# default statbus-test.local domain before the installation begins.
set -euo pipefail
VM_NAME="${1:-statbus-recovery-4-install-port-80-taken}"
HARNESS_DEPLOYMENT_MODE=standalone
HARNESS_INSTALL_PRERELEASE_CHANNEL=1
LIB_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/lib"
REPO_ROOT="$(cd "$LIB_DIR/../../.." && pwd)"
source "$LIB_DIR/release-baseline.sh"
source "$LIB_DIR/candidate-ref.sh"
# A commit run of the ladder names its target by INSTALL_TARGET_COMMIT; the
# target's label (INSTALL_TARGET_TAG) is then the commit's 8-hex version.
if [ -n "${INSTALL_TARGET_COMMIT:-}" ]; then
    resolve_commit_install_target "$REPO_ROOT" 4-install-port-80-taken || exit 1
    # A commit has no channel; the operator's command names it by --commit.
    HARNESS_INSTALL_PRERELEASE_CHANNEL=0
    EXPECTED_SELECT="--commit $TARGET_SHA --non-interactive"
else
TARGET_TAGS=$(git -C "$REPO_ROOT" tag --points-at HEAD | grep -E '^v[0-9]+\.[0-9]+\.[0-9]+(-rc\.[0-9]+)?$' || true)
INSTALL_TARGET_TAG="${INSTALL_TARGET_TAG:-$(printf '%s\n' "$TARGET_TAGS" | select_release_baseline_from_tags v9999.99.999999)}"
_release_tag_parts "$INSTALL_TARGET_TAG" >/dev/null
TARGET_SHA=$(git -C "$REPO_ROOT" rev-parse "${INSTALL_TARGET_TAG}^{commit}")
[ "$TARGET_SHA" = "$(git -C "$REPO_ROOT" rev-parse HEAD)" ] || { echo 'candidate tag must point at HEAD' >&2; exit 1; }
EXPECTED_SELECT='--channel prerelease --non-interactive'
fi
source "$LIB_DIR/vm-bootstrap.sh"
source "$LIB_DIR/assertions.sh"
trap 'rc=$?; cleanup_vm "$VM_NAME"; exit $rc' EXIT
bootstrap_install_test_vm "$VM_NAME" "$INSTALL_TARGET_TAG"
VM_ROOT_EXEC bash -c 'DEBIAN_FRONTEND=noninteractive apt-get install -y apache2 >/dev/null && systemctl enable --now apache2'
# No sudoers fixture: without sudo the installer may see the listener on port
# 80 but not its process name; the refusal then names the port and "another
# program". The scenario asserts the outcome, not a prescribed command.
VM_ROOT_EXEC bash -c 'ss -ltn "( sport = :80 )" | grep -q LISTEN'
FIRST_LOG=$(mktemp)
if install_statbus_at_sha "$VM_NAME" "$TARGET_SHA" "$INSTALL_TARGET_TAG" >"$FIRST_LOG" 2>&1; then
    cat "$FIRST_LOG" >&2
    echo 'port-80 conflict unexpectedly passed' >&2
    exit 1
fi
if ! REFUSAL_LINE=$(grep -E '^Port 80 is in use by ' "$FIRST_LOG" | tail -1); then
    cat "$FIRST_LOG" >&2
    exit 1
fi
[ -n "$REFUSAL_LINE" ] || { cat "$FIRST_LOG" >&2; exit 1; }
echo "operator saw: $REFUSAL_LINE"
grep -qi 'answers are saved' "$FIRST_LOG" || { cat "$FIRST_LOG" >&2; exit 1; }
[ "$(VM_EXEC bash -c 'cd ~/statbus && docker compose ps -q | wc -l' | tr -d ' ')" = 0 ] || { echo 'StatBus services started before port preflight' >&2; exit 1; }
VM_ROOT_EXEC systemctl disable --now apache2
# Paste the exact command emitted in the refusal, including channel and answer paths.
RERUN_COMMAND=$(printf '%s\n' "$REFUSAL_LINE" | sed 's/^.*Then run the same install command again: //')
echo "rerun command: $RERUN_COMMAND"
[[ "$RERUN_COMMAND" == *'curl -fsSL https://statbus.org/install.sh | env '* && "$RERUN_COMMAND" == *'STATBUS_ENV_CONFIG='* && "$RERUN_COMMAND" == *'STATBUS_USERS_FILE='* && "$RERUN_COMMAND" == *"bash -s -- $EXPECTED_SELECT"* ]] || { cat "$FIRST_LOG" >&2; exit 1; }
VM_EXEC bash -c "cd ~ && $RERUN_COMMAND"
if [ "${INSTALL_TARGET_KIND:-tag}" = commit ]; then
    VM_EXEC bash -c "cd ~/statbus && test \"\$(git rev-parse HEAD)\" = '$TARGET_SHA'"
else
VM_EXEC bash -c "cd ~/statbus && test \"\$(git describe --tags --exact-match HEAD)\" = '$INSTALL_TARGET_TAG'"
fi
assert_health_passes "$VM_NAME"
rm -f "$FIRST_LOG"
echo 'PASS: Apache port conflict refused before service start and saved-answer rerun is healthy'
