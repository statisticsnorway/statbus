#!/usr/bin/env bash
set -euo pipefail
# stdout carries one line, the host address, which guest.sh and manual-box.sh
# capture as LXD_HOST=root@$(up.sh). Everything else this script and its
# remote steps print (LXD's 'Storage pool ... created', apt, hardening) goes to
# stderr; fd 3 keeps the caller's stdout for that last line.
exec 3>&1 1>&2
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
source "${STATBUS_CREDENTIALS_FILE:-$ROOT/.env.credentials}"
: "${HCLOUD_TOKEN:?HCLOUD_TOKEN is required}"
export HCLOUD_TOKEN
name=statbus-lxd-fleet
type=ccx33
image=ubuntu-26.04
# The image follows the server type: Hetzner publishes each image once per
# CPU architecture, so the lookup asks for the type's own architecture and a
# change of type (an ARM cax, say) brings its matching image along.
arch=$(hcloud server-type describe "$type" -o json | jq -er '.architecture')
# Resolve the canonical image ID before touching an existing box. Refuse an
# unavailable target rather than deleting a working host and discovering the
# missing image afterward.
image_id=$(hcloud image describe "$image" --architecture "$arch" -o json | jq -er '.id')
opts=(-o BatchMode=yes -o StrictHostKeyChecking=accept-new -o ConnectTimeout=5)
server=$(hcloud server describe "$name" -o json 2>/dev/null || true)
# A same-name machine is not automatically ours.
if [ -n "$server" ]; then
    [ "$(jq -r '.labels["statbus-purpose"] // empty' <<<"$server")" = lxd-fleet ] || { echo 'REFUSE: foreign or unlabeled fleet box' >&2; exit 1; }
    [ "$(jq -r '.server_type.name // empty' <<<"$server")" = "$type" ] || { echo 'REFUSE: unexpected server type' >&2; exit 1; }
    current_image=$(jq -r '.image.id // empty' <<<"$server")
    if [ "$current_image" != "$image_id" ]; then
        old_ip=$(jq -er '.public_net.ipv4.ip' <<<"$server")
        echo "IMAGE DRIFT: fleet box image ID $current_image != $image ID $image_id; deleting and recreating $name (snapshots intentionally disposable)" >&2
        # Same lock/sentinel protocol as reap.sh. An active fork or a running
        # orphan is NOT a disposable idle base: refuse and let the operator
        # inspect it, rather than destroying an in-progress proof. "Active" is
        # directory-non-empty: smoke, the fault driver and arc jobs each hold
        # their OWN marker file under /root/fleet-active/ concurrently
        # (STATBUS-425 M2').
        ssh "${opts[@]}" "root@$old_ip" 'flock -n /root/fleet-run.lock bash -s' <<'REMOTE'
set -euo pipefail
active=$(ls -A /root/fleet-active 2>/dev/null || true)
[ -z "$active" ] && [ ! -e /root/fleet-hardening.active ] && [ ! -e /root/fleet-reaping ] || { echo 'REFUSE: fleet, hardening or reaper active' >&2; exit 1; }
guests=$(lxc list --format csv)
! grep -q RUNNING <<< "$guests" || { echo 'REFUSE: LXD guest still running' >&2; exit 1; }
touch /root/fleet-reaping
REMOTE
        if ! hcloud server delete "$name"; then
            ssh "${opts[@]}" "root@$old_ip" 'rm -f /root/fleet-reaping' || true
            exit 1
        fi
        server=""
    fi
fi
if [ -z "$server" ]; then
    # Both keys at creation: the operator's, and the CI key whose private half
    # is the LXD_FLEET_SSH_KEY secret. Without the CI key a freshly created box
    # is unreachable from the workflow (the prototype only worked because the
    # key had been appended by hand).
    hcloud server create --name "$name" --type "$type" --image "$image" --location hel1 --ssh-key 'jorgen@veridit.no' --ssh-key statbus-lxd-fleet-ci --label statbus-purpose=lxd-fleet >/dev/null
    server=$(hcloud server describe "$name" -o json)
fi
[ "$(jq -r '.labels["statbus-purpose"] // empty' <<<"$server")" = lxd-fleet ] || { echo 'REFUSE: foreign or unlabeled fleet box' >&2; exit 1; }
[ "$(jq -r '.server_type.name // empty' <<<"$server")" = "$type" ] || { echo 'REFUSE: unexpected server type' >&2; exit 1; }
[ "$(jq -er '.image.id' <<<"$server")" = "$image_id" ] || { echo "REFUSE: box did not boot $image" >&2; exit 1; }
ip=$(jq -er '.public_net.ipv4.ip' <<<"$server")
# Trust follows the machine, not its address. Hetzner often gives a recreated
# box (by this operator, another one or CI) the deleted box's address, so a
# host key this operator kept for $ip may belong to a machine that is gone.
# accept-new rejects the new key, every readiness probe below then fails at
# key exchange, and CrowdSec on the box bans this operator's address for four
# hours as an SSH brute force (seen 2026-12-19). The server ID last trusted
# here is recorded beside known_hosts; a different ID means a new machine,
# whose key is then learned afresh on first contact.
server_id=$(jq -er '.id' <<<"$server")
trusted_id_file=$HOME/.ssh/statbus-lxd-fleet.server-id
if [ "$(cat "$trusted_id_file" 2>/dev/null || true)" != "$server_id" ]; then
    ssh-keygen -R "$ip" >/dev/null 2>&1 || true
    mkdir -p "$HOME/.ssh"
    printf '%s\n' "$server_id" > "$trusted_id_file"
