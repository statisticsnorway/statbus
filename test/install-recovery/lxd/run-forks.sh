#!/usr/bin/env bash
# STATBUS-417 manual parallel parity driver. --scenario slug may be repeated.
set -euo pipefail
ROOT=$(git -C "$(dirname "$0")" rev-parse --show-toplevel)
# TO is the candidate (an rc tag, or any commit with per-commit images); an
# optional --from pins every baseline scenario's starting ref (candidate-ref.sh).
source "$ROOT/test/install-recovery/lib/candidate-ref.sh"
candidate_ref_args "$@" || { echo 'usage: run-forks.sh [--from REF] <tag|commit> [--scenario slug ...]' >&2; exit 2; }
shift "$CANDIDATE_REF_SHIFT"
CANDIDATE_KIND=tag
if [ -z "$RUNNER_FROM" ] && [[ "$RUNNER_TO" =~ ^v[0-9]+\.[0-9]+\.[0-9]+-rc\.[0-9]+$ ]]; then
    # The release ladder's own run: unchanged.
    TAG=$RUNNER_TO
    export INSTALL_TARGET_TAG=$TAG
else
    candidate_ref_preflight "$ROOT" "$RUNNER_FROM" "$RUNNER_TO" || exit 2
    [ "$CANDIDATE_TO_KIND" = commit ] || [[ "$RUNNER_TO" =~ -rc\.[0-9]+$ ]] || { echo "REFUSE: the fault fleet's tag candidate must be an rc tag, got $RUNNER_TO" >&2; exit 2; }
    TAG=$CANDIDATE_TO_LABEL CANDIDATE_KIND=$CANDIDATE_TO_KIND
    export HARNESS_FROM_REF=$CANDIDATE_FROM_LABEL
    if [ "$CANDIDATE_KIND" = commit ]; then export INSTALL_TARGET_COMMIT=$CANDIDATE_TO_SHA; else export INSTALL_TARGET_TAG=$TAG; fi
fi
export LXD_CANDIDATE=$TAG
source "$ROOT/test/install-recovery/lib/lxd-backend.sh"
source "$ROOT/test/install-recovery/lxd/verdict.sh"
source "$ROOT/test/install-recovery/lxd/fleet-status.sh"
source "$ROOT/ops/lxd-fleet/marker.sh"
source "$ROOT/ops/lxd-fleet/admission.sh"
# The caller (lxd-fleet.yaml driver step) holds this candidate-scoped marker.
# Each fork claims a shared host slot under it, so faults and arcs together stay
# within LXD_HOST_SLOTS guests. Unset (local manual runs) = no host admission.
LXD_MARKER_ID=${LXD_MARKER_ID:-}
PINNED_ROOT="${JCODE_SCRATCH_DIR:?JCODE_SCRATCH_DIR required}/lxd-s2-pinned-${TAG//[^a-zA-Z0-9-]/-}"
if [ ! -d "$PINNED_ROOT/.git" ] && [ ! -f "$PINNED_ROOT/.git" ]; then
    git -C "$ROOT" worktree add --detach "$PINNED_ROOT" "$TAG"
