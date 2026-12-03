#!/bin/bash
# Offline contract for the release-default scenario set. The default set is every
# scenario file without the HARNESS_SKIP_DEFAULT marker; a marked (on-demand)
# scenario runs only when named with its exact name. Named default scenarios must
# be in the default set (STATBUS-357 AC 4 / STATBUS-485: 0-https-only-egress
# rejoined after its first green real LXD run; xf3v06: the mwrsva recreate
# proofs 0-recreate-* joined so every release proves a recreate upgrade).
set -euo pipefail

ROOT=$(cd "$(dirname "$0")/../../.." && pwd)
RUNNER="$ROOT/test/install-recovery/run.sh"
DEFAULT=(
    0-https-only-egress
    0-recreate-same-sha
    0-recreate-upgrade
)

default_selected=$(bash "$RUNNER" --print-selected 2>/dev/null)
for file in "$ROOT"/test/install-recovery/scenarios/*.sh; do
    scenario=$(basename "$file" .sh)
    if grep -q "HARNESS_SKIP_DEFAULT" "$file"; then
        printf '%s\n' "$default_selected" | grep -Fxq "$scenario" && {
            echo "FAIL: on-demand $scenario is in the default install-recovery set" >&2
            exit 1
        }
        named=$(bash "$RUNNER" --print-selected "$scenario" 2>/dev/null)
        [ "$named" = "$scenario" ] || {
            echo "FAIL: on-demand $scenario is not selected by its exact name (got: $named)" >&2
            exit 1
        }
    else
        printf '%s\n' "$default_selected" | grep -Fxq "$scenario" || {
            echo "FAIL: $scenario is not in the default install-recovery set" >&2
            exit 1
        }
    fi
done

for scenario in "${DEFAULT[@]}"; do
    printf '%s\n' "$default_selected" | grep -Fxq "$scenario" || {
        echo "FAIL: $scenario is missing from the default install-recovery set" >&2
        exit 1
    }
done

echo "PASS: the default set is every scenario without HARNESS_SKIP_DEFAULT, including the named default scenarios; each on-demand scenario runs by its exact name"
