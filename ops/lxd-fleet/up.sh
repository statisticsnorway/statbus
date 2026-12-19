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
# LXD_FLEET_SERVER names the Hetzner server to bring up. CI shares the one
# server statbus-lxd-fleet; a trial of a change to this script names its own
# (e.g. statbus-lxd-trial) so CI's server is untouched until the change merges.
name=${LXD_FLEET_SERVER:-statbus-lxd-fleet}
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
trusted_id_file=$HOME/.ssh/$name.server-id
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
# Security setup of the test server: the ssh-hardening, auto-updates and
# security-tools stages of ops/setup-ubuntu-lts.sh, the script operators run,
# with its options for a server that runs no StatBus (each documented at its
# definition there): root's key is the login, sshd accepts more logins in
# progress for the many CI jobs polling at once, updates never reboot the
# server under running jobs, the firewall opens SSH only, and LXD guests reach
# the internet through lxdbr0. It is part of bringing the server up, not an
# optional follow-up.
#
# It runs once per server image and version of setup-ubuntu-lts.sh, and a
# file on the server records that it ran. Later calls skip it: changing SSH or
# the firewall while a test guest runs could cut that test off, and several
# test runs share this server, so running it every time would fail them. A
# changed setup-ubuntu-lts.sh runs again at the next call with no guest running.
setup_hash=$(sha256sum "$ROOT/ops/setup-ubuntu-lts.sh" | cut -d' ' -f1)
secured_marker="/root/fleet-secured-$image_id-$setup_hash"
# The refusal secure_host prints when a test run, running guest or reaper is
# active; the caller tells it apart from a failure by this exact text.
REFUSE_BUSY='REFUSE: a test run, running guest or reaper is active; the security setup waits'
# secure_host runs the security setup under the host lock and proves it from
# outside: a fresh key login afterwards, and a disposable guest reaching the
# internet.
secure_host() {
    local key_opts=("${opts[@]}" -o PreferredAuthentications=publickey -o PasswordAuthentication=no -o KbdInteractiveAuthentication=no)
    # Password login is turned off only on a server root's key already opens.
    ssh "${key_opts[@]}" "root@$ip" 'test -s /root/.ssh/authorized_keys && id -u | grep -qx 0' </dev/null || {
        echo 'REFUSE: root key login or /root/.ssh/authorized_keys not proven' >&2; return 1; }
    # The host-side lock covers the whole setup. "Active" is a non-empty
    # /root/fleet-active/ (one marker file per running job, marker.sh).
    ssh "${key_opts[@]}" "root@$ip" 'flock -n /root/fleet-run.lock bash -c '\''active=$(ls -A /root/fleet-active 2>/dev/null || true); test -z "$active" && test ! -e /root/fleet-reaping && test ! -e /root/fleet-hardening.active && guests=$(lxc list --format csv) && ! grep -q RUNNING <<< "$guests" && touch /root/fleet-hardening.active'\''' </dev/null || {
        echo "$REFUSE_BUSY" >&2; return 1; }
    local rc=0
    scp "${key_opts[@]}" -q "$ROOT/ops/setup-ubuntu-lts.sh" "root@$ip:/root/setup-ubuntu-lts.sh" || rc=$?
    # auto-updates reads ADMIN_EMAIL from setup's configuration file, and this
    # server mails nobody. The drop-in removed here was written by the retired
    # harden-host.sh; setup's own hardening.conf now carries those settings.
    ((rc)) || ssh "${key_opts[@]}" "root@$ip" 'test -e /root/.setup-ubuntu.env || echo "ADMIN_EMAIL=" > /root/.setup-ubuntu.env; rm -f /etc/ssh/sshd_config.d/00-statbus-lxd-fleet.conf' </dev/null || rc=$?
    ((rc)) || ssh "${key_opts[@]}" "root@$ip" 'bash /root/setup-ubuntu-lts.sh --non-interactive --only-stages "ssh-hardening auto-updates security-tools" --ssh-login-account root --ssh-max-startups 30:30:100 --no-automatic-reboot --no-statbus-ports --lxd-bridge lxdbr0' </dev/null || rc=$?
    # A new key-only login proves SSH still works with the firewall on.
    ((rc)) || ssh "${key_opts[@]}" "root@$ip" 'ufw status | grep -q "^Status: active"' </dev/null || rc=$?
    # The firewall can look right while it blocks the guests' NAT, so a
    # disposable guest proves DNS and an outbound connection, and is removed.
    ((rc)) || ssh "${key_opts[@]}" "root@$ip" 'bash -s' <<'REMOTE' || rc=$?
set -euo pipefail
guest=fleet-security-egress-check
if lxc info "$guest" >/dev/null 2>&1; then
    echo "REFUSE: the guest name $guest is reserved for this check and already exists" >&2
    exit 1
fi
trap 'lxc delete "$guest" --force >/dev/null 2>&1 || true' EXIT
lxc launch ubuntu:26.04 "$guest" </dev/null >/dev/null
for attempt in $(seq 1 30); do
    # </dev/null: lxc exec forwards stdin, which is the rest of this script.
    if lxc exec "$guest" -- getent ahostsv4 archive.ubuntu.com </dev/null >/dev/null 2>&1 &&
       lxc exec "$guest" -- timeout 8 bash -c 'echo >/dev/tcp/1.1.1.1/80' </dev/null >/dev/null 2>&1; then
        echo 'An LXD guest resolves names and reaches the internet through the firewall'
        exit 0
    fi
    sleep 2
done
echo 'An LXD guest could not resolve names or reach the internet with the firewall on' >&2
exit 1
REMOTE
    ssh "${opts[@]}" "root@$ip" 'rm -f /root/fleet-hardening.active' </dev/null || true
    return "$rc"
}
if ! ssh "${opts[@]}" "root@$ip" "test -e $secured_marker"; then
    # A changed setup-ubuntu-lts.sh may find a test guest running. When the
    # server already had its security setup from an earlier version, the
    # update waits for the next call with no guest running, and this call
    # goes on. A server that never had it, or any other failure, stops here.
    # fleet-hardened-* markers are from the retired harden-host.sh.
    secure_out=$(mktemp)
    if secure_host >"$secure_out" 2>&1; then
        cat "$secure_out" >&2
        rm -f "$secure_out"
        ssh "${opts[@]}" "root@$ip" "touch $secured_marker"
    else
        secure_rc=$?
        if grep -qF "$REFUSE_BUSY" "$secure_out" \
            && ssh "${opts[@]}" "root@$ip" "ls /root/fleet-secured-$image_id-* /root/fleet-hardened-$image_id-* 2>/dev/null | grep -q ."; then
            # The expected case, said in one line; GitHub Actions also marks
            # the run with it as a warning.
            warn=""
            [ "${GITHUB_ACTIONS:-}" = true ] && warn="::warning::"
            echo "${warn}The test server's security setup changed, but a test guest is running, so the update waits for the next start with none running. The earlier setup stays in force." >&2
            rm -f "$secure_out"
        else
            cat "$secure_out" >&2
            rm -f "$secure_out"
            exit "$secure_rc"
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