fi
[ "$(git -C "$PINNED_ROOT" rev-parse HEAD)" = "$(git -C "$ROOT" rev-parse "$TAG^{commit}")" ] || {
    echo 'REFUSE: pinned worktree HEAD is not candidate tag' >&2; exit 2;
}
RUN_DIR="$PINNED_ROOT/tmp/lxd-stage2-${TAG}-$(date -u +%Y%m%dT%H%M%S)"
SHADOW_ROOT="$RUN_DIR/shadow"
mkdir -p "$SHADOW_ROOT/test/install-recovery/lib" "$SHADOW_ROOT/test/install-recovery/scenarios"
printf 'scenario\tvm_verdict\tvm_wall_s\tlxd_verdict\tlxd_wall_s\tlxd_rc\tcheckpoint\n' > "$RUN_DIR/comparison.tsv"
phase=setup
finalize() {
    local rc=$? slug
    trap - EXIT
    for slug in "${scenarios[@]+"${scenarios[@]}"}"; do
        [ -f "$RUN_DIR/$slug.row" ] || continue
        cat "$RUN_DIR/$slug.row" >> "$RUN_DIR/comparison.tsv"
    done
    if [ "$rc" -ne 0 ]; then
        printf '%s\t\t\tPHASE_FAILED\t\t%s\t\n' "$phase" "$rc" >> "$RUN_DIR/comparison.tsv"
        # Preserve a specific failure diagnostic written before exiting.
        [ -f "$RUN_DIR/fleet-status.txt" ] || printf 'STATUS=FAILED\nPHASE=%s\nDETAIL=exit %s\n' "$phase" "$rc" > "$RUN_DIR/fleet-status.txt"
    fi
    if [ -n "${LXD_FLEET_ARTIFACT_DIR:-}" ]; then
        mkdir -p "$LXD_FLEET_ARTIFACT_DIR"
        cp "$RUN_DIR/comparison.tsv" "$LXD_FLEET_ARTIFACT_DIR/"
        find "$RUN_DIR" -maxdepth 1 -name '*.log' -exec cp {} "$LXD_FLEET_ARTIFACT_DIR/" \;
        [ ! -f "$RUN_DIR/fleet-status.txt" ] || cp "$RUN_DIR/fleet-status.txt" "$LXD_FLEET_ARTIFACT_DIR/"
    fi
}
scenarios=()
trap finalize EXIT
if [ -n "${LXD_FLEET_ARTIFACT_DIR:-}" ]; then
    mkdir -p "$LXD_FLEET_ARTIFACT_DIR"
    echo "$RUN_DIR" > "$LXD_FLEET_ARTIFACT_DIR/run-dir.txt"
fi
# The remote tag lookup is deliberately repeated at each batch boundary, not
# read from the checkout made when this workflow started.
fresh_fork_batch() {
    local tags newest
    # A newer RC supersedes an RC; nothing supersedes a commit run.
    [ "$CANDIDATE_KIND" = tag ] || return 0
    if ! tags=$(git -C "$ROOT" ls-remote --tags --refs origin 'v*-rc.*'); then
        echo '::warning title=RC freshness unknown::remote lookup failed; proceeding' >&2
        return 0
    fi
    newest=$(printf '%s\n' "$tags" | awk '$2 ~ /^refs\/tags\/v[0-9]+\.[0-9]+\.[0-9]+-rc\.[0-9]+$/ {sub(/^refs\/tags\//, "", $2); print $2}' | LC_ALL=C sort -V | tail -n 1)
    if [ -n "$newest" ] && [ "$newest" != "$TAG" ] &&
       [ "$(printf '%s\n%s\n' "$TAG" "$newest" | LC_ALL=C sort -V | tail -n 1)" = "$newest" ]; then
        echo "SUPERSEDED by $newest before next fork batch" >&2
        printf 'STATUS=SUPERSEDED\nDETAIL=newer tag %s\n' "$newest" > "$RUN_DIR/fleet-status.txt"
        return 1
    fi
    return 0
}
# The scenarios derive REPO_ROOT via ../../.. from their own directory. Mirror
# the candidate's top-level tree at the shadow root so install.sh and every
# other repo-relative asset resolve to the tagged tree, not pinned/tmp/.
for entry in "$PINNED_ROOT"/*; do
    [ "${entry##*/}" = test ] && continue
    ln -s "$entry" "$SHADOW_ROOT/${entry##*/}"
done
for entry in "$PINNED_ROOT"/test/*; do
    [ "${entry##*/}" = install-recovery ] && continue
    ln -s "$entry" "$SHADOW_ROOT/test/${entry##*/}"
