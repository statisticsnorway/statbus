#!/usr/bin/env bash
# 1pmypn: a rerun of failed Upgrade Arc Harness jobs (gh run rerun --failed)
# cannot work, because the first attempt's Teardown job deleted the run's
# test/upgrade-arc-*-<run_id> fixture refs and a rerun does not run Construct
# again. The run-arc job's guard step refuses attempt 2+ before any paid step
# and names the single-scenario dispatch that does work.
#
# Runs the REAL step: its run script and env names are read from
# .github/workflows/upgrade-arc-harness.yaml, the env values are supplied here
# as GitHub would. Offline, no box.
set -uo pipefail
ROOT=$(cd "$(dirname "$0")/../../.." && pwd)
WORKFLOW="$ROOT/.github/workflows/upgrade-arc-harness.yaml"
STEP_NAME='Refuse a rerun of failed arc jobs'
TMP=$(mktemp -d "${TMPDIR:-/tmp}/arc-rerun-refused.XXXXXX")
trap 'rm -rf "$TMP"' EXIT
fails=0
fail() { echo "FAIL: $*" >&2; fails=$((fails + 1)); }

# The guard is the run-arc job's step right after Checkout and the freshness
# guard (STATBUS-416 keeps that one first), so it stops a rerun before the box
# key, fixture fetch or slot wait.
python3 - "$WORKFLOW" "$STEP_NAME" "$TMP" <<'PY' || { echo "FAIL: run-arc has no usable '$STEP_NAME' step" >&2; exit 1; }
import sys, yaml
path, name, out = sys.argv[1:4]
steps = yaml.safe_load(open(path))["jobs"]["run-arc"]["steps"]
names = [s.get("name") for s in steps]
if name not in names:
    sys.exit(f"no step named {name!r}; steps: {names}")
idx = names.index(name)
if names[:idx] != ["Checkout", "Stop superseded candidate before scenario VM boot"]:
    sys.exit(f"{name!r} is step {idx}, after {names[:idx]}; it must follow Checkout and the freshness guard directly")
step = steps[idx]
open(f"{out}/run.sh", "w").write(step["run"])
open(f"{out}/env", "w").write("\n".join(sorted(step.get("env", {}))) + "\n")
PY

expected_env=$'ARC_BASE_SHA\nARC_FROM\nARC_REF\nARC_SCENARIO\nARC_TO\nRUN_ATTEMPT'
[ "$(cat "$TMP/env")" = "$expected_env" ] || fail "step env is $(tr '\n' ' ' < "$TMP/env"), want $(echo "$expected_env" | tr '\n' ' ')"

# run_step ATTEMPT [VAR=value ...]: the step's script under bash -e, as Actions runs it.
run_step() {
    local attempt=$1; shift
    env -i PATH="$PATH" HOME="$HOME" RUN_ATTEMPT="$attempt" ARC_SCENARIO=postswap-converged-selfheal \
        ARC_REF=feat/k8s-prototype ARC_FROM= ARC_TO= ARC_BASE_SHA= "$@" \
        bash -e "$TMP/run.sh" > "$TMP/out" 2>&1
}

if run_step 1; then
    [ ! -s "$TMP/out" ] || fail "first attempt printed: $(cat "$TMP/out")"
else
    fail "first attempt refused: $(cat "$TMP/out")"
fi

if run_step 2; then
    fail "second attempt was not refused: $(cat "$TMP/out")"
else
    want="gh workflow run upgrade-arc-harness.yaml --ref feat/k8s-prototype -f scenarios=postswap-converged-selfheal"
    grep -Fxq "  $want" "$TMP/out" || fail "refusal lacks the dispatch line '$want': $(cat "$TMP/out")"
    grep -q '^::error title=Rerun of failed arc jobs::' "$TMP/out" || fail "refusal is not an Actions error annotation: $(cat "$TMP/out")"
fi

# A commit-pair (ladder) run carries its FROM/TO and base inputs into the dispatch.
if run_step 3 ARC_FROM=v2026.12.2-rc.05 ARC_TO=c7323e007 ARC_BASE_SHA=0123abcd; then
    fail "third attempt was not refused"
else
    want="gh workflow run upgrade-arc-harness.yaml --ref feat/k8s-prototype -f scenarios=postswap-converged-selfheal -f from=v2026.12.2-rc.05 -f to=c7323e007 -f base_sha=0123abcd"
    grep -Fxq "  $want" "$TMP/out" || fail "ladder refusal lacks '$want': $(cat "$TMP/out")"
fi

[ "$fails" -eq 0 ] || { echo "arc-rerun-refused tests: $fails FAIL" >&2; exit 1; }
echo "arc-rerun-refused tests: PASS"
