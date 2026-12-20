#!/usr/bin/env bash
# STATBUS-417 scenario backend. Source via the runner's shadow vm-bootstrap.sh.
set -euo pipefail
LXD_HOST=${LXD_HOST:-root@65.108.241.95}
LXD_CANDIDATE=${LXD_CANDIDATE:-v2026.09.3-rc.05}
HARNESS_LIB_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
HARNESS_ROOT=$(git -C "$HARNESS_LIB_DIR" rev-parse --show-toplevel)
# LXD_CANDIDATE is a ladder ref label (candidate-ref.sh): a release tag or a
# commit's 8-hex label. The runners' shadow trees link this file from the
# driver checkout while sibling libs come from the candidate's tree, which for
# an older tag predates candidate-ref.sh; load it from beside THIS file.
_lxd_backend_self=${BASH_SOURCE[0]}
[ ! -L "$_lxd_backend_self" ] || _lxd_backend_self=$(readlink "$_lxd_backend_self")
source "$(cd "$(dirname "$_lxd_backend_self")" && pwd)/candidate-ref.sh"
LXD_LOG_DIR=${LXD_LOG_DIR:-$HARNESS_ROOT/tmp}
mkdir -p "$LXD_LOG_DIR"
LXD_SSH_OPTS=(-o BatchMode=yes -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR -o ServerAliveInterval=30)
# Host staging names must be unique per JOB, not per PID: parallel smoke legs
# run on separate runners whose PIDs can coincide (review round-4 R4-1).
# Computed afresh per sourcing (never inherited: each scenario process needs
# its own); every host staging site uses ${LXD_STAGE_ID}.
LXD_STAGE_ID=${GITHUB_RUN_ID:-local}-${GITHUB_RUN_ATTEMPT:-0}-${GITHUB_JOB:-job}-$$-$RANDOM$RANDOM
LXD_STAGE_ID=${LXD_STAGE_ID//[^a-zA-Z0-9-]/-}
[ -z "${LXD_SSH_KEY_FILE:-}" ] || LXD_SSH_OPTS+=(-i "$LXD_SSH_KEY_FILE")
# STATBUS-425 M3a (plan review §1i.4/§4): a single scenario or arc process
# makes MANY calls to the fleet host over its lifetime (VM_EXEC alone can be
# dozens of calls per arc), each previously a fresh TCP+auth handshake -
# ControlMaster reuses ONE authenticated connection for all of them, cutting
# both wall time and the handshake load MaxStartups (set by up.sh through setup-ubuntu-lts.sh) was
# widened to absorb. This is deliberately scoped to ONE PROCESS's lifetime,
# not shared across jobs: ControlPath is keyed on LXD_STAGE_ID (unique per
# job/PID/sourcing, computed above) inside a private, mktemp'd directory, and
# ControlPersist is short (60s) so an already-exited job's multiplexed
# connection cannot outlive it by more than a few seconds. This does NOT
# contradict the "per-call SSH is deliberately stateless" design
# note: that describes the FORK-facing executable ssh shim further below
# (guest connections routed through lxc exec, no real network hop to make
# stateful) and harness_real_ssh's explicit `-F none` (which must ignore
# every ambient default, including this one, to prove the genuine transport
# deploy-status-proof-arc.sh needs — verified: -F none suppresses ControlPath
# too, so that function's own hardcoded option set is untouched by this).
# This ControlMaster applies only to _lxd_host/_lxd_upload's connection TO
# the fleet host itself (LXD_HOST), never to a guest. No EXIT trap removes
# LXD_CONTROL_DIR: every scenario/arc script sets its OWN `trap ... EXIT`
# after sourcing this file (bash traps replace, never chain - the same
# reason LXD_SHIM_DIR below is never actually removed by its trap either),
# so ControlPersist=60s is the real bound here: the master process (and the
# socket it holds) exits on its own shortly after the job's last SSH call,
# independent of whether anything ever runs this file's own trap. The empty
# mktemp'd directory is a few-KB leak on an ephemeral CI runner or LXD guest,
# not a live resource.
# The mktemp'd directory ALONE gives uniqueness (its own random suffix); the
# socket filename inside it is a short, fixed literal, never LXD_STAGE_ID
# embedded verbatim - a Unix domain socket path has a ~104-108 byte kernel
# limit (AF_UNIX sun_path), and LXD_STAGE_ID (run-id + attempt + job name +
# PID + two $RANDOMs) plus ssh's own per-connection suffix routinely blew
# past it under a long $TMPDIR (found LIVE testing this against the real
# box on a dev machine with TMPDIR=.../scratch: "unix_listener: path ...
# too long for Unix domain socket", ssh exit 255 - every _lxd_host call
# would have failed this way in CI too, on any runner whose TMPDIR isn't
# the short /tmp default).
LXD_CONTROL_DIR=$(mktemp -d "${TMPDIR:-/tmp}/lxd-ssh-control-XXXXXX")
LXD_CONTROL_PATH="$LXD_CONTROL_DIR/m"
LXD_SSH_OPTS+=(-o ControlMaster=auto -o ControlPath="$LXD_CONTROL_PATH" -o ControlPersist=60s)
# shellcheck disable=SC2034 # Sourced assertions consume this variable.
# Nonempty because bash 3.2 with nounset treats an empty array expansion as unbound.
SSH_OPTS=(-o BatchMode=yes)
# Resolved BEFORE any PATH modification below: once the executable ssh/hcloud
# shim directory is prepended to PATH, a bare `ssh` (even via `command ssh`,
# which still does a PATH lookup) resolves to THIS FILE's own shim instead of
# the real binary — the fleet host connection (_lxd_host, talks to LXD_HOST,
# never a guest) would then wrongly route through the guest-only ssh shim and
# get refused ("does not match fork IP"). Pin the absolute real path once,
# here, before that happens (STATBUS-425 M3a: found and fixed by testing this
# live, not merely written and trusted). Idempotent and cross-process-safe:
# run-smoke.sh sources this file once, then runs the SCENARIO as a genuinely
# separate `bash script.sh` child (not `source`), which inherits the
# already-shimmed PATH and re-sources this same file again (via
# vm-bootstrap.sh's HARNESS_LXD_BACKEND branch) — a second unconditional
# `command -v ssh` there would resolve to the FIRST sourcing's shim, not the
# real binary, corrupting every "real" ssh call transitively (caught live
# rerunning the full smoke flow end-to-end before trusting this). Exporting
# _LXD_REAL_SSH makes every re-sourcing, in any descendant process, reuse the
# one true absolute path resolved by the very first sourcing.
if [ -z "${_LXD_REAL_SSH:-}" ]; then
    _LXD_REAL_SSH=$(command -v ssh)
    export _LXD_REAL_SSH
fi
_lxd_host() { local q; printf -v q '%q ' "$@"; LC_ALL=C "$_LXD_REAL_SSH" "${LXD_SSH_OPTS[@]}" "$LXD_HOST" "$q"; }
# Six arcs call `timeout N ssh ...` / `hcloud server ip ...` directly (their
# Hetzner-era mechanism for a bounded remote command). `timeout` execve()s a
# FRESH process for its argument, which loses every bash FUNCTION shim (ssh(),
# scp(), hcloud() below) — those intercept only a direct shell call, never one
# reached through another binary's exec (STATBUS-425 M3a review finding;
# verified live: `timeout 5 ssh host cmd` tries the real network even with an
# `ssh() { ... }` function defined in the same shell). A real EXECUTABLE
# script on PATH survives an execve chain; a function shim does not. Generate
# one once per sourcing, using the REAL ssh binary's absolute path resolved
# above (never a bare `ssh` inside the generated script itself, which would
# resolve back through this same PATH-prepended dir and recurse). VM_NAME and
# VM_IP must be EXPORTED, not merely set, for a genuinely separate process to
# see them.
LXD_SHIM_DIR=$(mktemp -d "${TMPDIR:-/tmp}/lxd-ssh-shim-XXXXXX")
trap 'rm -rf "$LXD_SHIM_DIR"' EXIT
cat > "$LXD_SHIM_DIR/ssh" << SHIM
#!/usr/bin/env bash
set -euo pipefail
host=''
option=''
while [ "\$#" -gt 0 ]; do
    option=\$1; shift
    case "\$option" in
        -o|-i|-p|-F) shift ;;
        -*) ;;
        *@*) host=\$option; break ;;
        *) echo "Unexpected SSH argument: \$option" >&2; exit 2 ;;
    esac
done
[ "\${host#*@}" = "\${VM_IP:-UNSET}" ] || { echo "REFUSE: guest SSH destination \$host does not match fork IP" >&2; exit 2; }
# Single-escape, matching _lxd_host's own printf -v q '%q ' "\$@" exactly: the
# remote side re-parses this one %q-quoted string back into its original
# tokens (verified live: a naive re-escape of an already-%q string here
# corrupted every space/semicolon in the arc's remote command).
q=\$(printf '%q ' lxc exec "\$VM_NAME" -- bash -lc "\$*")
case "\$host" in
    root@*) exec "$_LXD_REAL_SSH" $(printf '%q ' "${LXD_SSH_OPTS[@]}") "\$LXD_HOST" "\$q" ;;
    statbus@*)
        q=\$(printf '%q ' lxc exec "\$VM_NAME" -- sudo -u statbus -H env XDG_RUNTIME_DIR=/run/user/1001 bash -c "\$*")
        exec "$_LXD_REAL_SSH" $(printf '%q ' "${LXD_SSH_OPTS[@]}") "\$LXD_HOST" "\$q" ;;
    *) exit 2 ;;
esac
SHIM
cat > "$LXD_SHIM_DIR/hcloud" << 'SHIM'
#!/usr/bin/env bash
set -euo pipefail
if [ "${1:-}" = server ] && [ "${2:-}" = ip ] && [ "${3:-}" = "${VM_NAME:-}" ]; then
    printf '%s\n' "${VM_IP:-}"
else
    echo "REFUSE: unsupported hcloud action in LXD scenario: $*" >&2
    exit 2
