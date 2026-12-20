#!/usr/bin/env bash
# de6cs7: smoke, fleet and arcs dispatched on one commit share each candidate
# base. One job claims and builds it, the others wait for its checkpoint and
# reuse it; a half-built base whose builder marker is gone is reclaimed and
# rebuilt (the protocol arc A and the demo layer already use).
#
# SYNTHETIC: a fake LXD store (tests/fake-lxc.sh), not a real guest. Runs the
# REAL lxd_base_for_candidate in two processes at once: the second starts
# while the first is inside setup, before its checkpoint exists.
#
# Point HARNESS_LIB_DIR at an older lib/ to see this fail (the red half).
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/../../.." && pwd)
LIB=${HARNESS_LIB_DIR:-$ROOT/test/install-recovery/lib}
TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT
fail=0
pass() { echo "PASS $*"; }
nope() { echo "FAIL $*"; fail=1; }

export LXD_CANDIDATE=v2099.01.1-rc.1 LXD_FORK_PREFIX=s2 LXD_LOG_DIR=$TMP LXD_STAGE_ID=t HARNESS_ROOT=$ROOT
# shellcheck disable=SC1090,SC1091
source "$LIB/lxd-backend.sh"
# shellcheck disable=SC1091
source "$ROOT/test/install-recovery/tests/fake-lxc.sh"
mk_fake_env "$TMP/env"; S=$FAKE_STORE
export FLEET_ACTIVE_DIR=$TMP/env/root/fleet-active
CMDS=$TMP/cmds; : > "$CMDS"
_lxd_mark() { :; }
_lxd_upload() { :; }; _lxd_push() { :; }
_lxd_ready() { return 0; }
lxd_certificates() { return 0; }
lxd_capture_failure() { :; }
sleep() { command sleep 0.2; }
export BASE_BUILD_WAIT_S=600
# Every host command is recorded. `lxc launch` is atomic like LXD's: it
# refuses an existing name and lands its -c config with the instance.
_lxd_host() {
    printf '%s %s\n' "${LXD_MARKER_ID:-}" "$*" >> "$CMDS"
    case "$1 $2" in
        "lxc launch")
            local name=$4 cfg=(); shift 4
            while [ $# -gt 0 ]; do case "$1" in -c|--config) cfg+=("$2"); shift 2 ;; *) shift ;; esac; done
            mkdir "$S/$name" 2>/dev/null || { echo "Instance $name already exists" >&2; return 1; }
            printf 26.04 > "$S/$name/image.version"
            for c in ${cfg[@]+"${cfg[@]}"}; do printf '%s' "${c#*=}" > "$S/$name/${c%%=*}"; done
            return 0 ;;
        "lxc exec")
            # The first builder's setup starts the second job mid-build.
            if [[ "$*" == *setup.sh* ]] && [ -n "${START_SECOND:-}" ]; then
                ( START_SECOND= LXD_MARKER_ID=job-b lxd_base_for_candidate "$LXD_CANDIDATE" "$START_SECOND" > "$TMP/b.log" 2>&1; echo $? > "$TMP/b.rc" ) &
                echo $! > "$TMP/b.pid"
                command sleep 1
            fi
            return 0 ;;
        flock) shift 2; "$@"; return ;;
    esac
    "$@"
}
hard=$(_lxd_name "$LXD_CANDIDATE-hardened-nothing-installed")
inst_cp=installed-v2099.01.0-standalone
inst=$(_lxd_name "$LXD_CANDIDATE-$inst_cp")
touch "$FLEET_ACTIVE_DIR/job-a" "$FLEET_ACTIVE_DIR/job-b"

# 1. Two jobs build the same hardened base at once.
rc=0; START_SECOND=hardened-nothing-installed LXD_MARKER_ID=job-a lxd_base_for_candidate "$LXD_CANDIDATE" hardened-nothing-installed > "$TMP/a.log" 2>&1 || rc=$?
wait "$(cat "$TMP/b.pid")" || true
[ "$rc" = 0 ] && pass "the first job builds the hardened base" || { nope "the first job failed ($rc): $(cat "$TMP/a.log")"; }
[ "$(cat "$TMP/b.rc" 2>/dev/null)" = 0 ] && pass "the second job waits for the checkpoint and reuses it" || nope "the second job failed: $(cat "$TMP/b.log")"
setups=$(grep -c "setup.sh" "$CMDS" || true)
[ "$setups" = 1 ] && pass "setup ran once for both jobs" || nope "setup ran $setups times"
[ -e "$S/$hard/snap" ] && pass "the hardened base is snapshotted" || nope "the hardened base has no checkpoint"

# 2. A half-built installed base whose builder marker is gone is reclaimed.
mkdir -p "$S/$inst"; printf job-dead > "$S/$inst/user.statbus.builder"
rc=0; LXD_MARKER_ID=job-a lxd_base_for_candidate "$LXD_CANDIDATE" "$inst_cp" > "$TMP/r.log" 2>&1 || rc=$?
if [ "$rc" = 0 ] && [ -e "$S/$inst/snap" ] && [ "$(cat "$S/$inst/user.statbus.builder")" = job-a ]; then
    pass "a half-built base of a gone builder is reclaimed and rebuilt by this job"
else
    nope "reclaim of a dead builder's base failed ($rc): $(cat "$TMP/r.log")"
fi

# 3. A half-built base whose builder is alive is waited on, not deleted.
lxc delete "$inst" --force
mkdir -p "$S/$inst"; printf job-b > "$S/$inst/user.statbus.builder"
rc=0; BASE_BUILD_WAIT_S=1 LXD_MARKER_ID=job-a lxd_base_for_candidate "$LXD_CANDIDATE" "$inst_cp" > "$TMP/w.log" 2>&1 || rc=$?
if [ "$rc" = 1 ] && [ -d "$S/$inst" ] && [ "$(cat "$S/$inst/user.statbus.builder")" = job-b ]; then
    pass "a live builder's half-built base is kept and waited on within the budget"
else
    nope "a live builder's base was not respected ($rc): $(cat "$TMP/w.log")"
fi

# 4. A builder whose marker is held under another name, or not set at all,
# cannot claim: a waiter would see "builder marker gone" and reclaim its base
# mid-build. The claim fails loud and creates nothing.
lxc delete "$inst" --force; lxc delete "$hard" --force
touch "$FLEET_ACTIVE_DIR/job-c-held"
for who in job-c-other ""; do
    rc=0; LXD_MARKER_ID=$who lxd_base_for_candidate "$LXD_CANDIDATE" hardened-nothing-installed > "$TMP/m.log" 2>&1 || rc=$?
    if [ "$rc" != 0 ] && [ ! -d "$S/$hard" ] && grep -q "REFUSE" "$TMP/m.log"; then
        pass "a builder named '${who:-<unset>}' with no held marker refuses to claim"
    else
        nope "builder '${who:-<unset>}' without a held marker claimed ($rc, exists=$([ -d "$S/$hard" ] && echo yes || echo no)): $(cat "$TMP/m.log")"
    fi
    lxc delete "$hard" --force 2>/dev/null || true
done
exit "$fail"