done
for entry in "$PINNED_ROOT"/test/install-recovery/*; do
    case "${entry##*/}" in lib|scenarios) continue ;; esac
    ln -s "$entry" "$SHADOW_ROOT/test/install-recovery/${entry##*/}"
done
# A shadow bootstrap selects the backend without modifying original scenario assertions.
for lib in "$PINNED_ROOT"/test/install-recovery/lib/*; do
    [ "${lib##*/}" = vm-bootstrap.sh ] && continue
    ln -s "$lib" "$SHADOW_ROOT/test/install-recovery/lib/${lib##*/}"
done
ln -s "$ROOT/test/install-recovery/lib/lxd-backend.sh" "$SHADOW_ROOT/test/install-recovery/lib/vm-bootstrap.sh"
for scenario in "$PINNED_ROOT"/test/install-recovery/scenarios/*.sh; do
    ln -s "$scenario" "$SHADOW_ROOT/test/install-recovery/scenarios/${scenario##*/}"
done
scenarios=()
if [ "$#" -eq 0 ]; then
    for script in "$PINNED_ROOT"/test/install-recovery/scenarios/*.sh; do
        slug=${script##*/}; slug=${slug%.sh}
        case "$slug" in 0-happy-*) continue ;; esac
        # Same file-content marker as run.sh's default/full discovery. Explicit
        # --scenario still selects on-demand cases.
        if grep -q HARNESS_SKIP_DEFAULT "$script"; then continue; fi
        scenarios+=("$slug")
    done
else
    while [ "$#" -gt 0 ]; do
        [ "$1" = --scenario ] && [ "$#" -ge 2 ] || { echo 'Expected --scenario slug' >&2; exit 2; }
        scenarios+=("$2"); shift 2
    done
fi
# The default domain is candidate-pinned. Never accept a successful fleet
# result without at least one selected fault, even if the catalogue changes.
phase=selection
if [ "${#scenarios[@]}" -eq 0 ]; then
    echo 'FAILED: no default fault scenarios selected at candidate tag' >&2
    printf 'STATUS=FAILED\nPHASE=selection\nDETAIL=no default fault scenarios selected at candidate tag\n' > "$RUN_DIR/fleet-status.txt"
    exit 1
fi
# A slug owns one container, log and row per invocation.
# Portable duplicate check: macOS ships bash 3.2 (no associative arrays) and
# this driver runs from developer machines as well as CI.
dup=$(printf '%s\n' "${scenarios[@]}" | sort | uniq -d)
[ -z "$dup" ] || { echo "Duplicate scenario slug: $dup" >&2; exit 2; }
# Build each distinct checkpoint only on demand, serially. Never race two builders.
checkpoints=()
phase=prune-superseded-bases
if ! fresh_fork_batch; then exit 0; fi
_lxd_prune_other_bases "$TAG" >"$RUN_DIR/prune-bases.log" 2>&1 || {
    echo "BASE PRUNE FAILED; see $RUN_DIR/prune-bases.log" >&2; exit 1;
}
phase=pool-floor
_lxd_require_pool_floor 2>&1 | tee "$RUN_DIR/pool-floor.log" >&2
[ "${PIPESTATUS[0]}" -eq 0 ] || {
    printf 'STATUS=FAILED\nPHASE=pool-floor\nDETAIL=%s\n' "$(tail -1 "$RUN_DIR/pool-floor.log")" > "$RUN_DIR/fleet-status.txt"
    exit 1
}
for slug in "${scenarios[@]}"; do
    phase="checkpoint-$slug"
    if ! fresh_fork_batch; then
        exit 0
    fi
    checkpoint=$(lxd_checkpoint_for_scenario "$slug")
    found=0
    for existing in ${checkpoints[@]+"${checkpoints[@]}"}; do
        [ "$existing" = "$checkpoint" ] && found=1
    done
    if [ "$found" -eq 0 ]; then
        checkpoints+=("$checkpoint")
        lxd_base_for_candidate "$TAG" "$checkpoint" >"$RUN_DIR/base-$checkpoint.log" 2>&1 || {
            echo "BASE FAILED: $checkpoint; see $RUN_DIR/base-$checkpoint.log" >&2; exit 1;
        }
    fi
