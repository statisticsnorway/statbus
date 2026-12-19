#!/usr/bin/env bash
# Offline contract for ops/lxd-fleet/{admission,fleet-busy,fleet-sweep}.sh
# (STATBUS-425 M4). Runs the REAL scripts against a tmpdir host stand-in.
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/../../.." && pwd)
TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT
export FLEET_ACTIVE_DIR=$TMP/active FLEET_SLOT_DIR=$TMP/slots FLEET_HARDENING=$TMP/hardening
mkdir -p "$FLEET_ACTIVE_DIR"
source "$ROOT/ops/lxd-fleet/marker.sh"
source "$ROOT/ops/lxd-fleet/admission.sh"
flock() { shift 1; "$@"; }; export -f flock
_lxd_marker_ssh() { shift 5; bash -c "$1"; }
fail() { echo "FAIL: $*" >&2; exit 1; }
gib=$((1024 * 1024 * 1024))
# Host pool stand-in: a 140 GiB statbus-test with $1 GiB free.
pool_free() { printf '  space used: "%s"\n  total space: "%s"\n' $((140 * gib - $1 * gib)) $((140 * gib)) > "$TMP/pool-info"; }
pool_free 120
export LXD_POOL_INFO_CMD="cat $TMP/pool-info"

id=$(GITHUB_RUN_ID=77 lxd_marker_id v2026.09.3-rc.17 faultfleet)
[[ "$id" == v2026-09-3-rc-17.77-faultfleet-* ]] || fail "marker id $id"
lxd_marker_id v2026.09.3-rc.17 'bad job' 2>/dev/null && fail "invalid job accepted"

# slots: bounded, owner-marker required, orphan slot reclaimable
LXD_HOST_SLOTS=2
touch "$FLEET_ACTIVE_DIR/a" "$FLEET_ACTIVE_DIR/b" "$FLEET_ACTIVE_DIR/c"
lxd_slot_acquire h a 0; sa=$LXD_SLOT
lxd_slot_acquire h b 0; sb=$LXD_SLOT
[ "$sa" != "$sb" ] || fail "two owners got one slot"
lxd_slot_acquire h c 0 2>/dev/null && fail "third slot granted beyond capacity"
lxd_slot_release h "$sa" a
lxd_slot_acquire h c 0; [ "$LXD_SLOT" = "$sa" ] || fail "released slot not reused"
rm -f "$FLEET_ACTIVE_DIR/b"   # owner b died/swept: its slot is orphaned
touch "$FLEET_ACTIVE_DIR/d"
lxd_slot_acquire h d 0; [ "$LXD_SLOT" = "$sb" ] || fail "orphaned slot not reclaimed"
lxd_slot_acquire h ghost 0 2>/dev/null && fail "slot granted to owner without marker"
lxd_slot_release h 1 wrongowner; [ -e "$FLEET_SLOT_DIR/1" ] || fail "release by non-owner freed slot"
echo 'PASS: slots are bounded, owner-scoped and orphan-reclaimable'

# pool room: a guest is admitted only while the pool holds the install floor
# plus a 4 GiB growth margin for it and for every guest already holding a slot.
rm -rf "$FLEET_SLOT_DIR"; LXD_HOST_SLOTS=8
touch "$FLEET_ACTIVE_DIR/p1" "$FLEET_ACTIVE_DIR/p2" "$FLEET_ACTIVE_DIR/p3"
pool_free 31   # fleet 47045870960's fork saw 31 GiB
lxd_slot_acquire h p1 0 || fail "31 GiB free refused the first guest (needs 24)"
lxd_slot_acquire h p2 0 || fail "31 GiB free refused the second guest (needs 28)"
msg=$(lxd_slot_acquire h p3 0 2>&1) && fail "31 GiB free admitted a third guest (needs 32): $msg"
grep -q 'POOL WAIT: LXD pool statbus-test has 31 GiB free; a new guest needs 32 GiB' <<< "$msg" || fail "pool wait does not name free GiB: $msg"
grep -q 'no slot within 0s: POOL WAIT' <<< "$msg" || fail "budget expiry does not name the pool: $msg"
# Pool frees while waiting: the waiting guest gets its slot.
( sleep 2; pool_free 40 ) &
sleep() { command sleep 1; }
lxd_slot_acquire h p3 30 2>/dev/null || fail "waiting guest not admitted once the pool freed"
unset -f sleep; wait
export LXD_POOL_INFO_CMD=false
msg=$(lxd_slot_acquire h p3 0 2>&1) && fail "unreadable pool admitted a guest"
grep -q 'could not read free space of LXD pool statbus-test' <<< "$msg" || fail "unreadable pool not named: $msg"
export LXD_POOL_INFO_CMD="cat $TMP/pool-info"
echo 'PASS: slot acquire waits for pool room and names the pool free GiB'