fi
for ((i=0;i<90;i++)); do
    if ssh "${opts[@]}" "root@$ip" true 2>/dev/null; then break; fi
    if ((i == 89)); then echo 'SSH never became ready' >&2; exit 1; fi
    sleep 2
done
ssh "${opts[@]}" "root@$ip" 'bash -s' <<'REMOTE'
set -euo pipefail
# This script arrives on stdin (bash -s). lxc create/add commands read YAML
# from a non-terminal stdin, so each one gets </dev/null or it swallows the
# remainder of this script ("yaml: mapping values are not allowed").
if ! command -v btrfs >/dev/null 2>&1; then
    apt-get update -qq
    DEBIAN_FRONTEND=noninteractive apt-get install -y btrfs-progs </dev/null >/dev/null
fi
if ! snap list lxd >/dev/null 2>&1; then snap install lxd </dev/null >/dev/null; fi
# statbus-test is the btrfs loop pool every fleet, smoke and arc guest lives
# on, and a guest's statfs reports the POOL's free space, so the install's
# 20 GB floor on /var/lib/docker is a claim on this pool shared by up to
# LXD_HOST_SLOTS concurrent guests plus the stopped bases. At 60 GiB a fork
# that started with 31 GiB free fell to 19 GB mid-install while sibling forks
# and an arc run grew (fleet 47045870960, pr4hvr). 140 GiB holds the bases plus
# eight guests' growth above the floor; slot acquire also waits for pool room
# (ops/lxd-fleet/pool.sh). The loop file is sparse, and the ccx33's 240 GB
# disk keeps at least POOL_HOST_MARGIN_GIB free for the host even when the
# pool is full. An existing smaller pool is grown in place (btrfs grows live).
POOL_SIZE_GIB=140
POOL_HOST_MARGIN_GIB=30
if ! lxc storage show statbus-test >/dev/null 2>&1; then
    lxc storage create statbus-test btrfs size=${POOL_SIZE_GIB}GiB </dev/null
fi
pool_total=$(lxc storage info statbus-test --bytes | awk -F': *' '/^ *total space:/ {gsub(/"/, "", $2); print $2}')
if [ "$pool_total" -lt $((POOL_SIZE_GIB * 1024 * 1024 * 1024)) ]; then
    grow=$((POOL_SIZE_GIB * 1024 * 1024 * 1024 - pool_total))
    host_free=$(df -B1 --output=avail /var/snap/lxd/common/lxd/disks | tail -1)
    [ $((host_free - grow)) -ge $((POOL_HOST_MARGIN_GIB * 1024 * 1024 * 1024)) ] || {
        echo "REFUSE: growing statbus-test to ${POOL_SIZE_GIB} GiB would leave the host under ${POOL_HOST_MARGIN_GIB} GiB free ($((host_free / 1024 / 1024 / 1024)) GiB free now)" >&2; exit 1; }
    echo "Growing LXD pool statbus-test from $((pool_total / 1024 / 1024 / 1024)) GiB to ${POOL_SIZE_GIB} GiB" >&2
    lxc storage set statbus-test size=${POOL_SIZE_GIB}GiB </dev/null
fi
# STATBUS-425 M3a: un-park-to-completion-arc.sh fallocates the FORK's own
# disk down to a few GB free (arcs/un-park-to-completion-arc.sh:372-377) to
# force a deterministic pre-pull-check park. On a shared Btrfs pool, statfs
# inside every guest reports POOL-WIDE free space (the same fact that took
# the 40 GB real-disk scenario off LXD - see doc/release-ladder.md), so that
# fill would starve every OTHER concurrent fork on statbus-test with ENOSPC,
# not just this arc's own guest (plan review tmp/review-lxd-all-gates-plan.md
# §1d, risk 2). A dedicated, separately-loop-backed Btrfs pool gives this one
# arc's fork its OWN bounded filesystem: statfs inside that guest reports
# ONLY this pool's size, and the fallocate can never touch statbus-test's
# free space no matter how full it drives its own root. Sized for one guest's
# full lifecycle (checkpoint copy ~5 GB + B/C fixture image pulls ~2-4 GB +
# pre-swap backup + fill headroom down to the 4 GB target), not the whole
# fleet - only un-park-to-completion routes a fork here (lxd-backend.sh's
# bootstrap_install_test_vm arc branch), so there is never more than one
# guest on this pool at a time by construction (the plan review's "solo
# lane" mitigation, achieved via isolation instead of scheduling).
if ! lxc storage show statbus-arc-fill >/dev/null 2>&1; then
    lxc storage create statbus-arc-fill btrfs size=30GiB </dev/null