done
MAX_PARALLEL=${LXD_PARALLEL:-6}
[[ "$MAX_PARALLEL" =~ ^[1-8]$ ]] || { echo 'LXD_PARALLEL must be 1..8' >&2; exit 2; }
# macOS Bash parses the first UTF-8 byte following an unbraced expansion as
# part of the variable name in the scenario's status=$STATUS_1→$STATUS_2
# diagnostic. Linux's C.UTF-8 does not. Use bytewise C for scenario shells on
# macOS, leaving the pinned scenarios and their assertions untouched.
scenario_locale=${LC_ALL:-C}
if [ "$(uname -s)" = Darwin ]; then scenario_locale=C; fi
pids=()
for slug in "${scenarios[@]}"; do
    phase="fork-$slug"
    if ! fresh_fork_batch; then break; fi
    checkpoint=$(lxd_checkpoint_for_scenario "$slug")
    (
        started=$(date +%s)
        name="${LXD_FORK_PREFIX:-s2}-${TAG//[^a-zA-Z0-9-]/-}-$slug"
        # Only our own prefixed instance, reset before every invocation.
        if _lxd_host lxc info "$name" >/dev/null 2>&1; then _lxd_host lxc delete "$name" --force; fi
        rc=0
        slot=
        : > "$RUN_DIR/$slug.log"
        if [ -n "$LXD_MARKER_ID" ]; then
            lxd_slot_acquire "$LXD_HOST" "$LXD_MARKER_ID" "${FORK_SLOT_WAIT_S:-2700}" && slot=$LXD_SLOT || rc=1
        fi
        # Pool free space as this fork starts its install: concurrent forks
        # share the pool, so the start-of-run floor check cannot speak for
        # later forks (4qk13k).
        [ "$rc" -ne 0 ] || printf 'POOL_FREE_GIB=%s pool=%s\n' "$(_lxd_pool_free_gib)" "$LXD_POOL" >"$RUN_DIR/$slug.log"
        [ "$rc" -ne 0 ] || LC_ALL="$scenario_locale" LXD_CANDIDATE="$TAG" LXD_LOG_DIR="$RUN_DIR" bash "$SHADOW_ROOT/test/install-recovery/scenarios/$slug.sh" "statbus-recovery-$slug" >>"$RUN_DIR/$slug.log" 2>&1 || rc=$?
        [ -z "$slot" ] || lxd_slot_release "$LXD_HOST" "$slot" "$LXD_MARKER_ID"
        verdict=$(lxd_scenario_verdict "$RUN_DIR/$slug.log" "$rc")
        printf '%s\t\t\t%s\t%s\t%s\t%s\n' "$slug" "$verdict" "$(( $(date +%s) - started ))" "$rc" "$checkpoint" > "$RUN_DIR/$slug.row"
    ) &
    pids+=("$!")
    if [ "${#pids[@]}" -ge "$MAX_PARALLEL" ]; then
        wait "${pids[0]}" || true
        pids=("${pids[@]:1}")
    fi
done
for pid in ${pids[@]+"${pids[@]}"}; do wait "$pid" || true; done
phase=verdict
echo "Logs and parity template: $RUN_DIR"
fleet_status_read "$RUN_DIR/fleet-status.txt"
[ "$FLEET_STATUS" != SUPERSEDED ] || exit 0
for slug in "${scenarios[@]}"; do
    [ -f "$RUN_DIR/$slug.row" ] || { echo "Missing result: $slug" >&2; exit 1; }
    awk -F '\t' '$4 != "PASS" {exit 1}' "$RUN_DIR/$slug.row" || exit 1
done
printf 'STATUS=PASSED\n' > "$RUN_DIR/fleet-status.txt"
