#!/usr/bin/env bash
# STATBUS-425 M4: smallest shared-host admission model for concurrent consumers
# (smoke, fault forks, arc forks) of ONE LXD fleet box. Sourced after marker.sh.
#
#   * lxd_marker_id TAG JOB   candidate-scoped marker id "<safe-tag>.<run>-<job>-<pid>"
#   * lxd_slot_acquire/release  bounded host capacity: at most LXD_HOST_SLOTS
#                              guests (forks) run at once, across ALL jobs
#   * fleet-busy.sh (remote)   "is anything OLDER/foreign still on the box?"
#                              (replaces drain-to-zero in lxd-fleet.yaml)
#   * fleet-sweep.sh (remote)  stale-marker and orphan-fork sweep (reap.sh)
#
# Ownership rule (orphan/stale safe): every slot records the marker id of its
# owner. A slot whose owner marker no longer exists in /root/fleet-active (the
# job released it, or the sweep removed it as stale) is reclaimable by the next
# acquirer. A marker older than LXD_STALE_S is stale (nothing legitimate runs
# that long: arc job 120 min, fault workflow 180 min).
LXD_HOST_SLOTS=${LXD_HOST_SLOTS:-8}
# Pool room is part of capacity: a slot is granted only while the shared pool
# holds the install floor plus a growth margin per guest (pool.sh, pr4hvr).
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/pool.sh"
LXD_STALE_S=${LXD_STALE_S:-14400}

lxd_marker_id() {
    local job=$2 safe=${1//[^a-zA-Z0-9-]/-}
    [[ "$job" =~ ^[a-zA-Z0-9-]+$ ]] || { echo "Invalid marker job: $job" >&2; return 2; }
    printf '%s.%s-%s-%s' "$safe" "${GITHUB_RUN_ID:-manual}" "$job" "$$"
}

# lxd_marker_acquire with a bounded retry: two ramps/hardening passes can hold
# the refusal files for a short while when faults and arcs start together.
lxd_marker_acquire_wait() {
    local host=$1 id=$2 budget=${3:-600} waited=0
    while ! lxd_marker_acquire "$host" "$id"; do
        [ "$waited" -lt "$budget" ] || { echo "marker $id not acquired within ${budget}s" >&2; return 1; }
        sleep 5; waited=$((waited + 5))
    done
}

# Remote slot claim. Prints the slot number on success, exit 1 when full.
# Runs under the host flock so check-then-claim is atomic across jobs.
_lxd_slot_claim_script='
set -euo pipefail
max=$1; owner=$2; dir=${FLEET_SLOT_DIR:-/root/fleet-slots}; act=${FLEET_ACTIVE_DIR:-/root/fleet-active}
mkdir -p "$dir"
[ -e "$act/$owner" ] || { echo "REFUSE: owner marker $owner not held" >&2; exit 2; }
pool=$3; floor=$4; margin=$5
n=1; free_slot=; held=0
while [ "$n" -le "$max" ]; do
    cur=$(cat "$dir/$n" 2>/dev/null || true)
    if [ -z "$cur" ] || [ ! -e "$act/$cur" ]; then
        [ -n "$free_slot" ] || free_slot=$n
    else
        held=$((held + 1))
    fi
    n=$((n + 1))
done
[ -n "$free_slot" ] || exit 1
# Pool room for this guest and every guest already holding a slot: exit 3
# (wait) names the free GiB; an unreadable pool refuses (exit 2).
free=$(${LXD_POOL_INFO_CMD:-lxc storage info "$pool" --bytes} | _lxd_pool_free_bytes) || {
    echo "REFUSE: could not read free space of LXD pool $pool" >&2; exit 2; }
need=$((floor + margin * (held + 1)))
if [ "$free" -lt "$need" ]; then
    gib=$((1024 * 1024 * 1024))
    echo "POOL WAIT: LXD pool $pool has $((free / gib)) GiB free; a new guest needs $((need / gib)) GiB (install floor $((floor / gib)) GiB + $((margin / gib)) GiB for each of $((held + 1)) guests)" >&2
    exit 3
fi
printf "%s" "$owner" > "$dir/$free_slot"
echo "$free_slot"
'
_lxd_slot_release_script='
set -euo pipefail
dir=${FLEET_SLOT_DIR:-/root/fleet-slots}
[ "$(cat "$dir/$1" 2>/dev/null || true)" = "$2" ] && rm -f "$dir/$1" || true
'
# lxd_slot_acquire HOST MARKER_ID [BUDGET_S]  -> sets LXD_SLOT
lxd_slot_acquire() {
    local host=$1 owner=$2 budget=${3:-2700} waited=0 out rc why last= errf script
    [[ "$owner" =~ ^[a-zA-Z0-9._-]+$ ]] || return 2
    # The remote claim carries the pool parser with it, quoted for the remote shell.
    script=$(printf '%q' "$(declare -f _lxd_pool_free_bytes)
$_lxd_slot_claim_script")
    errf=$(mktemp)
    while :; do
        rc=0
        out=$(_lxd_marker_ssh -o BatchMode=yes -o StrictHostKeyChecking=accept-new "$host" \
            "flock /root/fleet-run.lock bash -c $script _ '$LXD_HOST_SLOTS' '$owner' '$LXD_POOL' '$LXD_INSTALL_FLOOR_BYTES' '$LXD_POOL_GUEST_MARGIN_BYTES'" 2>"$errf") || rc=$?
        if [ "$rc" -eq 0 ] && [[ "$out" =~ ^[0-9]+$ ]]; then rm -f "$errf"; LXD_SLOT=$out; export LXD_SLOT; return 0; fi
        case "$rc" in
            1) why="no host slot (LXD_HOST_SLOTS=$LXD_HOST_SLOTS)" ;;
            3) why=$(cat "$errf"); [ "$why" = "$last" ] || echo "$why" >&2; last=$why ;;
            *) echo "slot claim failed rc=$rc: $out $(cat "$errf")" >&2; rm -f "$errf"; return 1 ;;
        esac
        [ "$waited" -lt "$budget" ] || { echo "no slot within ${budget}s: $why" >&2; rm -f "$errf"; return 1; }
        sleep 15; waited=$((waited + 15))
    done
}
lxd_slot_release() {
    local host=$1 slot=$2 owner=$3
    [[ "$slot" =~ ^[0-9]+$ && "$owner" =~ ^[a-zA-Z0-9._-]+$ ]] || return 0
    _lxd_marker_ssh -o BatchMode=yes -o StrictHostKeyChecking=accept-new "$host" \
        "bash -c '$_lxd_slot_release_script' _ '$slot' '$owner'" || true
}

# Release EVERY slot owned by OWNER (the job's marker id), for a caller that
# never learned its slot number (a cleanup step after a killed job).
_lxd_slot_release_owned_script='
set -euo pipefail
dir=${FLEET_SLOT_DIR:-/root/fleet-slots}
for f in "$dir"/*; do
    [ -e "$f" ] || continue
    [ "$(cat "$f" 2>/dev/null || true)" = "$1" ] && rm -f "$f" || true
done
'
lxd_slot_release_owned() {
    local host=$1 owner=$2
    [[ "$owner" =~ ^[a-zA-Z0-9._-]+$ ]] || return 2
    _lxd_marker_ssh -o BatchMode=yes -o StrictHostKeyChecking=accept-new "$host" \
        "flock /root/fleet-run.lock bash -c '$_lxd_slot_release_owned_script' _ '$owner'"
}