fi
if ! lxc network show lxdbr0 >/dev/null 2>&1; then
    lxc network create lxdbr0 ipv4.address=auto ipv4.nat=true ipv6.address=none </dev/null
fi
# `driver` is a pool attribute, not a config key: `lxc storage get <pool>
# driver` prints nothing (observed on LXD 5.21 / Ubuntu 26.04), so read it
# from the listing instead.
[ "$(lxc storage list --format csv | awk -F, '$1 == "statbus-test" {print $2}')" = btrfs ] || { echo 'REFUSE: storage pool is not btrfs' >&2; exit 1; }
[ "$(lxc storage list --format csv | awk -F, '$1 == "statbus-arc-fill" {print $2}')" = btrfs ] || { echo 'REFUSE: arc-fill storage pool is not btrfs' >&2; exit 1; }
[ "$(lxc network get lxdbr0 ipv4.nat)" = true ] || { echo 'REFUSE: bridge NAT is disabled' >&2; exit 1; }
[ "$(lxc network get lxdbr0 ipv6.address)" = none ] || { echo 'REFUSE: bridge IPv6 differs' >&2; exit 1; }
# `device show` emits top-level keys; `device get` both checks and stays quiet
# when the device already exists (review round 2: indented-key grep missed).
[ "$(lxc profile device get default root pool 2>/dev/null)" = statbus-test ] || lxc profile device add default root disk path=/ pool=statbus-test </dev/null
[ "$(lxc profile device get default eth0 network 2>/dev/null)" = lxdbr0 ] || lxc profile device add default eth0 nic name=eth0 network=lxdbr0 </dev/null
[ "$(lxc profile device get default root pool)" = statbus-test ] || { echo 'REFUSE: default profile uses another pool' >&2; exit 1; }
[ "$(lxc profile device get default eth0 network)" = lxdbr0 ] || { echo 'REFUSE: default profile uses another bridge' >&2; exit 1; }
REMOTE
# Security setup of the test server: firewall, SSH by key only, CrowdSec
# blocking repeated failed logins, and automatic security updates. It is part
# of bringing the server up, not an optional follow-up.
#
# It runs once per server image and version of harden-host.sh, and a file on
# the server records that it ran. Later calls skip it: harden-host.sh refuses
# to change SSH or the firewall while a test guest is running, and several
# test runs share this server, so running it every time would fail them.
# A changed harden-host.sh runs again at the next call.
harden_hash=$(sha256sum "$ROOT/ops/lxd-fleet/harden-host.sh" | cut -d' ' -f1)
harden_marker="/root/fleet-hardened-$image_id-$harden_hash"
if ! ssh "${opts[@]}" "root@$ip" "test -e $harden_marker"; then
    # A changed harden-host.sh may find a test guest running. When the
    # server already had its security setup from an earlier version, the
    # update waits for the next call with no guest running, and this call
    # goes on. A server that never had it, or any other failure, stops here.
    harden_out=$(mktemp)
    if "$ROOT/ops/lxd-fleet/harden-host.sh" "root@$ip" >"$harden_out" 2>&1; then
        cat "$harden_out" >&2
        rm -f "$harden_out"
        ssh "${opts[@]}" "root@$ip" "touch $harden_marker"
    else
        harden_rc=$?
        cat "$harden_out" >&2
        if grep -q 'REFUSE: active fleet, running guest, or reaper; defer host hardening' "$harden_out" \
            && ssh "${opts[@]}" "root@$ip" "ls /root/fleet-hardened-$image_id-* >/dev/null 2>&1"; then
            echo "::warning::The test server's security setup changed, but a test guest is running, so the update waits for the next start with none running. The earlier setup stays in force." >&2
            rm -f "$harden_out"
        else
            rm -f "$harden_out"
            exit "$harden_rc"
        fi
    fi
fi
# review H4: reap.sh's cron can fire between this ramp job finishing and the
# NEXT job (a smoke leg, the fault driver, an arc matrix job) acquiring its
# own marker under /root/fleet-active/ - up.sh itself never stamped
# /root/last-fleet-activity, so a box idle for close to 3h at ramp time could
# be deleted by the reaper in that runner-pickup-plus-checkout window before
# anyone holds a marker. Stamp activity as this ramp's last act so the
# reaper's 3h clock restarts here, same as every other starter already does.
ssh "${opts[@]}" "root@$ip" 'date +%s > /root/last-fleet-activity'
printf '%s\n' "$ip" >&3