fi
SHIM
chmod +x "$LXD_SHIM_DIR/ssh" "$LXD_SHIM_DIR/hcloud"
export PATH="$LXD_SHIM_DIR:$PATH"
export LXD_HOST
# `declare -x` marks the variable exported once; every later PLAIN assignment
# (VM_NAME=$name, VM_IP=$ip — both already unqualified throughout this file)
# then auto-exports too, with no need to touch each call site. The executable
# ssh/hcloud shim above (and any other subprocess a scenario/arc spawns) is a
# genuinely separate process and can only see VM_NAME/VM_IP if they cross
# that boundary as real environment, not just shell-local variables.
declare -x VM_NAME VM_IP
LXD_BASE_PREFIX=${LXD_BASE_PREFIX:-s2-base}
LXD_FORK_PREFIX=${LXD_FORK_PREFIX:-s2}
_lxd_name() {
    [[ "$LXD_BASE_PREFIX" =~ ^[a-z][a-z0-9-]{0,12}$ ]] || { echo "Invalid LXD_BASE_PREFIX: $LXD_BASE_PREFIX" >&2; return 2; }
    printf '%s-%s' "$LXD_BASE_PREFIX" "${1//[^a-zA-Z0-9-]/-}"
}
_lxd_mark() { printf '%s | %s\n' "$(date -u +%FT%TZ)" "$*" >&2; }
# Pure selector: read instance lines ("name" or "name,STATUS", as printed by
# `lxc list -c ns --format csv`) on stdin and print the bases this candidate
# may delete.
# - Release bases (s2-base-vX-Y-Z-rc-N-*): only OLDER candidates' (STATBUS-425
#   M4: a newer candidate's checkpoints may already exist on the shared box
#   while this candidate's faults run; never prune those). Parse the tag
#   BEFORE any checkpoint suffix, which itself may contain a historical release
#   name unrelated to the base's owning candidate. Ordering is numeric on
#   (year, month, patch, rc), never lexical. A commit candidate has no release
#   order, so it never prunes release bases.
# - Commit bases (s2-base-<8-hex sha>-*): every OTHER commit's base whose
#   status is STOPPED. Commit-pair runs leave these behind and nothing else
#   claims their pool space (rc.02 fleet run 47008878340 lost 24 of 29
#   scenarios to them). A running or status-unknown base may be mid-build by a
#   concurrent run and is kept.
# PREFIX (default s2-base, which also covers the retired fleet-base) scopes the
# selection to one namespace: a manual run (run.sh, LXD_BASE_PREFIX=mr-base)
# prunes only its own older bases, never the release fleet's.
_lxd_bases_to_prune() {
    local tag=$1 prefix=${2:-s2-base} ns line name status cur='' cur_sha=''
    if [ "$prefix" = s2-base ]; then ns='(fleet|s2)-base'; else ns="($prefix)"; fi
    if [[ "$tag" =~ ^v([0-9]+)\.([0-9]+)\.([0-9]+)-rc\.([0-9]+)$ ]]; then
        printf -v cur '%08d%08d%08d%08d' "$((10#${BASH_REMATCH[1]}))" "$((10#${BASH_REMATCH[2]}))" "$((10#${BASH_REMATCH[3]}))" "$((10#${BASH_REMATCH[4]}))"
    elif [[ "$tag" =~ ^[0-9a-f]{8}$ ]]; then
        cur_sha=$tag
    else
        return 2
    fi
    while IFS= read -r line; do
        name=${line%%,*}
        status=''; [ "$name" = "$line" ] || status=${line#*,}
        if [[ "$name" =~ ^${ns}-v([0-9]+)-([0-9]+)-([0-9]+)-rc-([0-9]+)(-[a-zA-Z0-9-]+)?$ ]]; then
            [ -n "$cur" ] || continue
            local other
            printf -v other '%08d%08d%08d%08d' "$((10#${BASH_REMATCH[2]}))" "$((10#${BASH_REMATCH[3]}))" "$((10#${BASH_REMATCH[4]}))" "$((10#${BASH_REMATCH[5]}))"
            [[ "$other" < "$cur" ]] && printf '%s\n' "$name"
        elif [[ "$name" =~ ^${ns}-([0-9a-f]{8})(-[a-zA-Z0-9-]+)?$ ]]; then
            # nbkp2s: only an rc run (release order) frees stopped commit bases;
            # a commit-TO run prunes nothing, the reaper removes its bases.
            [ -n "$cur" ] && [ "$status" = STOPPED ] && printf '%s\n' "$name"
        fi
    done
    return 0
}
_lxd_prune_other_bases() {
    local tag=$1 selector
    # Commit runs have no release order to call another candidate older;
    # their bases age out through the reaper, never through this prune.
    candidate_ref_is_commit_label "$tag" || [[ "$tag" =~ ^v[0-9]+\.[0-9]+\.[0-9]+-rc\.[0-9]+$ ]] || return 2
    # CI/driver acquired an occupancy marker (marker.sh) before entering here.
    # The flock serializes this destructive catalog maintenance with reaper
    # and ramp-up. "Active" is directory-non-empty: smoke, the fault driver
    # and arc jobs each hold their OWN marker file concurrently (STATBUS-425
    # M2'); a single marker file would let the first job to finish delete the
    # file while a sibling job is still running.
    selector=$(declare -f _lxd_bases_to_prune)
    _lxd_host flock /root/fleet-run.lock bash -c "$selector"$'
set -euo pipefail
active=$(ls -A /root/fleet-active 2>/dev/null || true)
# review H3: a bare `A && B && C` statement list is NOT a guard under
# set -e. Per bash'\''s errexit exception, the shell exits on the FAILURE
# of the last command in an && list, but a failure of an EARLIER member
# (here, an empty $active, meaning nobody holds an occupancy marker while
# pruning is about to run) makes the whole list evaluate false WITHOUT
# tripping errexit, because it is not itself the final element. Execution
# then fell through to the destructive loop below regardless. Verified
# live before this fix: this exact three-clause line with $active empty
# printed nothing and returned 0, continuing to `names=$(lxc list ...)`.
# The `|| { ...; exit 1; }` form used everywhere else in this codebase
# (up.sh, reap.sh) is the one shape that is actually a guard.
[ -n "$active" ] && [ ! -e /root/fleet-reaping ] && [ ! -e /root/fleet-hardening.active ] || {
    echo "REFUSE: no active occupancy marker, or reaper/hardening active; refusing to prune" >&2
    exit 1
}
names=$(lxc list -c ns --format csv)
while IFS= read -r name; do
    echo "prune other candidate base $name"
    lxc delete "$name" --force
done < <(_lxd_bases_to_prune "$1" "$2" <<< "$names")
' _ "$tag" "$LXD_BASE_PREFIX"
}
# Pool name, install floor and free-space parser (_lxd_pool_free_bytes) live
# in ops/lxd-fleet/pool.sh, shared with slot admission. The driver checks the
# pool after pruning and before any fork, so a full pool fails the run naming
# its free space instead of failing every scenario at install.
source "$(cd "$(dirname "$_lxd_backend_self")/../../../ops/lxd-fleet" && pwd)/pool.sh"
# Free GiB on the pool now, or "unknown" when LXD cannot say. Diagnostic only.
_lxd_pool_free_gib() {
    local free
    free=$(_lxd_host lxc storage info "$LXD_POOL" --bytes 2>/dev/null | _lxd_pool_free_bytes) || { echo unknown; return 0; }
    echo "$((free / 1024 / 1024 / 1024))"
}
_lxd_require_pool_floor() {
    local free
    free=$(_lxd_host lxc storage info "$LXD_POOL" --bytes | _lxd_pool_free_bytes) || {
        echo "POOL FLOOR: could not read free space of LXD pool $LXD_POOL" >&2; return 1; }
    if [ "$free" -lt "$LXD_INSTALL_FLOOR_BYTES" ]; then
        echo "POOL FLOOR: LXD pool $LXD_POOL has $((free / 1024 / 1024 / 1024)) GiB ($free bytes) free after pruning; guests need $((LXD_INSTALL_FLOOR_BYTES / 1024 / 1024 / 1024)) GiB for the install. Refusing to fork." >&2
        return 1
    fi
    _lxd_mark "LXD pool $LXD_POOL has $((free / 1024 / 1024 / 1024)) GiB free (floor $((LXD_INSTALL_FLOOR_BYTES / 1024 / 1024 / 1024)) GiB)"
}
_lxd_upload() { command scp -q "${LXD_SSH_OPTS[@]}" "$1" "$LXD_HOST:$2"; }
# `lxc file push` talks to a per-instance forkfile helper that LXD 5.21 exits
# after 10s idle (lxd/main_forkfile.go). A push that connects while that helper
# is exiting fails with "error receiving version packet ... forkfile.sock ...
# connection reset by peer" (rc.15 LXD run 36433435451, 5-install-stage-c).
# Errors naming forkfile.sock (that race, or a helper socket gone missing) are
# retried, at most 3 attempts in all: a push spawns a fresh helper, and every
# call site is an idempotent overwrite. Any other failure surfaces at once.
_lxd_push() {
    local attempt err
    for attempt in 1 2 3; do
        if err=$(_lxd_host lxc file push "$@" 2>&1); then
            [ -z "$err" ] || printf '%s\n' "$err" >&2
            return 0
        fi
        printf '%s\n' "$err" >&2
        case "$err" in *forkfile.sock*) ;; *) return 1 ;; esac
        [ "$attempt" -lt 3 ] || { _lxd_mark "lxc file push: forkfile helper error persisted after 3 attempts"; return 1; }
        _lxd_mark "lxc file push hit the forkfile idle-exit race (attempt $attempt/3); retrying"
        sleep 1
    done
}
# Existing assertion/wedge helpers invoke ssh/scp directly rather than VM_EXEC.
# Route only this fork's guest IP; refuse any unrelated destination.
ssh() {
    local host='' option
    while [ "$#" -gt 0 ]; do
        option=$1; shift
        case "$option" in
            -o|-i|-p|-F) shift ;;
            -*) ;;
            *@*) host=$option; break ;;
            *) echo "Unexpected SSH argument: $option" >&2; return 2 ;;
        esac
    done
    [ "${host#*@}" = "${VM_IP:-UNSET}" ] || { echo "REFUSE: guest SSH destination $host does not match fork IP" >&2; return 2; }
    case "$host" in
        root@*) _lxd_host lxc exec "$VM_NAME" -- bash -lc "$*" ;;
        statbus@*) _lxd_host lxc exec "$VM_NAME" -- sudo -u statbus -H env XDG_RUNTIME_DIR=/run/user/1001 bash -c "$*" ;;
        *) return 2 ;;
    esac
}
scp() {
    local source='' destination='' arg staging
    while [ "$#" -gt 0 ]; do
        arg=$1; shift
        case "$arg" in
            -o|-i|-P|-F) shift ;;
            -*) ;;
            *) if [ -z "$source" ]; then source=$arg; else destination=$arg; fi ;;
        esac
    done
    # STATBUS-425 M3a (found live: c-rollback-resurrection-arc.sh's own
    # GUARD-PROBE step, the exit-criterion four-hardest-arcs run's fourth
    # scp-shape - every arc before it only ever used root@). `lxc file push`
    # (via _lxd_push) writes by CONTAINER PATH, not through any real SSH
    # login - the scp destination's "user@" is purely this shim's own
    # routing token, never consumed as an actual remote login identity
    # (unlike the ssh() function below, which routes a statbus@ destination
    # through `sudo -u statbus`, because THAT one really does need to run as
    # a different in-guest user). Accept either fork user; refuse anything
    # that names neither this fork's own IP.
    case "$destination" in
        root@"${VM_IP:-UNSET}":/*|statbus@"${VM_IP:-UNSET}":/*) ;;
        *) echo "REFUSE: guest SCP destination $destination" >&2; return 2 ;;
    esac
    staging="/root/s2-transfer-${LXD_STAGE_ID}"
    _lxd_upload "$source" "$staging"
    _lxd_push "$staging" "$VM_NAME${destination#*:}"
}
# harness_real_ssh [ssh-args...] — deploy-status-proof-arc.sh's genuine sshd
# requirement (STATBUS-425 M3a): that arc's whole point is proving a REAL
# ssh -> sshdo -> forced-command gate, so it must reach the fork's actual
# sshd, never lxd-backend.sh's own ssh() shim above (which reroutes every
# ordinary `ssh root@$VM_IP ...` call through `lxc exec`, silently defeating
# the proof — the probe would "pass" against a gate it never touched).
# ProxyJump through the fleet host: the fork's LXD-bridge IP (VM_IP, e.g.
# 10.x.x.x) is not routable from the CI runner, only from LXD_HOST itself.
# `-F none` is required, not optional — an ambient ~/.ssh/config on the
# runner (Include/ProxyJump/Host-block defaults) could otherwise silently
# change the transport this arc is trying to prove (verified live: a local
# ControlMaster reuse masked a real auth failure during prototyping).
# IdentitiesOnly is the CALLER's responsibility (probe_ssh's own -i pins the
# ephemeral probe key) — this function must not decide identity policy for
# every caller, only the routing. Host-key checking for the GUEST itself is
# baked in here (StrictHostKeyChecking=no/UserKnownHostsFile=/dev/null): a
# fresh fork's host key is never known ahead of time and SSH_OPTS on this
# backend is a nonempty-only placeholder (see its own comment above), not a
# real per-call option set the way it is on the Hetzner backend.
harness_real_ssh() {
    "$_LXD_REAL_SSH" -F none -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null \
        -o ProxyCommand="$_LXD_REAL_SSH -F none -o BatchMode=yes -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -W %h:%p ${LXD_SSH_KEY_FILE:+-i $LXD_SSH_KEY_FILE} $LXD_HOST" "$@"
}
_wait_for_ssh() {
    local ip=$1 max=${2:-90} i
    [ "$ip" = "${VM_IP:-}" ] || { echo "REFUSE: readiness probe outside fork IP $ip" >&2; return 2; }
    for ((i=1;i<=max;i++)); do
        if _lxd_host lxc exec "$VM_NAME" -- true >/dev/null 2>&1; then
            echo "  fork exec ready after ${i}s"
            return 0
        fi
        sleep 1
    done
    echo "  fork exec not ready within ${max}s" >&2
    return 1
}
_lxd_guest_ip() {
    # The LXD bridge address is the guest's eth0 (the default profile's nic).
    # Never match a subnet: lxdbr0's ipv4.address=auto picks a random /24 per
    # host (10.111.x on the prototype, 10.45.131.x on the 26.04 box), and the
    # guest's Docker bridges (172.17/172.18) are also listed by hostname -I.
    _lxd_host lxc exec "$1" -- ip -4 -o addr show dev eth0 scope global | awk '{split($4, a, "/"); print a[1]; exit}'
}
_lxd_ready() {
    local name=$1 ip i code
    for ((i=0;i<90;i++)); do
        ip=$(_lxd_guest_ip "$name" 2>/dev/null || true)
        if [ -n "$ip" ]; then
            code=$(_lxd_host lxc exec "$name" -- curl -ksS -m 3 -o /dev/null -w '%{http_code}' --resolve statbus-test.local:443:127.0.0.1 'https://statbus-test.local/rest/' 2>/dev/null || true)
            if [ "$code" = 200 ]; then
                # shellcheck disable=SC2034 # Sourced scenario and assertions consume VM_IP.
                VM_IP=$ip
                _lxd_mark "$name ready /rest/ 200 after ${i}s ($ip)"
                return 0
            fi
        fi
        sleep 1
    done
    _lxd_mark "$name readiness FAILED after 90s"; return 1
}
# The script, not its filename, declares its initial state. A fresh installer
# requires an absent checkout. Historical upgrade arcs select the baseline tag.
lxd_checkpoint_for_scenario() {
    local slug=$1 file="$HARNESS_ROOT/test/install-recovery/scenarios/$1.sh" baseline delegated
    [ -f "$file" ] || { echo "Unknown scenario $slug" >&2; return 2; }
    # Delegators execute another scenario without changing the VM name. Select
    # the checkpoint that the executed script actually bootstraps from.
    # Both directory spellings in use: $(dirname "$0") and $SCENARIO_DIR
    # (0-https-only-egress, STATBUS-485: missing it forked the candidate's own
    # installed checkpoint, making the cross-version upgrade a no-op).
    delegated=$(sed -nE 's@^[[:space:]]*exec (bash )?"(\$\(dirname "\$0"\)|\$SCENARIO_DIR|\$\{SCENARIO_DIR\})/([a-zA-Z0-9-]+)\.sh".*@\3@p' "$file" | head -n 1)
    if [ -n "$delegated" ]; then
        [ "$delegated" != "$slug" ] || { echo "Self-delegating scenario $slug" >&2; return 2; }
        lxd_checkpoint_for_scenario "$delegated"
        return
    fi
    # LXD_START=installed-candidate: the scenario's first act is a clean,
    # healthy candidate install it never inspects, then it breaks something.
    # Fork the candidate's installed checkpoint; lxd_fork marks the first
    # install as already done (LXD_CANDIDATE_PREINSTALLED, STATBUS-517).
    if grep -Eq '^# LXD_START=installed-candidate$' "$file"; then
        printf 'installed-%s-standalone' "$LXD_CANDIDATE"; return
    fi
    # An explicit released baseline, declared by the scenario itself. Used when
    # the baseline predates the installer-input seam (e.g. v2026.09.0), so the
    # harness's historical-release builder must create it before the fork.
    baseline=$(sed -nE 's/^# LXD_BASELINE=(v[0-9]+\.[0-9]+\.[0-9]+(-rc\.[0-9]+)?)$/\1/p' "$file" | head -n 1)
    if [ -n "$baseline" ]; then
        printf 'installed-%s-standalone' "$baseline"; return
    fi
    case "$slug" in
        0-happy-install|0-interactive-admin-password|0-interactive-setup-choices|4-install-*|5-install-interrupted-*)
            printf 'hardened-nothing-installed'; return ;;
    esac
    if grep -Eq 'bootstrap_install_test_vm "\$VM_NAME" ""' "$file"; then
        printf 'hardened-nothing-installed'; return
    fi
    if grep -Eq 'INSTALL_VERSION="\$\{INSTALL_VERSION:-\}"' "$file"; then
        printf 'hardened-nothing-installed'; return
    fi
    if grep -Eq 'select_release_baseline_(with_migration_delta_)?from_repo|select_release_baseline_from_tags' "$file"; then
        # Same selector as the scenario, relative to the candidate tag. A
        # scenario whose fault fires inside migrate.up selects the newest
        # release WITH a migration delta to the candidate; the checkpoint must
        # be that same release or the fork has nothing to migrate.
        source "$HARNESS_ROOT/test/install-recovery/lib/release-baseline.sh"
        if grep -Eq 'select_release_baseline_with_migration_delta_from_repo' "$file"; then
            baseline=$(select_release_baseline_with_migration_delta_from_repo "$HARNESS_ROOT" "$LXD_CANDIDATE") || return
        else
            baseline=$(select_release_baseline_from_repo "$HARNESS_ROOT" "$LXD_CANDIDATE") || return
        fi
        # review N1: run-smoke.sh's 0-happy-upgrade leg exports an explicit
        # LXD_BASELINE_CHECKPOINT_SUFFIX (never keyed on HARNESS_UPGRADE_CHANNEL
        # — the fault fleet's delegators 5-install-disk-threshold-repair and
        # 0-https-only-egress also set that variable to prerelease while
        # resolving through THIS same branch, and must still get the
        # unsuffixed stable name the fault fleet's own fallback builder uses).
        # Every other caller of this function (the fault fleet driver,
        # lxd_checkpoint_for_scenario's own recursive delegator branch above)
        # leaves the suffix unset and gets the historic unsuffixed name.
        printf 'installed-%s-standalone%s' "$baseline" "${LXD_BASELINE_CHECKPOINT_SUFFIX:-}"
        # A fault-fleet baseline scenario that loads the demo dataset forks
        # the layer that already holds it (lxd_demo_ensure);
        # populate_with_demo_data then only confirms the data
        # (HARNESS_DEMO_PRELOADED, STATBUS-517). Smoke's suffixed
        # 0-happy-upgrade keeps loading it for real, so the load itself stays
        # proven on every candidate.
        if [ -z "${LXD_BASELINE_CHECKPOINT_SUFFIX:-}" ] && grep -Eq '^[[:space:]]*populate_with_demo_data ' "$file"; then printf -- '-demo'; fi
    else
        printf 'installed-%s-standalone' "$LXD_CANDIDATE"
    fi
}
lxd_certificates() {
    local name=$1
    _lxd_host lxc exec "$name" -- bash -c 'set -e; d=/home/statbus/harness-certs; install -d -m 0700 -o statbus -g statbus "$d"; openssl req -x509 -newkey rsa:2048 -nodes -days 7 -sha256 -subj "/CN=StatBus harness CA" -keyout "$d/ca.key" -out "$d/ca.crt" >/dev/null 2>&1; openssl req -newkey rsa:2048 -nodes -sha256 -subj "/CN=statbus-test.local" -keyout "$d/domain.key" -out "$d/domain.csr" >/dev/null 2>&1; printf "subjectAltName=DNS:statbus-test.local\nextendedKeyUsage=serverAuth\n" > "$d/extensions"; openssl x509 -req -in "$d/domain.csr" -CA "$d/ca.crt" -CAkey "$d/ca.key" -CAcreateserial -days 7 -sha256 -extfile "$d/extensions" -out "$d/domain.pem" >/dev/null 2>&1; cat "$d/domain.pem" "$d/ca.crt" > "$d/domain.crt"; chown -R statbus:statbus "$d"; chmod 0600 "$d/domain.key" "$d/ca.key"; install -m 0644 "$d/ca.crt" /usr/local/share/ca-certificates/statbus-harness-ca.crt; update-ca-certificates >/dev/null; printf "127.0.0.1 statbus-test.local\n" >> /etc/hosts'
}
_lxd_prepare_fresh_answers() {
    local mode=${HARNESS_DEPLOYMENT_MODE:-standalone} channel=${HARNESS_UPGRADE_CHANNEL:-stable}
    local domain=${HARNESS_SITE_DOMAIN:-statbus-test.local} fixture staging
    case "$mode" in development|private|standalone) ;; *) echo "Invalid deployment mode: $mode" >&2; return 2 ;; esac
    case "$channel" in stable|prerelease) ;; *) echo "Invalid upgrade channel: $channel" >&2; return 2 ;; esac
    [[ "$domain" =~ ^[a-zA-Z0-9.-]+$ ]] || return 2
    fixture=$(mktemp "$LXD_LOG_DIR/s2-env-XXXXXX")
    cat > "$fixture" <<CONFIG
DEPLOYMENT_SLOT_NAME=United Nations
DEPLOYMENT_SLOT_CODE=un
DEPLOYMENT_SLOT_PORT_OFFSET=1
CADDY_DEPLOYMENT_MODE=$mode
SITE_DOMAIN=$domain
STATBUS_URL=https://$domain
BROWSER_REST_URL=https://$domain
SERVER_REST_URL=http://proxy:80
DEBUG=false
PUBLIC_DEBUG=false
UPGRADE_CHANNEL=$channel
CONFIG
    if [ "$mode" = standalone ] && [ "${HARNESS_NO_CUSTOM_CERT:-0}" != 1 ]; then
        printf 'TLS_CERT_FILE=/data/custom-certs/domain.crt\nTLS_KEY_FILE=/data/custom-certs/domain.key\n' >> "$fixture"
    fi
    # STATBUS-425 round-3 review C2: a fixed host staging name
    # (/root/s2-env-config) let two smoke legs racing under max-parallel: 2
    # scp-truncate-and-rewrite the SAME host file concurrently, so a
    # concurrent `lxc file push` could deliver a partially written upload to
    # the WRONG guest. Suffix every staging name with this invocation's PID
    # ($$, unique per scenario process, matching the existing -$$ convention
    # at VM_SCRIPT/VM_SCRIPT_INLINE/upload_install_script_to_vm below), and
    # remove the host-side copy once pushed so it cannot linger and confuse a
    # later run.
    staging="/root/s2-env-config-${LXD_STAGE_ID}"
    _lxd_upload "$fixture" "$staging"
    _lxd_push "$staging" "$VM_NAME/tmp/env-config"
    _lxd_host rm -f "$staging"
    _lxd_host lxc exec "$VM_NAME" -- chown statbus:statbus /tmp/env-config
    _lxd_host lxc exec "$VM_NAME" -- chmod 0600 /tmp/env-config
    rm -f "$fixture"
    # Recovery arcs opt into authenticated GitHub access by exporting
    # GITHUB_TOKEN in their workflow step (never happy install/upgrade proofs,
    # which stay anonymous by construction - unchanged). Anonymous GitHub API
    # rate limits (60 req/h) are a real risk once faults and arcs run
    # concurrently on one box IP (STATBUS-425 review §1i.3). Mirrors
    # vm-bootstrap.sh's harness_render_github_token exactly: post-361 code
    # (which this LXD path only ever targets - it installs the current
    # candidate's own release, never a pre-361 era) reads GITHUB_TOKEN from
    # .env.credentials, never .env.config.
    if [ -n "${GITHUB_TOKEN:-}" ]; then
        fixture=$(mktemp "$LXD_LOG_DIR/s2-cred-XXXXXX")
        printf 'GITHUB_TOKEN=%s\n' "$GITHUB_TOKEN" > "$fixture"
        # S1 (round-3 review §5, ticketed as a precondition of the first
        # workflow to export GITHUB_TOKEN): the host-side staging copy of a
        # real secret must not linger on $LXD_HOST after the push, and (same
        # as env-config/users.yml above) must not collide with a concurrent
        # leg's own upload under the same fixed name.
        staging="/root/s2-env-credentials-${LXD_STAGE_ID}"
        _lxd_upload "$fixture" "$staging"
        _lxd_push "$staging" "$VM_NAME/tmp/env-credentials"
        _lxd_host rm -f "$staging"
        _lxd_host lxc exec "$VM_NAME" -- chown statbus:statbus /tmp/env-credentials
        _lxd_host lxc exec "$VM_NAME" -- chmod 0600 /tmp/env-credentials
        rm -f "$fixture"
    fi
    fixture=$(mktemp "$LXD_LOG_DIR/s2-users-XXXXXX")
    printf '%s\n' '- email: test@statbus.org' '  password: test-install-password-2026' '  role: admin_user' '  display_name: Admin' > "$fixture"
    staging="/root/s2-users-${LXD_STAGE_ID}.yml"
    _lxd_upload "$fixture" "$staging"
    _lxd_push "$staging" "$VM_NAME/tmp/users.yml"
    _lxd_host rm -f "$staging"
    _lxd_host lxc exec "$VM_NAME" -- chmod 0644 /tmp/users.yml
    rm -f "$fixture"
}
# The candidate's hardened base (STATBUS-556): a fresh guest from the current
# ubuntu:26.04 image, the full setup an operator runs with every stage, and a
# checkpoint. Every installed base and scenario copies this checkpoint.
_lxd_harden_fresh_guest() {
    local base=$1 start=$2 builder=$3 host_staging
    _lxd_mark "launch $base ubuntu:26.04 nesting=true cpu=2 memory=6GiB builder=$builder"
    # The launch is the claim (de6cs7): LXD refuses an existing name, and the
    # builder key lands with the instance.
    _lxd_host lxc launch ubuntu:26.04 "$base" --config security.nesting=true --config limits.cpu=2 --config limits.memory=6GiB --config "user.statbus.builder=$builder" || return
    LXD_BASE_OWNED_BY_THIS_BUILD=1
    # First boot's cloud-init re-renders /etc/apt/sources.list.d/ubuntu.sources
    # LATE. https-sources rewrites http:// URIs to HTTPS and immediately
    # verifies; when cloud-init's render lands after that, verification sees
    # the restored http:// URIs and fails ("HTTPS sources configured", rc.03
    # smoke 0-happy-install, run 36883001232). Wait BEFORE hardening. `|| true`
    # tolerates a degraded-but-finished cloud-init.
    _lxd_host lxc exec "$base" -- cloud-init status --wait || true
    # Per-invocation host staging name (STATBUS-425 round-3 review C2).
    host_staging="/root/s2-setup-${LXD_STAGE_ID}.sh"
    _lxd_upload "$HARNESS_ROOT/ops/setup-ubuntu-lts.sh" "$host_staging" || return
    _lxd_push "$host_staging" "$base/root/setup.sh" || return
    _lxd_host rm -f "$host_staging"
    _lxd_host lxc exec "$base" -- bash -c 'printf "ADMIN_EMAIL=test@statbus.org\nGITHUB_USERS=jhf\nEXTRA_LOCALES=\nCADDY_PLUGINS=\n" > /root/.setup-ubuntu.env; mkdir -p /run/sshd' || return
    _lxd_mark "hardening start $base (full setup, every stage)"
    # One run of the setup an operator runs, every stage. The stages are
    # ordered so a plain box verifies on its first run (STATBUS-554); a failure
    # here is a product defect, not something to retry or skip.
    _lxd_host lxc exec "$base" -- bash /root/setup.sh --non-interactive || return
    _lxd_host lxc exec "$base" -- bash -c 'echo "export XDG_RUNTIME_DIR=/run/user/1001" >> /home/statbus/.profile; systemctl is-active docker' || return
    _lxd_host lxc exec "$base" -- apt-get update -qq || return
    lxd_certificates "$base" || return
    _lxd_mark "hardening complete $base in $(($(date +%s)-start))s"
    _lxd_host lxc exec "$base" -- test ! -e /home/statbus/statbus || return
    _lxd_host lxc stop "$base" || return
    _lxd_host lxc snapshot "$base" checkpoint
}
# _lxd_claim_builder: the builder name a shared-base claim records. It must be
# a marker this job holds on the host (lxd_marker_acquire): the reclaim script
# deletes a half-built base whose builder has no marker, so a claim under any
# other name would be reclaimed mid-build by the next waiter (de6cs7).
_lxd_claim_builder() {
    [ -n "${LXD_MARKER_ID:-}" ] || { echo "REFUSE: claiming a shared base needs LXD_MARKER_ID, the marker this job holds in /root/fleet-active" >&2; return 2; }
    _lxd_host bash -c 'test -e "${FLEET_ACTIVE_DIR:-/root/fleet-active}/$1"' _ "$LXD_MARKER_ID" || {
        echo "REFUSE: builder $LXD_MARKER_ID holds no marker in /root/fleet-active; a waiter would reclaim its base mid-build" >&2; return 2; }
    printf '%s\n' "$LXD_MARKER_ID"
}
_lxd_build_base_for_candidate() {
    local tag=$1 checkpoint=${2:-installed-$1-standalone} base start fixture channel host_staging
    [[ "$tag" =~ ^v[0-9]+\.[0-9]+\.[0-9]+-rc\.[0-9]+$ ]] || candidate_ref_is_commit_label "$tag" || { echo "Invalid candidate tag: $tag" >&2; return 2; }
    # The historical-baseline install (below) must match what the calling
    # scenario declares (0-happy-upgrade.sh sets HARNESS_UPGRADE_CHANNEL=
    # prerelease; the fault fleet's own fallback build leaves the harness
    # default of stable), not silently hard-code stable regardless of caller
    # (review §1a.5: the Norway prerelease hop must genuinely be a prerelease
    # box, not merely announced as one after an explicit `register`).
    channel=${HARNESS_UPGRADE_CHANNEL:-stable}
    case "$channel" in stable|prerelease) ;; *) echo "Invalid HARNESS_UPGRADE_CHANNEL: $channel" >&2; return 2 ;; esac
    base=$(_lxd_name "$tag-$checkpoint")
    if _lxd_host lxc info "$base" 2>/dev/null | grep -qE '^\| checkpoint +\|'; then
        if [ "$(_lxd_host lxc config get "$base" image.version)" != 26.04 ]; then
            echo "REFUSE: $base/checkpoint predates Ubuntu 26.04; replace only after its active fleet drains." >&2
            return 1
        fi
        # A cached base built for one channel must not be silently reused for
        # the other: 0-happy-upgrade's prerelease hop and the fault fleet's
        # stable fallback build the SAME checkpoint name from the SAME tag,
        # but different .env.config content (review §1a.5). Bases built
        # before this key carries no opinion and are trusted as-is (their
        # single caller at the time was always stable).
        local cached_channel
        cached_channel=$(_lxd_host lxc config get "$base" user.statbus.channel 2>/dev/null || true)
        if [ -n "$cached_channel" ] && [ "$cached_channel" != "$channel" ]; then
            echo "REFUSE: $base/checkpoint was built for channel=$cached_channel, this build wants channel=$channel" >&2
            return 1
        fi
        _lxd_mark "$base/checkpoint exists, reusing candidate catalog entry (channel=${cached_channel:-$channel})"; return 0
    fi
    # de6cs7: smoke, fleet and arcs on one commit build the same bases. Claim,
    # wait and reclaim are arc A's (lxd_arc_a_ensure): the claim is ONE atomic
    # launch/copy carrying user.statbus.builder, so exactly one job builds;
    # the others wait for its checkpoint and reuse it. A half-built base is
    # reclaimed under the host lock only when its builder's marker is gone.
    local hard builder out waited=0 budget=${BASE_BUILD_WAIT_S:-3600} legacy=${ARC_A_LEGACY_STALE_S:-3600}
    hard=$(_lxd_name "$tag-hardened-nothing-installed")
    # STATBUS-556: every installed base is the candidate's hardened base plus
    # an install. Copy its checkpoint (building it first when this is the
    # candidate's first base) instead of hardening another guest.
    if [ "$checkpoint" != hardened-nothing-installed ]; then
        _lxd_build_base_for_candidate "$tag" hardened-nothing-installed || return
    fi
    while :; do
        if _lxd_arc_a_has_checkpoint "$base"; then
            _lxd_mark "$base/checkpoint published by another job, reusing it"
            _lxd_build_base_for_candidate "$tag" "$checkpoint"
            return
        fi
        if ! _lxd_host lxc info "$base" >/dev/null 2>&1; then
            builder=$(_lxd_claim_builder) || return
            start=$(date +%s)
            if [ "$checkpoint" = hardened-nothing-installed ]; then
                if _lxd_harden_fresh_guest "$base" "$start" "$builder"; then return 0; fi
                [ "${LXD_BASE_OWNED_BY_THIS_BUILD:-0}" = 1 ] && return 1
            else
                _lxd_mark "copy $hard/checkpoint -> $base"
                if _lxd_host lxc copy "$hard/checkpoint" "$base" -c "user.statbus.builder=$builder" 2>/dev/null; then
                    LXD_BASE_OWNED_BY_THIS_BUILD=1
                    _lxd_install_candidate_base "$tag" "$checkpoint" "$base" "$channel"
                    return
                fi
            fi
            # Lost the race (another job created it): wait. Anything else
            # left no base: fail loud.
            _lxd_host lxc info "$base" >/dev/null 2>&1 || {
                echo "REFUSE: could not claim $base (create with builder config failed and nothing was created)" >&2; return 1; }
        else
            out=$(_lxd_host flock /root/fleet-run.lock bash -c "$_lxd_arc_a_reclaim_script" _ "$base" "$legacy" 2>/dev/null || true)
            case "$out" in deleted*) _lxd_mark "candidate base $base: $out"; continue ;; esac
        fi
        [ "$waited" -lt "$budget" ] || { echo "candidate base $base not ready within ${budget}s (builder $(_lxd_host lxc config get "$base" user.statbus.builder 2>/dev/null))" >&2; return 1; }
        sleep 15; waited=$((waited + 15))
    done
}
# _lxd_install_candidate_base <tag> <checkpoint> <base> <channel>: the claimed
# copy of the hardened checkpoint gets its install, then its checkpoint.
_lxd_install_candidate_base() {
    local tag=$1 checkpoint=$2 base=$3 channel=$4 start fixture host_staging
    _lxd_host lxc start "$base" || return
    _lxd_host lxc exec "$base" -- cloud-init status --wait || true
    local install_tag=${checkpoint#installed-}
    # review B3: a non-stable identity carries a "-pre" suffix (see
    # run-smoke.sh's prerelease checkpoint name) so it cannot collide with
    # the fault fleet's stable-named checkpoint of the SAME baseline tag.
    # Strip it before "-standalone" so the underlying release tag parses the
    # same as it always has.
    install_tag=${install_tag%-pre}
    install_tag=${install_tag%-standalone}
    [[ "$install_tag" =~ ^v[0-9]+\.[0-9]+\.[0-9]+(-rc\.[0-9]+)?$ ]] || candidate_ref_is_commit_label "$install_tag" || { echo "Invalid checkpoint $checkpoint" >&2; return 2; }
    fixture=$(mktemp "$LXD_LOG_DIR/s2-users-XXXXXX")
    printf '%s\n' '- email: test@statbus.org' '  password: test-install-password-2026' '  role: admin_user' '  display_name: Admin' > "$fixture"
    host_staging="/root/s2-users-${LXD_STAGE_ID}.yml"
    _lxd_upload "$fixture" "$host_staging" || return
    rm -f "$fixture"
    _lxd_push "$host_staging" "$base/home/statbus/users.yml"
    _lxd_host rm -f "$host_staging"
    _lxd_host lxc exec "$base" -- chown statbus:statbus /home/statbus/users.yml
    _lxd_host lxc exec "$base" -- bash -c 'printf "CADDY_DEPLOYMENT_MODE=standalone\nSITE_DOMAIN=statbus-test.local\nTLS_CERT_FILE=/data/custom-certs/domain.crt\nTLS_KEY_FILE=/data/custom-certs/domain.key\nDEPLOYMENT_SLOT_NAME=United Nations\nDEPLOYMENT_SLOT_CODE=un\nTRUST_GITHUB_USER=jhf\n" > /home/statbus/install-input.env; chown statbus:statbus /home/statbus/install-input.env; chmod 600 /home/statbus/install-input.env'
    start=$(date +%s)
    _lxd_mark "REAL tagged installer start $tag $base"
    local installer_url=https://statbus.org/install.sh
    local staging=STATBUS_HARNESS_CERT_STAGING=/home/statbus/harness-certs
    if candidate_ref_is_commit_label "$install_tag"; then
        # A commit (the candidate or a commit FROM) installs through that
        # commit's own install.sh --commit: its per-commit images, the same
        # answer file and certificate staging as the tagged installer below.
        local install_sha
        install_sha=$(git -C "$HARNESS_ROOT" rev-parse "$install_tag^{commit}") || { echo "Checkpoint commit $install_tag does not resolve" >&2; return 2; }
        _lxd_mark "commit $install_tag via its own install.sh --commit $install_sha"
        _lxd_host lxc exec "$base" -- sudo -i -u statbus bash -lc "set -o pipefail; curl -fsSL https://raw.githubusercontent.com/statisticsnorway/statbus/$install_sha/install.sh | env $staging STATBUS_ENV_CONFIG=/home/statbus/install-input.env STATBUS_USERS_FILE=/home/statbus/users.yml STATBUS_MIN_DISK_GB=5 GIT_NETWORK_MAX_ATTEMPTS=8 GIT_NETWORK_RETRY_DELAY_S=45 DOCKER_PULL_MAX_ATTEMPTS=5 DOCKER_PULL_RETRY_DELAY_S=30 bash -s -- --commit $install_sha --non-interactive" || { _lxd_mark "INSTALL FAILED $install_tag after $(($(date +%s)-start))s"; lxd_capture_failure "$base"; return 1; }
    elif [ "$install_tag" != "$tag" ]; then
        # A historical baseline is installed the way vm-bootstrap.sh's
        # install_statbus_at_sha release-tag path installs it: that release's
        # own sb-linux asset, a checkout at its tag, pre-placed .env.config /
        # .users.yml / certificates, then its own ./sb install. Feeding it the
        # CURRENT installer's answer file is not what history did: v2026.09.2
        # refuses TLS keys there ("STATBUS_ENV_CONFIG: extra key
        # TLS_CERT_FILE"), which failed this checkpoint at rc.08 and rc.09.
        _lxd_mark "historical target $install_tag via its own released sb (VM harness baseline path)"
        local script
        script=$(mktemp "$LXD_LOG_DIR/s2-baseline-XXXXXX")
        cat > "$script" <<SCRIPT
set -euo pipefail
for attempt in 1 2 3 4 5 6 7 8; do
    if curl -fsSL https://github.com/statisticsnorway/statbus/releases/download/$install_tag/sb-linux-amd64 -o ~/sb.tmp; then break; fi
    echo "GitHub sb-linux download retry \$attempt/8" >&2
    [ "\$attempt" -eq 8 ] && exit 1
    rm -f ~/sb.tmp; sleep 45
done
chmod +x ~/sb.tmp
for attempt in 1 2 3 4 5 6 7 8; do
    if git clone --quiet --depth 50 --branch $install_tag https://github.com/statisticsnorway/statbus.git ~/statbus; then break; fi
    echo "GitHub clone retry \$attempt/8" >&2
    [ "\$attempt" -eq 8 ] && exit 1
    rm -rf ~/statbus; sleep 45
done
mv ~/sb.tmp ~/statbus/sb
cd ~/statbus
install -d -m 0755 caddy/data/custom-certs
install -m 0644 ~/harness-certs/domain.crt caddy/data/custom-certs/domain.crt
install -m 0600 ~/harness-certs/domain.key caddy/data/custom-certs/domain.key
# STATBUS-431 (proven live TWICE: rc.01 and rc.02 smoke 0-happy-upgrade, runs
# 36851924215 and 36877708943, both "write maintenance flag ... permission
# denied"): this baseline pre-writes .env.config, so the historical
# installer's Configuration step is skipped — and since 2026-09-24/25 its
# Settings step is skipped on every fresh install too (Credentials generates
# .env first, making checkEnvDone true), and the only mkdir of these
# directories rode inside it. Docker then creates ~/statbus-maintenance as
# ROOT at compose up and the upgrader's maintenance-flag write fails
# in the OLD binary's pre-swap phase (PhaseOldSbUpgrading — the new binary
# only takes over after replaceBinaryOnDisk), so no candidate-side code can
# rescue this guest. Create both directories here as the statbus user,
# exactly as every pre-regression production box looks (dev/no/demo are all
# statbus-owned), so this base is fleet-faithful. The v2026.10+ Directories
# step makes this unnecessary for installs it performs itself; the harness
# guard stays until the gate has proven green with it.
# The baseline is a historical release, so its snapshot folder is the
# pre-STATBUS-574 ~/statbus-backups; the candidate under test moves it to
# ~/statbus-upgrade-snapshots (0-happy-upgrade asserts that).
install -d -m 0755 ~/statbus-maintenance
install -d -m 0755 ~/statbus-backups
# Same content as vm-bootstrap.sh's env-config fixture for a current-era box.
( umask 077; cat > .env.config <<'ENVCONFIG'
DEPLOYMENT_SLOT_NAME=United Nations
DEPLOYMENT_SLOT_CODE=un
DEPLOYMENT_SLOT_PORT_OFFSET=1
CADDY_DEPLOYMENT_MODE=standalone
SITE_DOMAIN=statbus-test.local
STATBUS_URL=https://statbus-test.local
BROWSER_REST_URL=https://statbus-test.local
SERVER_REST_URL=http://proxy:80
DEBUG=false
PUBLIC_DEBUG=false
TLS_CERT_FILE=/data/custom-certs/domain.crt
TLS_KEY_FILE=/data/custom-certs/domain.key
UPGRADE_CHANNEL=$channel
ENVCONFIG
)
cp ~/users.yml .users.yml
STATBUS_MIN_DISK_GB=5 ./sb install --non-interactive --trust-github-user jhf
SCRIPT
        _lxd_upload "$script" "/root/s2-baseline-${LXD_STAGE_ID}.sh"
        rm -f "$script"
        _lxd_push "/root/s2-baseline-${LXD_STAGE_ID}.sh" "$base/home/statbus/s2-baseline.sh"
        _lxd_host rm -f "/root/s2-baseline-${LXD_STAGE_ID}.sh"
        _lxd_host lxc exec "$base" -- chown statbus:statbus /home/statbus/s2-baseline.sh
        _lxd_host lxc exec "$base" -- sudo -i -u statbus bash /home/statbus/s2-baseline.sh || { _lxd_mark "INSTALL FAILED $install_tag after $(($(date +%s)-start))s"; lxd_capture_failure "$base"; return 1; }
    else
        _lxd_host lxc exec "$base" -- sudo -i -u statbus bash -lc "set -o pipefail; curl -fsSL $installer_url | env $staging STATBUS_INSTALL_VERSION=$install_tag STATBUS_ENV_CONFIG=/home/statbus/install-input.env STATBUS_USERS_FILE=/home/statbus/users.yml STATBUS_MIN_DISK_GB=5 GIT_NETWORK_MAX_ATTEMPTS=8 GIT_NETWORK_RETRY_DELAY_S=45 DOCKER_PULL_MAX_ATTEMPTS=5 DOCKER_PULL_RETRY_DELAY_S=30 bash -s -- --non-interactive" || { _lxd_mark "INSTALL FAILED $install_tag after $(($(date +%s)-start))s"; lxd_capture_failure "$base"; return 1; }
    fi
    _lxd_mark "installer complete $tag in $(($(date +%s)-start))s"
    _lxd_ready "$base"
    _lxd_host lxc exec "$base" -- sudo -i -u statbus bash -lc 'cd ~/statbus && ./sb --version && ./sb ps'
    start=$(date +%s)
    _lxd_host lxc stop "$base" || return
    # The channel lands before the checkpoint: the checkpoint is what waiting
    # jobs observe as ready, and they check the channel on reuse.
    _lxd_host lxc config set "$base" user.statbus.channel "$channel" || return
    _lxd_host lxc snapshot "$base" checkpoint || return
    _lxd_mark "snapshot $base/checkpoint $(($(date +%s)-start))s"
}
lxd_base_for_candidate() {
    local tag=$1 checkpoint=${2:-installed-$1-standalone} base rc
    # The demo layer sits on its parent installed checkpoint: build or reuse
    # the parent first, then the layer (STATBUS-517).
    if [[ "$checkpoint" == installed-*-standalone-demo ]]; then
        lxd_base_for_candidate "$tag" "${checkpoint%-demo}" || return
        lxd_demo_ensure "$tag" "${checkpoint%-demo}"
        return
    fi
    base=$(_lxd_name "$tag-$checkpoint")
    LXD_BASE_OWNED_BY_THIS_BUILD=0
    if _lxd_build_base_for_candidate "$tag" "$checkpoint"; then
        return 0
    else
        rc=$?
    fi
    if [ "$LXD_BASE_OWNED_BY_THIS_BUILD" = 1 ]; then
        _lxd_mark "base build failed: stopping incomplete $base (preserving for inspection)"
        _lxd_host lxc stop "$base" --force || _lxd_mark "WARNING: failed to stop incomplete $base"
    fi
    return "$rc"
}
lxd_fork() {
    local tag=$1 scenario=$2 base name checkpoint provenance
    checkpoint=$(lxd_checkpoint_for_scenario "$scenario") || return
    [[ "$LXD_FORK_PREFIX" =~ ^[a-z][a-z0-9-]{0,12}$ ]] || return 2
    base=$(_lxd_checkpoint_base "$tag" "$checkpoint"); name="$LXD_FORK_PREFIX-${tag//[^a-zA-Z0-9-]/-}-${scenario//[^a-zA-Z0-9-]/-}"
    [[ "$scenario" =~ ^[a-zA-Z0-9-]+$ ]] || return 2
    provenance=$(_lxd_host lxc config get "$base" user.statbus.candidate 2>/dev/null || true)
    if [ -n "$provenance" ] && [ "$provenance" != "$tag" ]; then
        echo "REFUSE: $base/checkpoint carries provenance candidate=$provenance, expected $tag" >&2
        return 1
    fi
    if [ -n "$provenance" ]; then
        _lxd_mark "$base/checkpoint provenance: candidate=$provenance producer=$(_lxd_host lxc config get "$base" user.statbus.producer 2>/dev/null || echo unknown) run_id=$(_lxd_host lxc config get "$base" user.statbus.run_id 2>/dev/null || echo unknown)"
    fi
    _lxd_fork_from_base "$base" "$name" "$checkpoint" || return
    # The fork already holds what the scenario's first steps would build:
    # its own consumers skip exactly that work once (STATBUS-517).
    #  - installed-<candidate>: the scenario's first clean candidate install
    #    (install_statbus_in_vm / install_statbus_at_sha consume it).
    #  - *-demo: the demo dataset (populate_with_demo_data consumes it).
    if [ "$checkpoint" = "installed-$tag-standalone" ]; then
        LXD_CANDIDATE_PREINSTALLED=1
        _lxd_mark "$name starts from the installed candidate; its first install is the checkpoint's"
    fi
    if [[ "$checkpoint" == *-demo ]]; then
        HARNESS_DEMO_PRELOADED=1
        _lxd_mark "$name starts with the demo dataset loaded"
    fi
}
# _lxd_checkpoint_base <tag> <checkpoint> -> the base instance holding that
# checkpoint. A demo layer drops "-standalone" so the name stays within LXD's
# 63-character limit (s2-base-<tag>-installed-<release>-demo).
_lxd_checkpoint_base() {
    local tag=$1 checkpoint=$2
    if [[ "$checkpoint" == installed-*-standalone-demo ]]; then
        _lxd_name "$tag-${checkpoint%-standalone-demo}-demo"
    else
        _lxd_name "$tag-$checkpoint"
    fi
}
# lxd_demo_ensure <tag> <parent-checkpoint>: build (or wait for another job to
# build) the demo layer on top of an installed checkpoint: the parent forked,
# populate_with_demo_data run once with the worker drained, then snapshotted.
# Every test that needs data forks it instead of loading the dataset itself
# (STATBUS-517). Claim and stale-builder recovery are arc A's: one atomic
# `lxc copy -c user.statbus.builder=...`, the host-locked reclaim script.
lxd_demo_ensure() {
    local tag=$1 parent=$2 base parent_base waited=0 budget=${DEMO_BUILD_WAIT_S:-2400} legacy=${ARC_A_LEGACY_STALE_S:-3600} out builder
    [[ "$parent" == installed-*-standalone ]] || { echo "Invalid demo parent checkpoint: $parent" >&2; return 2; }
    base=$(_lxd_checkpoint_base "$tag" "$parent-demo")
    parent_base=$(_lxd_name "$tag-$parent")
    _lxd_arc_a_has_checkpoint "$parent_base" || { echo "No checkpoint $parent_base/checkpoint to build the demo layer from" >&2; return 1; }
    while :; do
        if _lxd_arc_a_has_checkpoint "$base"; then
            [ "$(_lxd_host lxc config get "$base" user.statbus.demo_parent)" = "$parent_base" ] || {
                echo "REFUSE: $base/checkpoint was built from $(_lxd_host lxc config get "$base" user.statbus.demo_parent), expected $parent_base" >&2; return 1; }
            _lxd_mark "$base/checkpoint exists, reusing demo layer"
            return 0
        fi
        if ! _lxd_host lxc info "$base" >/dev/null 2>&1; then
            builder=$(_lxd_claim_builder) || return
            if _lxd_host lxc copy "$parent_base/checkpoint" "$base" -c "user.statbus.builder=$builder" 2>/dev/null; then
                _lxd_demo_build "$tag" "$base" "$parent_base" && return 0
                _lxd_host lxc delete "$base" --force || true
                return 1
            fi
            _lxd_host lxc info "$base" >/dev/null 2>&1 || {
                echo "REFUSE: could not claim $base (lxc copy with builder config failed and nothing was created)" >&2; return 1; }
        else
            out=$(_lxd_host flock /root/fleet-run.lock bash -c "$_lxd_arc_a_reclaim_script" _ "$base" "$legacy" 2>/dev/null || true)
            case "$out" in deleted*) _lxd_mark "demo base $base: $out";; esac
        fi
        [ "$waited" -lt "$budget" ] || { echo "demo base $base not ready within ${budget}s" >&2; return 1; }
        sleep 15; waited=$((waited + 15))
    done
}
_lxd_demo_build() {
    local tag=$1 base=$2 parent_base=$3 saved_vm=${VM_NAME:-} saved_ip=${VM_IP:-} rc=0 start
    start=$(date +%s)
    _lxd_host lxc start "$base" || return
    _lxd_host lxc exec "$base" -- cloud-init status --wait || true
    VM_NAME=$base
    _lxd_ready "$base" || rc=$?
    if [ "$rc" -eq 0 ]; then
        # shellcheck source=data-helpers.sh
        source "$HARNESS_LIB_DIR/data-helpers.sh"
        HARNESS_DEMO_PRELOADED=0 populate_with_demo_data "$base" || rc=$?
    fi
    VM_NAME=$saved_vm VM_IP=$saved_ip
    [ "$rc" -eq 0 ] || { lxd_capture_failure "$base"; return "$rc"; }
    _lxd_host lxc stop "$base" || return
    # The checkpoint is the readiness publication observed by demo readers and
    # reclaim. Write its complete identity first so the snapshot and its forks
    # inherit the same provenance as the base. Before publication, a failed
    # builder remains unsnapshotted and follows the bounded ownership reclaim.
    _lxd_host lxc config set "$base" user.statbus.demo_parent "$parent_base" || return
    _lxd_host lxc config set "$base" user.statbus.candidate "$tag" || return
    _lxd_host lxc config set "$base" user.statbus.producer demo || return
    _lxd_host lxc config set "$base" user.statbus.run_id "${GITHUB_RUN_ID:-manual}" || return
    _lxd_host lxc snapshot "$base" checkpoint || return
    _lxd_mark "demo layer $base/checkpoint built from $parent_base in $(($(date +%s)-start))s"
}
# _lxd_fork_from_base <base> <name> <checkpoint-kind> [storage-pool] — the
# mechanical half of lxd_fork (copy checkpoint -> boot -> ready), factored
# out so bootstrap_install_test_vm's arc path (which has no scenario file to
# resolve a base/name from) can drive the exact same guest-boot sequence
# directly. checkpoint-kind is "hardened-nothing-installed" or anything else
# (installed base); only that distinction changes what happens after boot.
# storage-pool (optional): forks the copy onto a NAMED pool instead of the
# base's own pool (`lxc copy --storage`). Used by un-park-to-completion's
# bounded arc-fill pool (STATBUS-425 M3a, plan review §1d risk 2) so that
# arc's deliberate fallocate-to-near-full can never starve statbus-test's
# shared free space for every other concurrent fork - statfs inside a guest
# reports only ITS OWN pool's size, never the fleet-wide total.
_lxd_fork_from_base() {
    local base=$1 name=$2 checkpoint=$3 pool=${4:-} start
    # Provenance is a forensic log, not a hard gate here (M4 wires an
    # orchestrator-dispatch flag that refuses a fleet/arc self-build; this is
    # the read half, landed with the write half in lxd_snapshot_installed).
    # A base with no provenance key predates this or was built by the
    # fallback path (_lxd_build_base_for_candidate) - expected and not an error.
    _lxd_host lxc info "$base" | grep -qE '^\| checkpoint +\|' || { echo "No checkpoint $base/checkpoint" >&2; return 1; }
    if _lxd_host lxc info "$name" >/dev/null 2>&1; then echo "REFUSE: $name exists. Reset explicitly first." >&2; return 1; fi
    start=$(date +%s)
    if [ -n "$pool" ]; then
        [[ "$pool" =~ ^[a-z][a-z0-9-]{0,30}$ ]] || { echo "Invalid storage pool: $pool" >&2; return 2; }
        _lxd_host lxc copy "$base/checkpoint" "$name" --storage "$pool"
    else
        _lxd_host lxc copy "$base/checkpoint" "$name"
    fi
    VM_NAME=$name; LXD_OWNED_BY_THIS_RUN=1
    _lxd_mark "copy $base/checkpoint -> $name $(($(date +%s)-start))s"
    start=$(date +%s); _lxd_host lxc start "$name"
    _lxd_host lxc exec "$name" -- cloud-init status --wait
    # First boot's cloud-init rewrites ubuntu.sources back to archive/security
    # hosts, while hardening's package indexes came from mirrors.edge.kernel.org.
    # apt-get update -qq alone left a stale binary pkgcache containing only
    # Docker packages. Restore the mirror, invalidate it, and require Apache.
    # Scenarios that install a package in the fork (apache2, expect) need a fresh index. One outside
    # mirror must not stop every fork: each source gets a bounded attempt, and when the kernel.org
    # mirror is unreachable (runs 50439105668, 50443979892: IPv6 unreachable, IPv4 refused) the
    # Ubuntu archive is tried over IPv4. The error names every mirror tried.
    _lxd_host lxc exec "$name" -- bash -c 'set -e
src=/etc/apt/sources.list.d/ubuntu.sources
opts="-o Acquire::http::Timeout=20 -o Acquire::https::Timeout=20 -o Acquire::Retries=2"
refresh() { apt-get update -qq $opts "$@" 2>&1 | tee /tmp/apt-update.log; ! grep -qE "^(W: Failed to fetch|E: )" /tmp/apt-update.log; }
sed -i -e "s#http://archive.ubuntu.com/ubuntu#https://mirrors.edge.kernel.org/ubuntu#g" -e "s#http://security.ubuntu.com/ubuntu#https://mirrors.edge.kernel.org/ubuntu#g" "$src"
if ! refresh; then
    echo "apt: mirrors.edge.kernel.org unreachable; trying archive.ubuntu.com and security.ubuntu.com over IPv4" >&2
    sed -i -e "s#https://mirrors.edge.kernel.org/ubuntu#http://archive.ubuntu.com/ubuntu#g" "$src"
    echo "Acquire::ForceIPv4 \"true\";" > /etc/apt/apt.conf.d/99statbus-harness-ipv4
    refresh || { echo "REFUSE: no package index from mirrors.edge.kernel.org or archive.ubuntu.com (IPv4)" >&2; exit 1; }
fi
rm -f /var/cache/apt/pkgcache.bin /var/cache/apt/srcpkgcache.bin
apt-cache show apache2 >/dev/null'
    # Earlier prototype snapshots wrote /run/user/0 by expanding $(id -u) as
    # root. Append the actual statbus UID so nested login shells reach its bus.
    _lxd_host lxc exec "$name" -- bash -c 'echo "export XDG_RUNTIME_DIR=/run/user/1001" >> /home/statbus/.profile'
    # A scenario owns the fork: the system's own package upgrades must not restart
    # systemd, containerd or the resolver while StatBus installs (83j2ya). The hardened
    # base installs unattended-upgrades (ops/setup-ubuntu-lts.sh) and every fork is a
    # fresh boot, so its apt timers fire early. Stop them, and wait out an upgrade that
    # already started, bounded, so the scenario begins on a quiet system. An upgrade in
    # progress is apt-daily-upgrade.service (which runs unattended-upgrade) or
    # apt-daily.service being active; unattended-upgrades.service itself is only the
    # always-running shutdown helper, so a process-name match would wait on it for good.
    # shellcheck disable=SC2016 # Expanded by the guest's bash, not here.
    _lxd_host lxc exec "$name" -- bash -c 'systemctl stop apt-daily.timer apt-daily-upgrade.timer 2>/dev/null || true; for i in $(seq 1 300); do systemctl is-active --quiet apt-daily-upgrade.service apt-daily.service || exit 0; sleep 1; done; echo "unattended upgrade still running after 300 s" >&2; exit 1' \
        || { echo "REFUSE: $name still runs a package upgrade after 300 s; a scenario must start on a quiet system" >&2; return 1; }
    _lxd_mark "$name apt timers held, no unattended upgrade running"
    if [ "$checkpoint" = hardened-nothing-installed ]; then
        local i
        for ((i=0;i<90;i++)); do
            VM_IP=$(_lxd_guest_ip "$name" 2>/dev/null || true)
            [ -n "$VM_IP" ] && break
            sleep 1
        done
        [ -n "$VM_IP" ] || { echo "No guest IP for $name" >&2; return 1; }
        _lxd_prepare_fresh_answers
        _lxd_mark "$name fresh boot IP $VM_IP"
    else
        _lxd_ready "$name"
        _lxd_host lxc exec "$name" -- bash -c 'cp /home/statbus/statbus/.env.config /home/statbus/env-config; chown statbus:statbus /home/statbus/env-config; chmod 0600 /home/statbus/env-config; ln -sfn /home/statbus/env-config /tmp/env-config; ln -sfn /home/statbus/users.yml /tmp/users.yml'
    fi
    _lxd_mark "boot/readiness $name $(($(date +%s)-start))s"
}
lxd_capture_failure() {
    local name=$1 out
    out="$LXD_LOG_DIR/lxd-$1-failure-$(date -u +%Y%m%dT%H%M%S).log"
    _lxd_mark "capture $name -> $out"
    {
        # NEVER drop the head of the install log. The failure REASON is written
        # early (progress lines, the rollback's own "... failed: <reason>"), while
        # the tail carries only the aftermath. The old `tail -100` threw away the
        # one line we needed to diagnose rc.01's scheduled source-identity wedge,
        # and the upgrader's own journal was cut to 100 lines for the same
        # reason. Capture in full (parity with vm-bootstrap.sh's capture_file); if
        # a log is ever genuinely enormous, keep BOTH ends behind an explicit,
        # quantified marker so nothing disappears silently (owner ruling 2026-10-15).
        #
        # No shell expansion inside the guest: `sudo -i` re-escapes every
        # character of its command EXCEPT `$` (sudo(8), -i), so any `$...` is
        # expanded by the login shell BEFORE `cd ~/statbus` runs. rc.02's capture
        # computed the line count in the wrong directory, printed "has  lines"
        # with "[: : integer expected", and fell into the head/tail branch. Each
        # step below is therefore a fixed argv run in the right directory; the
        # line count and the cap decision are made HERE, on the runner.
        local install_log=/home/statbus/statbus/tmp/install-last-run-output.txt total
        total=$(_lxd_host lxc exec "$name" -- wc -l "$install_log" 2>/dev/null | awk '{print $1}')
        if ! [[ "$total" =~ ^[0-9]+$ ]]; then
            echo "[capture] $install_log is absent or unreadable"
        elif [ "$total" -le 20000 ]; then
            _lxd_host lxc exec "$name" -- cat "$install_log" || true
        else
            echo "[capture] $install_log has $total lines; head 10000 and tail 10000 follow, middle omitted by this cap"
            _lxd_host lxc exec "$name" -- head -n 10000 "$install_log" || true
            echo "[capture] ---- middle omitted: $((total-20000)) lines ----"
            _lxd_host lxc exec "$name" -- tail -n 10000 "$install_log" || true
        fi
        _lxd_host lxc exec "$name" -- sudo -i -u statbus bash -lc 'cd ~/statbus && docker compose --profile all ps; docker compose --profile all logs --tail 500' || true
        # Container ID, image and creation time answer "was the container
        # RECREATED (new ID/CreatedAt) or merely restarted" from the artifact
        # alone, without a live box to inspect (STATBUS-425 review §1h,
        # tmp/crollback-rc16-rootcause.md: only install logs were uploaded,
        # so this exact question was unanswerable after the fact).
        _lxd_host lxc exec "$name" -- docker ps -a --format '{{.ID}} {{.Image}} {{.Names}} {{.CreatedAt}} {{.Status}}' || true
        _lxd_host lxc exec "$name" -- journalctl --no-pager -n 1000 -u docker || true
        # The statbus user's units (the upgrader above all). As root,
        # `journalctl --user` reads ROOT's user journal and printed "-- No
        # entries --" in rc.03's operator capture, so the one actor that failed
        # the candidate row left no trace. Read the system journal by UID.
        echo "[capture] ==== statbus user units (system journal, _UID=1001) ===="
        _lxd_host lxc exec "$name" -- journalctl --no-pager -n 5000 _UID=1001 || true
        # The fork's own system services that can restart systemd, containerd or the
        # resolver under a scenario (83j2ya: rc.01's fleet lost DNS at 127.0.0.53 and
        # containerd at once, 1.5 min after boot, with no StatBus cause in view).
        echo "[capture] ==== system services that restart others (apt, unattended-upgrades, needrestart, resolved, containerd) ===="
        _lxd_host lxc exec "$name" -- journalctl --no-pager -n 3000 -u apt-daily.service -u apt-daily-upgrade.service -u unattended-upgrades.service -u systemd-resolved.service -u containerd.service -u snapd.service || true
        _lxd_host lxc exec "$name" -- bash -c 'tail -n 200 /var/log/unattended-upgrades/unattended-upgrades.log /var/log/apt/history.log 2>/dev/null' || true
        # The rows and every transition, with the actor that wrote it: this is
        # what says WHO moved a row, independently of any log line.
        echo "[capture] ==== public.upgrade and upgrade_state_log ===="
        _lxd_host lxc exec "$name" -- sudo -i -u statbus bash -lc 'cd ~/statbus && ./sb psql -c "SELECT id, commit_version, left(commit_sha, 12) AS sha, state, scheduled_at, started_at, completed_at, superseded_at, recovery_parked_at, backup_path, error FROM public.upgrade ORDER BY id" -c "SELECT l.id, l.upgrade_id, l.old_state, l.new_state, l.actor, l.actor_source, l.application_name, l.backend_pid, l.logged_at, left(l.query, 160) AS query FROM public.upgrade_state_log AS l ORDER BY l.id"' || true
        # Every guest log the scenario registered, whole (fixed argv, no guest
        # shell expansion). This is where a scenario's own failure reason lives.
        local entry label path
        for entry in "${LXD_REGISTERED_LOGS[@]+"${LXD_REGISTERED_LOGS[@]}"}"; do
            label=${entry%%|*}; path=${entry#*|}
            echo "[capture] ==== registered guest log: $label $path ===="
            # A scenario may register a runner-side log (its watcher writes
            # under HARNESS_ROOT): read that locally, a guest path in the guest.
            if [ -n "${HARNESS_ROOT:-}" ] && [[ "$path" == "$HARNESS_ROOT"/* ]]; then
                cat "$path" || echo "[capture] $path is absent or unreadable"
            else
                _lxd_host lxc exec "$name" -- cat "$path" || echo "[capture] $path is absent or unreadable"
            fi
        done
    } > "$out" 2>&1
    echo "$out"
}
lxd_reset() {
    local tag=$1 scenario=$2 name="$LXD_FORK_PREFIX-${1//[^a-zA-Z0-9-]/-}-${2//[^a-zA-Z0-9-]/-}" start
    if _lxd_host lxc info "$name" >/dev/null 2>&1; then
        start=$(date +%s); _lxd_host lxc delete "$name" --force
        _lxd_mark "delete $name $(($(date +%s)-start))s"
    fi
    lxd_fork "$tag" "$scenario"
}
lxd_snapshot_installed() {
    local tag=$1 name=$2 base run_id live fork_prefix_pattern
    [ "$tag" = "$LXD_CANDIDATE" ] || return 2
    [ "$name" = "$VM_NAME" ] && [ "${LXD_OWNED_BY_THIS_RUN:-0}" = 1 ] || return 2
    run_id=${GITHUB_RUN_ID:-manual}
    [[ "$run_id" =~ ^[a-zA-Z0-9._-]+$ ]] || return 2
    base=$(_lxd_name "$tag-installed-$tag-standalone")
    fork_prefix_pattern="$LXD_FORK_PREFIX-${tag//[^a-zA-Z0-9-]/-}-"
    # Rerun-safe: a `gh run rerun` of an infra flake must not be permanently
    # stuck behind "base already exists" until a human deletes it by hand
    # (review §1a.3). Serialize the check-and-replace under the same host
    # flock the pruning path uses, and only ever replace a base that has a
    # live fork of THIS candidate currently RUNNING OTHER than the caller's
    # own source fork ($name): lxd_snapshot_installed is called WHILE its own
    # fork is running by design (it copies the running fork, see below), so
    # without excluding self the probe always finds at least $name RUNNING
    # and permanently refuses every rerun, including the very first attempt
    # (review §B2: verified live against a real running fork, not just
    # offline — the probe subshell's own stdout, not the `calls` mock array,
    # is what a caller observes, since command substitution runs in a
    # subshell bash arrays cannot see into).
    live=$(_lxd_host flock /root/fleet-run.lock bash -c '
set -euo pipefail
base=$1 prefix=$2 self=$3
if lxc info "$base" >/dev/null 2>&1; then
    running=$(lxc list -c n,s --format csv | awk -F, -v p="$prefix" -v self="$self" "\$1!=self && index(\$1,p)==1 && \$2==\"RUNNING\" {print \$1}")
    if [ -n "$running" ]; then
        printf "%s\n" "$running"
    else
        lxc delete "$base" --force
    fi
fi
' _ "$base" "$fork_prefix_pattern" "$name") || return
    if [ -n "$live" ]; then
        echo "REFUSE: smoke checkpoint $base already exists and live forks of $tag are still RUNNING (will not replace): $live" >&2
        return 1
    fi
    # Copy the RUNNING fork, never stop-then-start it: `/tmp` is tmpfs on these
    # guests (systemd tmp.mount), so a restart would wipe /tmp/env-config
    # before the scenario's separate Phase 2 (operator tuning) reads it back.
    # `lxc copy` of a running instance produces an independent stopped copy
    # without touching the source's live filesystem or process state.
    _lxd_ready "$name" || return
    _lxd_host lxc copy "$name" "$base" || return
    # Snapshot as "checkpoint-pending", NOT "checkpoint": this call runs
    # before the scenario's Phase 2 (operator tuning) assertions, so if Phase
    # 2 fails after this point a real checkpoint must not already exist for a
    # RED smoke run (review §1a.2). lxd_promote_checkpoint renames pending ->
    # checkpoint as literally the scenario's last act, after every assertion
    # has passed. lxd_fork and lxd_base_for_candidate only ever look for a
    # snapshot named "checkpoint" (see their grep), so a pending-only base is
    # invisible to every fork/reuse path until promoted.
    _lxd_host lxc snapshot "$base" checkpoint-pending || return
    _lxd_host lxc config set "$base" user.statbus.candidate "$tag" || return
    _lxd_host lxc config set "$base" user.statbus.producer smoke || return
    _lxd_host lxc config set "$base" user.statbus.run_id "$run_id" || return
    _lxd_mark "smoke created $base/checkpoint-pending from real install $name (source left running)"
}
# Called as the scenario's LAST act, after every Phase 2 assertion has
# passed. Turns a provisional checkpoint into the one forks/base-reuse will
# actually see. A scenario that fails after lxd_snapshot_installed but before
# this call leaves only checkpoint-pending: no fork accepts it, and the next
# attempt's rerun-safe replace (above) cleans it up.
lxd_promote_checkpoint() {
    local tag=$1 base
    [ "$tag" = "$LXD_CANDIDATE" ] || return 2
    base=$(_lxd_name "$tag-installed-$tag-standalone")
    _lxd_host lxc info "$base" | grep -qE '^\| checkpoint-pending +\|' || {
        echo "REFUSE: $base has no checkpoint-pending snapshot to promote" >&2
        return 1
    }
    _lxd_host lxc rename "$base/checkpoint-pending" "$base/checkpoint" || return
    _lxd_mark "smoke promoted $base/checkpoint-pending -> checkpoint"
}
# VM-harness-compatible shims for direct scenario commands.
#
# STATBUS-425 M4: exact-SHA arc A checkpoints. An arc's A is NOT smoke's
# installed-<candidate>-standalone: that one is installed by the tagged
# installer, so A would be recorded release_status='prerelease', and the 4th
# ./sb install would then supersede B's terminal 'failed' row (M3b:
# rollback-pair-terminal, restore-broke-reattempt). The arcs' A is the
# per-commit / historical-release install install_statbus_at_sha performs. It is
# built ONCE per exact commit on top of smoke's hardened-nothing-installed
# checkpoint (same function, same bytes as the per-arc install) and every arc
# forks it. Identity is the FULL commit sha (provenance a_sha, re-verified in
# the guest after every fork), never a tag name.
_lxd_arc_a_base() {
    local tag=$1 sha=$2
    [[ "$sha" =~ ^[a-f0-9]{40}$ ]] || return 2
    _lxd_name "$tag-arc-a-${sha:0:12}"
}
_lxd_arc_a_has_checkpoint() { _lxd_host lxc info "$1" 2>/dev/null | grep -qE '^\| checkpoint +\|'; }
# Build (or wait for another arc job to build) the A checkpoint for SHA.
# Remote reclaim of a half-built A base, run on the HOST under the same
# /root/fleet-run.lock every other catalog mutation uses, so the decision and
# the delete are one atomic step (the check is repeated under the lock):
#   - checkpoint exists           -> keep
#   - builder key set             -> delete only if that builder's marker is gone
#   - builder key EMPTY (legacy   -> delete only if the base is older than
#     base, or a claim that died     $2 seconds (Created: from lxc info, the
#     before its config landed)      host is the authority); a fresh one is
#                                    someone mid-claim: keep and wait
_lxd_arc_a_reclaim_script='
set -euo pipefail
base=$1; min_age=$2; act=${FLEET_ACTIVE_DIR:-/root/fleet-active}
lxc info "$base" >/dev/null 2>&1 || { echo gone; exit 0; }
if lxc info "$base" | grep -qE "^\| checkpoint +\|"; then echo keep-ready; exit 0; fi
builder=$(lxc config get "$base" user.statbus.builder 2>/dev/null || true)
if [ -n "$builder" ]; then
    if [ -e "$act/$builder" ]; then echo keep-builder-alive; exit 0; fi
    lxc delete "$base" --force; echo "deleted builder-gone $builder"; exit 0
fi
created=$(lxc info "$base" | sed -n "s/^Created: //p" | head -n1)
epoch=$(date -u -d "$created" +%s 2>/dev/null || true)
[[ "$epoch" =~ ^[0-9]+$ ]] || { echo "keep-unparseable-age"; exit 0; }
now=${FLEET_NOW:-$(date +%s)}
if [ $((now - epoch)) -ge "$min_age" ]; then lxc delete "$base" --force; echo "deleted no-builder-stale"; else echo "keep-no-builder-fresh"; fi
'
lxd_arc_a_ensure() {
    local tag=$1 sha=$2 base hard out waited=0 budget=${ARC_A_BUILD_WAIT_S:-2400} legacy=${ARC_A_LEGACY_STALE_S:-3600}
    _lxd_claim_builder >/dev/null || return
    base=$(_lxd_arc_a_base "$tag" "$sha") || return
    hard=$(_lxd_name "$tag-hardened-nothing-installed")
    _lxd_arc_a_has_checkpoint "$hard" || { echo "No checkpoint $hard/checkpoint (smoke's hardened base) to build arc A from" >&2; return 1; }
    while :; do
        if _lxd_arc_a_has_checkpoint "$base"; then
            [ "$(_lxd_host lxc config get "$base" user.statbus.a_sha)" = "$sha" ] || {
                echo "REFUSE: $base/checkpoint carries a_sha=$(_lxd_host lxc config get "$base" user.statbus.a_sha), expected $sha" >&2; return 1; }
            return 0
        fi
        if ! _lxd_host lxc info "$base" >/dev/null 2>&1; then
            # ONE atomic step: lxc copy refuses an existing name, so exactly one
            # job wins, and the builder key lands WITH the instance. There is no
            # window where the base exists without its owner, and a copy that
            # cannot apply the config creates nothing.
            if _lxd_host lxc copy "$hard/checkpoint" "$base" -c "user.statbus.builder=$LXD_MARKER_ID" 2>/dev/null; then
                _lxd_arc_a_build "$tag" "$sha" "$base" && return 0
                _lxd_host lxc delete "$base" --force || true
                return 1
            fi
            # Lost a race (someone else created it) -> loop and wait. Anything
            # else (config rejected, host error) leaves no base: fail loud.
            _lxd_host lxc info "$base" >/dev/null 2>&1 || {
                echo "REFUSE: could not claim $base (lxc copy with builder config failed and nothing was created)" >&2; return 1; }
        else
            out=$(_lxd_host flock /root/fleet-run.lock bash -c "$_lxd_arc_a_reclaim_script" _ "$base" "$legacy" 2>/dev/null || true)
            case "$out" in deleted*) _lxd_mark "arc A base $base: $out";; esac
        fi
        [ "$waited" -lt "$budget" ] || { echo "arc A base $base not ready within ${budget}s" >&2; return 1; }
        sleep 15; waited=$((waited + 15))
    done
}
_lxd_arc_a_build() {
    local tag=$1 sha=$2 base=$3 saved_vm=${VM_NAME:-} saved_ip=${VM_IP:-} saved_own=${LXD_OWNED_BY_THIS_RUN:-0} rc=0 i
    _lxd_host lxc start "$base" || return
    for ((i=0;i<90;i++)); do VM_IP=$(_lxd_guest_ip "$base" 2>/dev/null || true); [ -n "$VM_IP" ] && break; sleep 1; done
    [ -n "$VM_IP" ] || { echo "No guest IP for $base" >&2; return 1; }
    VM_NAME=$base
    _lxd_host lxc exec "$base" -- cloud-init status --wait || true
    _lxd_host lxc exec "$base" -- bash -c 'echo "export XDG_RUNTIME_DIR=/run/user/1001" >> /home/statbus/.profile'
    _lxd_prepare_fresh_answers || rc=$?
    [ "$rc" -ne 0 ] || install_statbus_at_sha "$base" "$sha" || rc=$?
    if [ "$rc" -eq 0 ]; then
        _lxd_ready "$base" || rc=$?
    fi
    if [ "$rc" -eq 0 ]; then
        _lxd_arc_a_verify_head "$base" "$sha" || rc=$?
    fi
    VM_NAME=$saved_vm VM_IP=$saved_ip LXD_OWNED_BY_THIS_RUN=$saved_own
    [ "$rc" -eq 0 ] || return "$rc"
    _lxd_host lxc stop "$base" || return
    _lxd_host lxc snapshot "$base" checkpoint || return
    _lxd_host lxc config set "$base" user.statbus.a_sha "$sha" || return
    _lxd_host lxc config set "$base" user.statbus.candidate "$tag" || return
    _lxd_host lxc config set "$base" user.statbus.producer arc-a || return
    _lxd_host lxc config set "$base" user.statbus.run_id "${GITHUB_RUN_ID:-manual}" || return
    _lxd_mark "arc A checkpoint $base/checkpoint built for ${sha:0:12}"
}
# Hard identity check: the guest's checkout is EXACTLY the commit the arc asked for.
_lxd_arc_a_verify_head() {
    local name=$1 sha=$2 head
    head=$(_lxd_host lxc exec "$name" -- sudo -i -u statbus git -C /home/statbus/statbus rev-parse HEAD | tr -d '[:space:]')
    [ "$head" = "$sha" ] || { echo "REFUSE: $name checkout HEAD=$head, arc A requires $sha" >&2; return 1; }
}
# Which checkpoint is arc A forked from? Pure: candidate commit -> smoke's
# installed checkpoint, any other full sha -> its exact-SHA checkpoint.
_lxd_arc_a_kind() {
    local tag=$1 sha=$2 cand
    [[ "$sha" =~ ^[a-f0-9]{40}$ ]] || return 2
    cand=$(git -C "$HARNESS_ROOT" rev-parse "$tag^{commit}") || return
    if [ "$sha" = "$cand" ]; then echo smoke; else echo pin; fi
}
# Smoke's checkpoint must exist and be smoke's for THIS candidate. Never built here.
_lxd_arc_a_check_smoke_base() {
    local tag=$1 base=$2 prov producer
    _lxd_arc_a_has_checkpoint "$base" || {
        echo "REFUSE: no smoke checkpoint $base/checkpoint. Arcs fork smoke's installed candidate; they never reinstall A from a pristine base. Run/repair 0-happy-install for $tag first." >&2; return 1; }
    prov=$(_lxd_host lxc config get "$base" user.statbus.candidate 2>/dev/null || true)
    producer=$(_lxd_host lxc config get "$base" user.statbus.producer 2>/dev/null || true)
    { [ "$prov" = "$tag" ] && [ "$producer" = smoke ]; } || {
        echo "REFUSE: $base/checkpoint is not smoke's proven checkpoint for $tag (candidate='$prov' producer='$producer')" >&2; return 1; }
}
# The fork's per-job GITHUB_TOKEN goes INTO the complete .env.credentials the
# installer wrote (secrets, DB identity keys intact); create-only if absent.
_lxd_arc_a_merge_token() {
    local name=$1
    [ -n "${GITHUB_TOKEN:-}" ] || return 0
    _lxd_host lxc exec "$name" -- sudo -i -u statbus env "T=$GITHUB_TOKEN" bash -c 'cd ~/statbus && test -s .env.credentials && ./sb dotenv -f .env.credentials set GITHUB_TOKEN "$T" >/dev/null && grep -q "^GITHUB_TOKEN=" .env.credentials'
}
# arc_prepare_box (arc-helpers.sh) calls bootstrap_install_test_vm "$VM_NAME" ""
# — the VM harness's no-version contract: provision only, install happens
# separately via install_statbus_at_sha (below). Arc VM names (statbus-arc-*)
# never carry the statbus-recovery- prefix scenarios use, and have no backing
# scenario/<name>.sh file for lxd_checkpoint_for_scenario to resolve — the
# original shim below (unconditional ${1##statbus-recovery-} + scenario-slug
# fork) silently broke every arc (STATBUS-425 M3a review finding).
#
# STATBUS-425 round-3 C3 (found live, not offline: run-forks.sh v2026.09.3-rc.17
# on this branch's backend hit "Invalid instance name ... Name must be 1-63
# characters long" for 5-install-bool-text-regression and
# 5-install-database-route-interrupted): "$2 empty" is NOT a reliable
# arc-vs-scenario discriminator. INSTALL_VERSION="${INSTALL_VERSION:-}" is a
# perfectly ordinary SCENARIO default (5-install-bool-text-regression,
# 5-install-stage-{b,c,d,e}, and three scenarios literally pass "" as $2:
# 5-install-orphaned-db-volume-credentials, 5-install-proxy-never-started,
# 5-install-database-route-interrupted) — every one of those hit the arc
# branch by accident, stripped a nonexistent "statbus-arc-" prefix from its
# real statbus-recovery-* name (a no-op strip, since the prefix does not
# match), and forked under an oversized, doubly-prefixed instance name
# ("s2-<candidate>-arc-statbus-recovery-<slug>", consistently >63 chars for
# any slug of ordinary length) — never a scenario resolution problem, an LXD
# instance-name-length problem that surfaced as instance creation refusing
# outright. Every scenario file's own $1 default is statbus-recovery-*
# (24/24, verified exhaustively) and every arc file's is statbus-arc-*
# (35/35, verified exhaustively) — these are the caller's OWN declared
# identity (run-forks.sh passes exactly "statbus-recovery-$slug" as $1,
# arc_prepare_box passes the arc's own $VM_NAME, already statbus-arc-*),
# never ambiguous the way "$2 empty" turned out to be. Discriminate on $1's
# prefix instead.
bootstrap_install_test_vm() {
    case "$1" in
        statbus-arc-*)
            [[ "$LXD_FORK_PREFIX" =~ ^[a-z][a-z0-9-]{0,12}$ ]] || return 2
            local slug=${1#statbus-arc-}
            [[ "$slug" =~ ^[a-zA-Z0-9-]+$ ]] || return 2
            local base name pool=
            base=$(_lxd_name "$LXD_CANDIDATE-hardened-nothing-installed")
            name="$LXD_FORK_PREFIX-${LXD_CANDIDATE//[^a-zA-Z0-9-]/-}-arc-${slug}"
            # STATBUS-425 M3a: un-park-to-completion is the SOLE rider that
            # deliberately fallocates its own fork's disk down to a few GB
            # free (arcs/un-park-to-completion-arc.sh:372-377) to force a
            # deterministic pre-pull-check park. On the shared statbus-test
            # pool, Btrfs statfs reports POOL-WIDE free space to every guest
            # (plan review tmp/review-lxd-all-gates-plan.md §1d risk 2), so
            # that fill would starve every sibling fork with ENOSPC, not just
            # this arc's own guest. Route this one arc's fork onto the
            # dedicated statbus-arc-fill pool ops/lxd-fleet/up.sh creates
            # (bounded, separately loop-backed): statfs inside that guest
            # then reports only ITS OWN pool's size, and the fill can never
            # reach statbus-test. No other arc or scenario names this pool.
            [ "$slug" = un-park-to-completion ] && pool=statbus-arc-fill
            # STATBUS-425 M4: A is FORKED, never freshly installed per arc.
            #  - A == the candidate commit: smoke's literal
            #    installed-<candidate>-standalone checkpoint (no rewrite of its
            #    release_status/version/tags). Missing, unproven or wrong-HEAD
            #    fails loud; there is NO fallback to a pristine reinstall.
            #  - A == another exact commit (the two genuine historical bases):
            #    that commit's own exact-SHA checkpoint (lxd_arc_a_ensure).
            # LXD_ARC_A_REUSE=0 keeps the old fresh per-arc install, diagnosis only.
            if [ "${LXD_ARC_A_REUSE:-1}" = 1 ]; then
                local a_base a_kind
                [[ "${BASE_SHA:-}" =~ ^[a-f0-9]{40}$ ]] || { echo "REFUSE: arc A needs a full 40-hex BASE_SHA, got '${BASE_SHA:-}'" >&2; return 2; }
                a_kind=$(_lxd_arc_a_kind "$LXD_CANDIDATE" "$BASE_SHA") || return
                if [ "$a_kind" = smoke ]; then
                    a_base=$(_lxd_name "$LXD_CANDIDATE-installed-$LXD_CANDIDATE-standalone")
                    _lxd_arc_a_check_smoke_base "$LXD_CANDIDATE" "$a_base" || return
                    # STATBUS-517: every arc loads the same demo dataset onto
                    # A, so A forks smoke's checkpoint WITH the data (built
                    # once per candidate by the first arc to need it);
                    # arc_prepare_box's populate_with_demo_data confirms it.
                    # LXD_ARC_DEMO_LAYER=0 keeps the per-arc load, diagnosis only.
                    if [ "${LXD_ARC_DEMO_LAYER:-1}" = 1 ]; then
                        lxd_demo_ensure "$LXD_CANDIDATE" "installed-$LXD_CANDIDATE-standalone" || return
                        a_base=$(_lxd_checkpoint_base "$LXD_CANDIDATE" "installed-$LXD_CANDIDATE-standalone-demo")
                        HARNESS_DEMO_PRELOADED=1
                    fi
                else
                    a_base=$(_lxd_arc_a_base "$LXD_CANDIDATE" "$BASE_SHA")
                    lxd_arc_a_ensure "$LXD_CANDIDATE" "$BASE_SHA" || return
                fi
                _lxd_fork_from_base "$a_base" "$name" installed "$pool" || return
                _lxd_arc_a_verify_head "$name" "$BASE_SHA" || return
                _lxd_arc_a_merge_token "$name" || return
                LXD_ARC_A_PREINSTALLED=$BASE_SHA
            else
                _lxd_fork_from_base "$base" "$name" hardened-nothing-installed "$pool"
            fi
            ;;
        *)
            lxd_fork "$LXD_CANDIDATE" "${1##statbus-recovery-}"
            ;;
    esac
}
VM_EXEC() { local q; printf -v q '%q ' "$@"; _lxd_host lxc exec "$VM_NAME" -- sudo -i -u statbus bash -c "$q"; }
VM_ROOT_EXEC() { local q; printf -v q '%q ' "$@"; _lxd_host lxc exec "$VM_NAME" -- bash -c "$q"; }
# apply_https_only_egress: LXD port of vm-bootstrap.sh's implementation
# (STATBUS-485). The body is verbatim: VM_EXEC/VM_ROOT_EXEC above have the same
# names and semantics, implemented through `lxc exec`. It allows loopback and
# private-destination HTTP (docker-proxy opens non-NATed host -> container-IP:80
# connections, so Docker bridge space is exempt) and REJECTs public TCP/80 on
# IPv4 and IPv6. The offline contract (tests/https-only-egress-test.sh) and its
# mutations (tests/https-only-egress-mutation-test.sh) exercise both backends,
# so the two copies cannot drift apart silently.
apply_https_only_egress() {
    local ipv4_literal="93.184.216.34"
    local ipv6_literal="2606:2800:220:1:248:1893:25c8:1946"
    local ipv4_url="http://${ipv4_literal}/statbus-http-egress-mutation"
    local ipv6_url="http://[${ipv6_literal}]/statbus-http-egress-mutation"
    local probe_rc installed_rules

    echo "Applying HTTPS-only egress policy (allow loopback/private destinations; reject public TCP/80 on IPv4 and IPv6)"

    # Every harness base runs the full setup, so security-tools has installed
    # the CrowdSec nftables bouncer and configured UFW: use the same nftables
    # mechanism as the hardened box rather than bringing a parallel firewall.
    if ! VM_EXEC bash -c 'command -v nft >/dev/null 2>&1'; then
        echo "ERROR: hardened VM has no nft command after CrowdSec/UFW security setup" >&2
        return 1
    fi
    VM_ROOT_EXEC nft --version || {
        echo "ERROR: nft exists but is not usable after hardening" >&2
        return 1
    }
    VM_ROOT_EXEC nft list table inet statbus_https_only >/dev/null 2>&1 && \
        VM_ROOT_EXEC nft delete table inet statbus_https_only || true
    VM_ROOT_EXEC nft add table inet statbus_https_only
    VM_ROOT_EXEC nft 'add chain inet statbus_https_only output { type filter hook output priority 0; policy accept; }'
    VM_ROOT_EXEC nft add rule inet statbus_https_only output ip daddr '!=' '{ 10.0.0.0/8, 127.0.0.0/8, 172.16.0.0/12, 192.168.0.0/16 }' tcp dport 80 reject
    VM_ROOT_EXEC nft add rule inet statbus_https_only output ip6 daddr '!=' '{ ::1, fc00::/7, fe80::/10 }' tcp dport 80 reject
    installed_rules=$(VM_ROOT_EXEC nft list chain inet statbus_https_only output) || return 1
    grep -Fq 'ip daddr != { 10.0.0.0/8, 127.0.0.0/8, 172.16.0.0/12, 192.168.0.0/16 } tcp dport 80 reject' <<<"$installed_rules" && \
        grep -Fq 'ip6 daddr != { ::1, fc00::/7, fe80::/10 } tcp dport 80 reject' <<<"$installed_rules" || {
        echo "ERROR: nftables HTTPS-only output rule was not installed" >&2
        return 1
    }

    VM_EXEC curl --noproxy '*' -4 --fail --silent --show-error --connect-timeout 3 --max-time 5 "$ipv4_url" >/dev/null 2>&1 && probe_rc=0 || probe_rc=$?
    if [ "$probe_rc" -ne 7 ]; then
        echo "ERROR: IPv4 HTTPS-only egress probe expected connection refusal (curl rc=7), got rc=$probe_rc: $ipv4_url" >&2
        return 1
    fi
    echo "  ✓ deliberate IPv4 TCP/80 connection refused: $ipv4_url"

    if ! VM_EXEC ip -6 route get "$ipv6_literal" >/dev/null 2>&1; then
        echo "  VACUOUS: VM has no IPv6 route to $ipv6_literal; the inet-family nft rule was installed and checked, but no IPv6 TCP/80 connection can be attempted"
        return 0
    fi
    VM_EXEC curl --noproxy '*' -6 --fail --silent --show-error --connect-timeout 3 --max-time 5 "$ipv6_url" >/dev/null 2>&1 && probe_rc=0 || probe_rc=$?
    if [ "$probe_rc" -ne 7 ]; then
        echo "ERROR: IPv6 HTTPS-only egress probe expected connection refusal (curl rc=7), got rc=$probe_rc: $ipv6_url" >&2
        return 1
    fi
    echo "  ✓ deliberate IPv6 TCP/80 connection refused: $ipv6_url"
}
cleanup_vm() {
    # review H1: the VM-harness cleanup_vm captures diagnostics on a nonzero
    # scenario rc before it deletes the box (vm-bootstrap.sh's cleanup_vm,
    # scenario_rc=${2:-${rc:-${RC:-0}}}). This LXD one deleted unconditionally,
    # so every red smoke/fault/arc scenario's `tmp/lxd-*-failure-*.log` (the
    # upload glob test-smoke.yaml already carries) was empty — a real
    # regression against Hetzner, not merely a missing nicety: the docker-ps
    # diagnostic added to lxd_capture_failure was unreachable from any
    # scenario-level failure, only from a builder's own install failure.
    # Every caller's trap is one of two VM-harness shapes: most scenarios use
    # 'rc=$?; cleanup_vm "$VM_NAME"; exit $rc' ($1 here is the positional
    # VM_NAME, never the exit status), but two rollback-schema-floor arcs use
    # 'RC=$?; cleanup_vm "$VM_NAME"; exit $RC' instead (a different variable
    # name entirely), and the VM harness's own partial-allocation-cleanup
    # contract passes the exit status explicitly as $2
    # (tests/partial-allocation-cleanup-test.sh). Match vm-bootstrap.sh's
    # cleanup_vm precedence exactly: an explicit $2 wins, then $rc, then $RC,
    # then 0 — never hard-code one caller's variable name over another's.
    local scenario_rc=${2:-${rc:-${RC:-0}}}
    [ "${KEEP_VM:-0}" = 1 ] && return 0
    [ "${LXD_OWNED_BY_THIS_RUN:-0}" = 1 ] || return 0
    case "$VM_NAME" in
        "$LXD_FORK_PREFIX-${LXD_CANDIDATE//[^a-zA-Z0-9-]/-}-"*)
            [ "$scenario_rc" = 0 ] || lxd_capture_failure "$VM_NAME" || true
            _lxd_host lxc delete "$VM_NAME" --force
            ;;
        *) echo "REFUSE: cleanup outside candidate namespace: $VM_NAME" >&2; return 1 ;;
    esac
}
capture_failure_artifacts() { lxd_capture_failure "$VM_NAME"; }
# Parity with vm-bootstrap.sh's harness_register_log: remember each guest log a
# scenario registers so lxd_capture_failure can pull it whole. Before this, the
# LXD backend only printed a marker, so a scenario's own log (e.g. the watcher's
# first-install.log, which carries the "boundary not observed" reason) never
# reached the artifact, and rc.02's interrupted-first-run ERROR had no message.
LXD_REGISTERED_LOGS=()
harness_register_log() {
    _lxd_mark "registered guest log: $1 ${2:-}"
    case "${2:-}" in /*) LXD_REGISTERED_LOGS+=("$1|$2") ;; esac
}
_lxd_unit_op() {
    local op=$1 unit=${2:-$(upgrade_unit_name)} wait_s=${3:-5} state
    if ! VM_EXEC systemctl --user "$op" "$unit"; then
        VM_EXEC journalctl --user -u "$unit" --no-pager -n 80 >&2 || true
        return 1
    fi
    sleep "$wait_s"
    state=$(VM_EXEC systemctl --user is-active "$unit" 2>/dev/null || true)
    [ "$state" = active ] || {
        echo "LXD unit $unit is $state after $op" >&2
        VM_EXEC journalctl --user -u "$unit" --no-pager -n 80 >&2 || true
        return 1
    }
}
vm_start_unit() { _lxd_unit_op start "$@"; }
vm_restart_unit() { _lxd_unit_op restart "$@"; }
_hcloud_server_ip() { _lxd_guest_ip "$VM_NAME"; }
hcloud() {
    if [ "${1:-}" = server ] && [ "${2:-}" = ip ] && [ "${3:-}" = "$VM_NAME" ]; then
        printf '%s\n' "$VM_IP"
    else
        echo "REFUSE: unsupported hcloud action in LXD scenario: $*" >&2
        return 2
    fi
}
upload_install_script_to_vm() {
    local name=$1 src=$2 dest=$3
    [ "$name" = "$VM_NAME" ] && [[ "$dest" == /tmp/* ]] || return 2
    _lxd_upload "$src" "/root/s2-install-script-${LXD_STAGE_ID}"
    _lxd_push "/root/s2-install-script-${LXD_STAGE_ID}" "$name$dest"
    _lxd_host lxc exec "$name" -- chmod 0755 "$dest"
    rm -f "$src"
}
VM_SCRIPT() {
    local local_path=$1 remote_path; shift
    remote_path="/tmp/vm-script-$(basename "$local_path")-$$.sh"
    _lxd_upload "$local_path" "/root/s2-vm-script-${LXD_STAGE_ID}.sh"
    _lxd_push "/root/s2-vm-script-${LXD_STAGE_ID}.sh" "$VM_NAME$remote_path"
    _lxd_host lxc exec "$VM_NAME" -- chmod 0755 "$remote_path"
    VM_EXEC bash "$remote_path" "$@"
}
VM_SCRIPT_INLINE() {
    local label=$1 path remote; shift
    [[ "$label" =~ ^[a-zA-Z0-9-]+$ ]] || return 2
    path=$(mktemp "$LXD_LOG_DIR/s2-inline-${label}-XXXXXX") || return
    cat > "$path"
    remote="/home/statbus/s2-inline-${label}-$$.sh"
    _lxd_upload "$path" "/root/s2-inline-${label}-${LXD_STAGE_ID}.sh"
    _lxd_push "/root/s2-inline-${label}-${LXD_STAGE_ID}.sh" "$VM_NAME$remote" >/dev/null 2>&1
    _lxd_host lxc exec "$VM_NAME" -- chmod 0755 "$remote"
    local rc=0
    VM_EXEC bash "$remote" "$@" || rc=$?
    rm -f "$path"
    return "$rc"
}
upload_sb_to_vm() {
    local name=$1
    [ "$name" = "$VM_NAME" ] || return 2
    if candidate_ref_is_commit_label "$LXD_CANDIDATE"; then
        # A commit has no release asset; its sb is the per-commit image's.
        # A fixed container name, not $(docker create): sudo -i re-quotes the
        # command and a command substitution never reaches the guest shell.
        _lxd_host lxc exec "$name" -- sudo -i -u statbus bash -lc "set -e; docker pull -q ghcr.io/statisticsnorway/statbus-sb:$LXD_CANDIDATE >/dev/null; docker rm -f s2-sb-candidate >/dev/null 2>&1 || true; docker create --name s2-sb-candidate ghcr.io/statisticsnorway/statbus-sb:$LXD_CANDIDATE >/dev/null; docker cp s2-sb-candidate:/sb /home/statbus/sb-candidate; docker rm s2-sb-candidate >/dev/null; chmod 0755 /home/statbus/sb-candidate"
    else
    _lxd_host lxc exec "$name" -- sudo -i -u statbus bash -lc "curl -fL --retry 3 -o /home/statbus/sb-candidate https://github.com/statisticsnorway/statbus/releases/download/$LXD_CANDIDATE/sb-linux-amd64 && chmod 0755 /home/statbus/sb-candidate"
    fi
    _lxd_mark "candidate binary downloaded for $name"
    _lxd_host lxc exec "$name" -- bash -c 'cp /home/statbus/sb-candidate /tmp/sb; chmod 0755 /tmp/sb'
    _lxd_mark "candidate binary staged for $name"
    _lxd_host lxc exec "$name" -- mv /home/statbus/statbus/sb /home/statbus/statbus/sb.old
    _lxd_mark "prior binary moved for $name"
    _lxd_host lxc exec "$name" -- install -m 0755 -o statbus -g statbus /tmp/sb /home/statbus/statbus/sb
    _lxd_mark "candidate binary installed for $name"
    # Keep the previous inode in this disposable fork; cleanup is not needed
    # for correctness and must not abort the injected scenario.
}
_run_long_via_tmux() { local command=$3; VM_EXEC bash -lc "$command"; }
_lxd_stage_candidate_install() {
    _wait_for_ssh "$VM_IP" 30
    # HARNESS_ROOT is the tag-pinned checkout reached through the shadow lib,
    # never the moving statbus.org/install.sh or the branch being edited.
    scp -O "${SSH_OPTS[@]}" "$HARNESS_ROOT/install.sh" "root@$VM_IP:/tmp/statbus-install.sh"
    VM_ROOT_EXEC chmod 0644 /tmp/statbus-install.sh
}
# _lxd_consume_candidate_preinstall <name> <sha>: a fork of the installed
# candidate checkpoint (lxd_fork set LXD_CANDIDATE_PREINSTALLED) already holds
# the scenario's first clean candidate install. The first install call for that
# candidate commit is answered by the checkpoint, after verifying the guest's
# HEAD; every later install call runs for real (STATBUS-517). Returns 0 when
# consumed, 1 when this call is not the consumable one, 2 when the guest is not
# at the candidate (the caller fails, never reinstalls over it).
_lxd_consume_candidate_preinstall() {
    local name=$1 sha=$2 cand
    [ "${LXD_CANDIDATE_PREINSTALLED:-0}" = 1 ] || return 1
    cand=$(git -C "$HARNESS_ROOT" rev-parse "$LXD_CANDIDATE^{commit}") || return 1
    [ "$sha" = "$cand" ] || return 1
    LXD_CANDIDATE_PREINSTALLED=0
    _lxd_arc_a_verify_head "$name" "$sha" || return 2
    # Later steps re-run the staged installer directly, as after a real install.
    _lxd_stage_candidate_install || return 2
    # A later reinstall reads the admin fixture the fresh path would have
    # pushed; the installed checkpoint's /tmp is gone, so restore it.
    if ! VM_ROOT_EXEC test -s /tmp/users.yml; then
        local fixture staging="/root/s2-users-${LXD_STAGE_ID}.yml"
        fixture=$(mktemp "$LXD_LOG_DIR/s2-users-XXXXXX")
        printf '%s\n' '- email: test@statbus.org' '  password: test-install-password-2026' '  role: admin_user' '  display_name: Admin' > "$fixture"
        VM_ROOT_EXEC rm -f /tmp/users.yml
        _lxd_upload "$fixture" "$staging" && _lxd_push "$staging" "$VM_NAME/tmp/users.yml" || { rm -f "$fixture"; return 2; }
        _lxd_host rm -f "$staging"; rm -f "$fixture"
        VM_ROOT_EXEC chmod 0644 /tmp/users.yml
    fi
    _lxd_mark "install: candidate ${sha:0:12} preinstalled from checkpoint, not reinstalling"
    return 0
}
_lxd_install_exit() {
    local rc=$1
    if [ "$rc" -ne 0 ]; then
        echo "  FAILURE CLASS: remote-stage-failed[install] exit=$rc" >&2
    fi
    return "$rc"
}
install_statbus_in_vm() {
    local name=$1 log="$HARNESS_ROOT/tmp/install-recovery-$1-install.log" installed commit rc
    if [ -z "${2:-}" ]; then
        rc=0; _lxd_consume_candidate_preinstall "$name" "$(git -C "$HARNESS_ROOT" rev-parse HEAD)" || rc=$?
        [ "$rc" = 1 ] || return "$rc"
    fi
    if [ -z "${2:-}" ]; then
        # VM harness's no-version contract: HEAD via the published per-commit
        # image, through install.sh --commit in RESCUE mode. A historical base
        # must become the candidate before a fault is injected, not just rerun
        # its old ./sb install (which hid the boot startup warning's real era).
        commit=$(git -C "$HARNESS_ROOT" rev-parse HEAD)
        [ "$commit" = "$(git -C "$HARNESS_ROOT" rev-parse "$LXD_CANDIDATE^{commit}")" ] || return 2
        _lxd_stage_candidate_install
        VM_SCRIPT_INLINE install-head "$commit" "${HARNESS_DEPLOYMENT_MODE:-standalone}" "${HARNESS_NO_CUSTOM_CERT:-0}" "${HARNESS_INSTALL_HOLD_BEFORE_SEED:-}" <<'REMOTE' 2>&1 | tee -a "$log"
#!/usr/bin/env bash
set -e
if [ ! -d "$HOME/statbus/.git" ]; then
    for attempt in 1 2 3 4 5 6 7 8; do
        if git clone --depth 50 https://github.com/statisticsnorway/statbus.git "$HOME/statbus"; then break; fi
        [ "$attempt" -lt 8 ] || exit 1
        rm -rf "$HOME/statbus"; sleep 45
    done
fi
if [ "$2" = standalone ] && [ "$3" != 1 ]; then
    install -d -m 0755 "$HOME/statbus/caddy/data/custom-certs"
    install -m 0644 "$HOME/harness-certs/domain.crt" "$HOME/statbus/caddy/data/custom-certs/domain.crt"
    install -m 0600 "$HOME/harness-certs/domain.key" "$HOME/statbus/caddy/data/custom-certs/domain.key"
fi
# STATBUS-425 M3a (found live, not offline: un-park-to-completion-arc.sh's
# real install through this exact path failed "write maintenance flag
# .../statbus-maintenance/active: permission denied"): pre-planting
# .env.config here makes install.go's checkConfigDone() (".env.config
# exists") return true on the VERY FIRST run, so its "Configuration" step
# (runCreateConfig, which os.MkdirAll()s ~/statbus-maintenance and the
# snapshot folder AS THIS USER, statbus) never runs at all - the ONLY
# reason `./sb install` ever creates either directory. Docker itself then
# auto-creates the still-missing bind-mount source directory during
# `docker compose up` (the "Services" step), but as root (the Docker
# daemon's own uid), not statbus - so the later upgrader (runs as
# statbus) can never write the maintenance flag into it. The Hetzner VM
# harness never hits this: its install_statbus_at_sha supplies an ANSWER
# file (STATBUS_ENV_CONFIG) that the installer's own prompts consume, never
# a pre-existing .env.config the "Configuration" step's own check would see.
# Create both directories here, exactly as runCreateConfig would, so this
# path produces the SAME ownership install.go's own step table guarantees
# on every other path (the two callers below already ran the real
# installer's full path through this exact fork model without this gap -
# their base state, built by _lxd_build_base_for_candidate, is a genuinely
# FRESH `./sb install` that runs runCreateConfig itself; only these three
# blocks, which shortcut straight to a pre-populated .env.config, need it).
# This is a HARNESS workaround, not a product fix - the underlying gap (only
# runCreateConfig ever creates these directories, so ANY install path that
# supplies a pre-existing .env.config skips them, on real boxes too, not
# just this harness) is filed as STATBUS-431; keep this mkdir here until
# that lands product-side.
install -d -m 0755 "$HOME/statbus/maintenance"
install -d -m 0755 "$HOME/statbus-upgrade-snapshots"
cp /tmp/env-config "$HOME/statbus/.env.config"
if [ -f /tmp/env-credentials ]; then
    install -m 0600 /tmp/env-credentials "$HOME/statbus/.env.credentials"
fi
cp /tmp/users.yml "$HOME/statbus/.users.yml"
# $4 is HARNESS_INSTALL_HOLD_BEFORE_SEED: see holdBeforeSeedForTest in cli/cmd/install.go.
STATBUS_INSTALL_TEST_HOLD_BEFORE_SEED="${4:-}" STATBUS_MIN_DISK_GB=5 GIT_NETWORK_MAX_ATTEMPTS=8 GIT_NETWORK_RETRY_DELAY_S=45 DOCKER_PULL_MAX_ATTEMPTS=5 DOCKER_PULL_RETRY_DELAY_S=30 bash /tmp/statbus-install.sh --commit "$1" --trust-github-user jhf
REMOTE
        rc=${PIPESTATUS[0]}
        _lxd_install_exit "$rc"
        return
    fi
    if [ -n "${2:-}" ]; then
        installed=$(VM_EXEC bash -lc 'cd ~/statbus && ./sb --version' 2>/dev/null || true)
        if [ "${LXD_BASELINE_CONSUMED:-0}" = 0 ] && [[ "$installed" == *"${2}"* ]]; then
            LXD_BASELINE_CONSUMED=1
            _lxd_mark "historical baseline ${2} already established by real installer in checkpoint"
            return 0
        fi
    fi
    VM_EXEC bash -lc "cd ~/statbus && STATBUS_MIN_DISK_GB=5 ./sb install --non-interactive --trust-github-user jhf" 2>&1 | tee -a "$log"
    rc=${PIPESTATUS[0]}
    _lxd_install_exit "$rc"
}
install_statbus_at_sha() {
    local name=$1 sha=$2 tag=${3:-} log="$HARNESS_ROOT/tmp/install-recovery-${1}-install.log" rc
    # Arc A already present from the forked exact-SHA checkpoint: same commit
    # only (bootstrap re-verified HEAD); any other sha installs normally.
    if [ "${LXD_ARC_A_PREINSTALLED:-}" = "$sha" ] && [ -z "$tag" ]; then
        _lxd_mark "install_statbus_at_sha: A ${sha:0:12} preinstalled from checkpoint, not reinstalling"
        return 0
    fi
    if [ -n "$tag" ] && [ "$tag" = "$LXD_CANDIDATE" ]; then
        rc=0; _lxd_consume_candidate_preinstall "$name" "$sha" || rc=$?
        [ "$rc" = 1 ] || return "$rc"
    fi
    if [ -n "$tag" ]; then
        [ "$(git -C "$HARNESS_ROOT" rev-parse "$tag^{commit}")" = "$sha" ] || {
            echo "REFUSE: $tag does not resolve to supplied commit $sha" >&2; return 2;
        }
        VM_EXEC test ! -e /home/statbus/statbus || { echo 'FRESH checkout already exists' >&2; return 70; }
        _lxd_stage_candidate_install
        # A commit label ($tag = 8 hex, candidate-ref.sh) takes the same FRESH
        # path through install.sh --commit <sha> ($9) instead of a version.
        VM_SCRIPT_INLINE tagged-install "$tag" "${HARNESS_DEPLOYMENT_MODE:-standalone}" "${HARNESS_SITE_DOMAIN:-statbus-test.local}" "${HARNESS_NO_CUSTOM_CERT:-0}" "${HARNESS_INSTALL_PRERELEASE_CHANNEL:-0}" "${HARNESS_INTERACTIVE_ADMIN:-0}" "$VM_NAME" "${HARNESS_CERT_THROUGH_INSTALLER:-0}" "$sha" <<'REMOTE' 2>&1 | tee -a "$log"
#!/usr/bin/env bash
set -e
[ ! -e "$HOME/statbus" ] || { echo 'harness: FRESH requires absent ~/statbus'; exit 70; }
# $8=1 (HARNESS_CERT_THROUGH_INSTALLER, STATBUS-429 AC4): the certificate
# reaches the box ONLY through the product's own installer inputs
# (STATBUS_TLS_CERT_FILE/STATBUS_TLS_KEY_FILE), never through the answer
# file's container paths nor the harness's manual file staging — the
# installer's Certificate step must place it and write .env.config itself.
( umask 077; {
    printf 'CADDY_DEPLOYMENT_MODE=%s\nSITE_DOMAIN=%s\n' "$2" "$3"
    if [ "$2" = standalone ] && [ "$4" != 1 ] && [ "$8" != 1 ]; then
        printf 'TLS_CERT_FILE=/data/custom-certs/domain.crt\nTLS_KEY_FILE=/data/custom-certs/domain.key\n'
    fi
    printf 'DEPLOYMENT_SLOT_NAME=United Nations\nDEPLOYMENT_SLOT_CODE=un\nTRUST_GITHUB_USER=jhf\n'
} > "$HOME/install-input.env" )
case "$(umask)" in *[4567]) echo 'harness: umask strips other-read'; exit 70 ;; esac
export STATBUS_ENV_CONFIG="$HOME/install-input.env"
export STATBUS_MIN_DISK_GB=5
if [ "$2" = standalone ] && [ "$4" != 1 ]; then
    if [ "$8" = 1 ]; then
        export STATBUS_TLS_CERT_FILE="$HOME/harness-certs/domain.crt" STATBUS_TLS_KEY_FILE="$HOME/harness-certs/domain.key"
    else
        export STATBUS_HARNESS_CERT_STAGING="$HOME/harness-certs"
    fi
fi
if [[ "$1" =~ ^[0-9a-f]{8}$ ]]; then
    [ "$5" != 1 ] || { echo 'harness: the prerelease channel installs a release, not commit '"$1"; exit 70; }
    if [ "$6" = 1 ]; then
        unset STATBUS_USERS_FILE
        exec expect /tmp/statbus-admin.exp --commit "$9"
    fi
    export STATBUS_USERS_FILE=/tmp/users.yml
    exec bash /tmp/statbus-install.sh --commit "$9" --non-interactive
fi
export STATBUS_INSTALL_VERSION="$1"
if [ "$6" = 1 ]; then
    unset STATBUS_USERS_FILE
    exec expect /tmp/statbus-admin.exp
fi
export STATBUS_USERS_FILE=/tmp/users.yml
if [ "$5" = 1 ]; then
    unset STATBUS_INSTALL_VERSION
    exec bash /tmp/statbus-install.sh --channel prerelease --non-interactive
fi
exec bash /tmp/statbus-install.sh --non-interactive
REMOTE
        rc=${PIPESTATUS[0]}
        _lxd_install_exit "$rc"
        return
    fi
    # Two-arg form: arc-helpers.sh's arc_prepare_box calls
    # install_statbus_at_sha "$VM_NAME" "$BASE_SHA" (STATBUS-071's contract —
    # no release-tag argument at all; the VM harness's implementation
    # (vm-bootstrap.sh) makes $3 optional and installs A via the toolchain-free
    # per-commit statbus-sb image when absent). The original LXD shim required
    # $3 unconditionally (`${3:?tag required}`), so every arc hit "tag
    # required" here before ever reaching an assertion (STATBUS-425 M3a review
    # finding). Arcs run BASE_SHA=the candidate's own commit; a caller may
    # still pass a historical release commit. Branch on which case this is: a
    # release tag pointing exactly at $sha selects the historical-release
    # install path (that release's own sb-linux asset + its own install.sh,
    # matching _lxd_build_base_for_candidate's historical branch); otherwise
    # $sha must be the candidate itself, installed via its per-commit image
    # (matches install_statbus_in_vm's no-version branch exactly).
    VM_EXEC test ! -e /home/statbus/statbus || { echo 'FRESH checkout already exists' >&2; return 70; }
    # Decide by COMMIT identity, never by tag name. A candidate commit that is
    # later promoted carries a second tag (v2026.09.3-rc.17's ebe058af is also
    # v2026.09.3), `tag --points-at | head -n1` returns the stable one, and a
    # name comparison against LXD_CANDIDATE then sent the candidate's OWN
    # commit down the historical-release path. That path records A as
    # release_status='release' (the VM harness's two-arg path records the
    # per-commit identity), so the 4th ./sb install's runInstallSupersede
    # ranked A above B's 'commit' row and superseded B's terminal 'failed'
    # row (rollback-pair-terminal, restore-broke-reattempt: "got
    # 'superseded'", STATBUS-425 M3b). Only a historical commit (not the
    # candidate's) takes the release path.
    local sha_tag='' candidate_commit
    candidate_commit=$(git -C "$HARNESS_ROOT" rev-parse "$LXD_CANDIDATE^{commit}")
    if [ "$sha" != "$candidate_commit" ]; then
        sha_tag=$(git -C "$HARNESS_ROOT" tag --points-at "$sha" | grep -E '^v[0-9]+\.[0-9]+\.[0-9]+(-rc\.[0-9]+)?$' | head -n1 || true)
    fi
    if [ -n "$sha_tag" ]; then
        _lxd_mark "arc install_statbus_at_sha: historical base $sha_tag (${sha:0:8}) via its own released sb"
        _lxd_stage_candidate_install
        VM_SCRIPT_INLINE arc-historical-install "$sha_tag" "${HARNESS_DEPLOYMENT_MODE:-standalone}" "${HARNESS_NO_CUSTOM_CERT:-0}" <<REMOTE 2>&1 | tee -a "$log"
#!/usr/bin/env bash
set -e
for attempt in 1 2 3 4 5 6 7 8; do
    if curl -fsSL https://github.com/statisticsnorway/statbus/releases/download/$sha_tag/sb-linux-amd64 -o ~/sb.tmp; then break; fi
    echo "GitHub sb-linux download retry \$attempt/8" >&2
    [ "\$attempt" -eq 8 ] && exit 1
    rm -f ~/sb.tmp; sleep 45
done
chmod +x ~/sb.tmp
for attempt in 1 2 3 4 5 6 7 8; do
    if git clone --quiet --depth 50 --branch $sha_tag https://github.com/statisticsnorway/statbus.git ~/statbus; then break; fi
    echo "GitHub clone retry \$attempt/8" >&2
    [ "\$attempt" -eq 8 ] && exit 1
    rm -rf ~/statbus; sleep 45
done
mv ~/sb.tmp ~/statbus/sb
cd ~/statbus
if [ "\$2" = standalone ] && [ "\$3" != 1 ]; then
    install -d -m 0755 caddy/data/custom-certs
    install -m 0644 ~/harness-certs/domain.crt caddy/data/custom-certs/domain.crt
    install -m 0600 ~/harness-certs/domain.key caddy/data/custom-certs/domain.key
fi
# STATBUS-425 M3a: see the sibling arc-head-install block's comment (same
# file, same root cause) - pre-planting .env.config short-circuits install.go's
# "Configuration" step, which is the only place ~/statbus-maintenance and
# ~/statbus-backups get created AS statbus. Recreate that ownership here.
# Harness workaround only - product gap filed as STATBUS-431. This block runs a
# historical release, whose snapshot folder is the pre-STATBUS-574 name.
install -d -m 0755 ~/statbus-maintenance
install -d -m 0755 ~/statbus-backups
cp /tmp/env-config .env.config
cp /tmp/users.yml .users.yml
STATBUS_MIN_DISK_GB=5 ./sb install --non-interactive --trust-github-user jhf
REMOTE
        rc=${PIPESTATUS[0]}
        _lxd_install_exit "$rc"
        return
    fi
    [ "$sha" = "$(git -C "$HARNESS_ROOT" rev-parse "$LXD_CANDIDATE^{commit}")" ] || {
        echo "REFUSE: install_statbus_at_sha with no tag needs sha=candidate commit or a release-tagged historical commit; got ${sha:0:8} (candidate ${LXD_CANDIDATE})" >&2
        return 2
    }
    _lxd_stage_candidate_install
    VM_SCRIPT_INLINE arc-head-install "$sha" "${HARNESS_DEPLOYMENT_MODE:-standalone}" "${HARNESS_NO_CUSTOM_CERT:-0}" <<'REMOTE' 2>&1 | tee -a "$log"
#!/usr/bin/env bash
set -e
if [ ! -d "$HOME/statbus/.git" ]; then
    for attempt in 1 2 3 4 5 6 7 8; do
        if git clone --depth 50 https://github.com/statisticsnorway/statbus.git "$HOME/statbus"; then break; fi
        [ "$attempt" -lt 8 ] || exit 1
        rm -rf "$HOME/statbus"; sleep 45
    done
fi
if [ "$2" = standalone ] && [ "$3" != 1 ]; then
    install -d -m 0755 "$HOME/statbus/caddy/data/custom-certs"
    install -m 0644 "$HOME/harness-certs/domain.crt" "$HOME/statbus/caddy/data/custom-certs/domain.crt"
    install -m 0600 "$HOME/harness-certs/domain.key" "$HOME/statbus/caddy/data/custom-certs/domain.key"
fi
# STATBUS-425 M3a (found live, LIVE on this exact block, driving
# un-park-to-completion-arc.sh's real install through arc_prepare_box ->
# install_statbus_at_sha's no-tag branch): see the first occurrence's full
# comment above (install_statbus_in_vm) for the root cause. Same fix here.
# Harness workaround only - product gap filed as STATBUS-431.
install -d -m 0755 "$HOME/statbus/maintenance"
install -d -m 0755 "$HOME/statbus-upgrade-snapshots"
cp /tmp/env-config "$HOME/statbus/.env.config"
if [ -f /tmp/env-credentials ]; then
    install -m 0600 /tmp/env-credentials "$HOME/statbus/.env.credentials"
fi
cp /tmp/users.yml "$HOME/statbus/.users.yml"
STATBUS_MIN_DISK_GB=5 GIT_NETWORK_MAX_ATTEMPTS=8 GIT_NETWORK_RETRY_DELAY_S=45 DOCKER_PULL_MAX_ATTEMPTS=5 DOCKER_PULL_RETRY_DELAY_S=30 bash /tmp/statbus-install.sh --commit "$1" --trust-github-user jhf
REMOTE
    rc=${PIPESTATUS[0]}
    _lxd_install_exit "$rc"
}