# fleet-busy: siblings do not block, foreign candidates and hardening do, stale ignored
rm -rf "$FLEET_ACTIVE_DIR"; mkdir -p "$FLEET_ACTIVE_DIR"
export LXC_LIST_CMD="printf 's2-v2026-09-3-rc-17-x,RUNNING\ns2-base-v2026-09-3-rc-17-hardened-nothing-installed,STOPPED\n'"
touch "$FLEET_ACTIVE_DIR/v2026-09-3-rc-17.1-arcs-9"
bash "$ROOT/ops/lxd-fleet/fleet-busy.sh" v2026-09-3-rc-17 >/dev/null || fail "sibling job treated as busy"
touch "$FLEET_ACTIVE_DIR/v2026-09-3-rc-16.1-arcs-9"
bash "$ROOT/ops/lxd-fleet/fleet-busy.sh" v2026-09-3-rc-17 >/dev/null && fail "older candidate marker ignored"
FLEET_NOW=$(( $(date +%s) + 100000 )) bash "$ROOT/ops/lxd-fleet/fleet-busy.sh" v2026-09-3-rc-17 >/dev/null || fail "stale marker blocked"
# whejy4: liveness comes from the writer. The waiter (which has gh) passes the
# run ids it found finished; a marker of such a run no longer blocks, while a
# marker of a run still in progress (not passed) keeps the box busy.
bash "$ROOT/ops/lxd-fleet/fleet-busy.sh" v2026-09-3-rc-17 1 >/dev/null || fail "marker of a finished (cancelled) run blocked"
msg=$(bash "$ROOT/ops/lxd-fleet/fleet-busy.sh" v2026-09-3-rc-17 2) && fail "marker of an in-progress run ignored"
grep -q 'foreign marker: v2026-09-3-rc-16.1-arcs-9 (run 1)' <<< "$msg" || fail "busy marker not named with its run: $msg"
rm "$FLEET_ACTIVE_DIR/v2026-09-3-rc-16.1-arcs-9"
export LXC_LIST_CMD="printf 's2-v2026-09-3-rc-16-x,RUNNING\n'"
bash "$ROOT/ops/lxd-fleet/fleet-busy.sh" v2026-09-3-rc-17 >/dev/null && fail "foreign running guest ignored"
export LXC_LIST_CMD="printf ''"
touch "$FLEET_HARDENING"
bash "$ROOT/ops/lxd-fleet/fleet-busy.sh" v2026-09-3-rc-17 >/dev/null && fail "hardening ignored"
rm -f "$FLEET_HARDENING"
# A hand-driven guest (guest.sh) holds a slot, not the drain: its marker and
# running guest leave every candidate free to start.
touch "$FLEET_ACTIVE_DIR/manual.manual-box"
export LXC_LIST_CMD="printf 'manual-box,RUNNING\n'"
bash "$ROOT/ops/lxd-fleet/fleet-busy.sh" v2026-09-3-rc-17 >/dev/null || fail "manual guest blocked a candidate"
rm "$FLEET_ACTIVE_DIR/manual.manual-box"; export LXC_LIST_CMD="printf ''"
# A browser-spec run (run-e2e.sh) likewise holds a slot and runs beside every candidate.
touch "$FLEET_ACTIVE_DIR/e2e.123-c0ffee00-77"
export LXC_LIST_CMD="printf 'e2e-c0ffee00-123,RUNNING\ne2e-base-c0ffee00-installed-c0ffee00-standalone-demo,RUNNING\n'"
bash "$ROOT/ops/lxd-fleet/fleet-busy.sh" v2026-09-3-rc-17 >/dev/null || fail "e2e guest blocked a candidate"
rm "$FLEET_ACTIVE_DIR/e2e.123-c0ffee00-77"; export LXC_LIST_CMD="printf ''"
echo 'PASS: fleet-busy waits only for foreign candidates/hardening, not siblings or stale markers'

# fleet-sweep selector: only old s2-* forks, never bases
sel=$(FLEET_NOW=100000 LXD_STALE_S=1000 bash "$ROOT/ops/lxd-fleet/fleet-sweep.sh" --select <<'IN'
s2-v2026-09-3-rc-17-old 1000
s2-v2026-09-3-rc-17-new 99500
s2-base-v2026-09-3-rc-17-hardened-nothing-installed 1000
fleet-base-v2026-09-3-rc-17 1000
other 1000
s2-v2026-09-3-rc-17-noepoch
mr-c0ffee00-0-no-egress 1000
mr-base-c0ffee00-hardened-nothing-installed 1000
e2e-c0ffee00-123 1000
e2e-base-c0ffee00-installed-c0ffee00-standalone 1000
e2e-c0ffee00-456 99500
IN
)
[ "$sel" = $'s2-v2026-09-3-rc-17-old\nmr-c0ffee00-0-no-egress\ne2e-c0ffee00-123\ne2e-base-c0ffee00-installed-c0ffee00-standalone' ] || fail "sweep selected: $sel"
echo 'PASS: orphan sweep selects only aged job forks'
