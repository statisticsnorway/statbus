#!/usr/bin/env bash
# A hand-driven guest on the shared LXD fleet host: one command to get a box,
# one printed command to enter it, one command to remove it.
#
# Discovery is interactive, confirmation is scripted: when a behaviour is new
# or a scripted run fails, fork a guest here, drive the steps one at a time and
# observe each, then write or re-run the scenario script.
#
#   ops/lxd-fleet/guest.sh up NAME --pristine
#        a stock Ubuntu 26.04 guest: login user "ubuntu" (passwordless sudo)
#        with your SSH public keys, root SSH off, nothing else installed
#   ops/lxd-fleet/guest.sh up NAME --candidate LABEL [--checkpoint CP]
#        a fork of the candidate's installed checkpoint
#        (s2-base-LABEL-installed-LABEL-standalone by default; LABEL is a
#        release tag or a commit's 8-hex label). ./dev.sh test-install-recovery
#        0-happy-install builds that checkpoint for HEAD.
#   ops/lxd-fleet/guest.sh up NAME --base INSTANCE   fork any base's checkpoint
#   ops/lxd-fleet/guest.sh enter NAME [user]   shell in the guest (lxc exec)
#   ops/lxd-fleet/guest.sh ip NAME             the guest's bridge address
#   ops/lxd-fleet/guest.sh stop NAME           stop it and free its host slot
#   ops/lxd-fleet/guest.sh start NAME          take a slot and start it again
#   ops/lxd-fleet/guest.sh down NAME           delete it and release its marker
#   ops/lxd-fleet/guest.sh ls                  the manual guests on the host
#
# Every guest is named manual-NAME and labelled user.statbus.purpose=manual-guest;
# this script acts only on such guests. A running guest holds one admission
# slot (ops/lxd-fleet/admission.sh) under its own marker manual.NAME, so it
# counts against LXD_HOST_SLOTS like any fork, and the reaper keeps the host
# while it exists. Each command refreshes the marker; a guest left untouched
# for LXD_STALE_S (4 h) loses its marker to the sweep. Stop a guest you are
# not using; delete it when done.
#
# The host is LXD_HOST (root@IP) or the one ops/lxd-fleet/up.sh ramps.
{
set -euo pipefail
# ssh forwards LANG/LC_*; the host and guests have C.UTF-8, not a laptop locale.
export LANG=C.UTF-8 LC_ALL=C.UTF-8
ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
source "$ROOT/ops/lxd-fleet/marker.sh"
source "$ROOT/ops/lxd-fleet/admission.sh"

usage() { awk 'NR == 1 { next } /^#/ { sub(/^# ?/, ""); print; next } { exit }' "${BASH_SOURCE[0]}" >&2; exit 2; }
[ $# -ge 1 ] || usage
cmd=$1; shift
case "$cmd" in up|enter|ip|stop|start|down|ls) ;; *) usage ;; esac

# Resolved once: up.sh ramps the host when none runs and prints its address.
[ -n "${LXD_HOST:-}" ] || LXD_HOST=root@$("$ROOT/ops/lxd-fleet/up.sh")
host() { printf '%s' "$LXD_HOST"; }
HOST_OPTS=(-o BatchMode=yes -o StrictHostKeyChecking=accept-new -o ConnectTimeout=10)
remote() { local q; printf -v q '%q ' "$@"; LC_ALL=C command ssh "${HOST_OPTS[@]}" "$(host)" "$q"; }

guest_name() {
    [[ "${1:-}" =~ ^[a-z0-9][a-z0-9-]{0,40}$ ]] || { echo "Guest NAME must be lower-case letters, digits and '-', got: ${1:-}" >&2; exit 2; }
    printf 'manual-%s' "$1"
}
marker_of() { printf 'manual.%s' "$1"; }

# Refuse anything this script did not create.
require_ours() {
    local g=$1 purpose
    purpose=$(remote lxc config get "$g" user.statbus.purpose 2>/dev/null) || { echo "No guest $g on $(host)" >&2; exit 1; }
    [ "$purpose" = manual-guest ] || { echo "REFUSE: $g is not a manual guest (user.statbus.purpose=$purpose)" >&2; exit 1; }
}

take_slot() {
    local g=$1 id
    id=$(marker_of "$g")
    lxd_marker_acquire_wait "$(host)" "$id"
    echo "Waiting for a host slot (LXD_HOST_SLOTS=$LXD_HOST_SLOTS shared with fleet, smoke and arc runs)..." >&2
    lxd_slot_acquire "$(host)" "$id" "${GUEST_SLOT_WAIT_S:-3600}"
    remote lxc config set "$g" user.statbus.slot "$LXD_SLOT" </dev/null
}
free_slot() {
    local g=$1 slot
    slot=$(remote lxc config get "$g" user.statbus.slot 2>/dev/null || true)
    [ -z "$slot" ] || lxd_slot_release "$(host)" "$slot" "$(marker_of "$g")"
    remote lxc config unset "$g" user.statbus.slot </dev/null 2>/dev/null || true
}
# Keep the marker fresh while the operator works (the sweep removes stale ones).
touch_marker() { lxd_marker_acquire "$(host)" "$(marker_of "$1")" >/dev/null 2>&1 || true; }

guest_ip() {
    local g=$1 i ip
    for ((i = 0; i < 60; i++)); do
        ip=$(remote lxc list "$g" -c 4 -f csv | tr ' ' '\n' | grep -m1 -E '^10\.' || true)
        [ -n "$ip" ] && { printf '%s' "$ip"; return 0; }
        sleep 2
    done
    echo "Guest $g got no bridge address within 2 minutes" >&2; return 1
}

public_keys() {
    local keys
    if [ -n "${MANUAL_GUEST_PUBKEYS_FILE:-}" ]; then keys=$(cat "$MANUAL_GUEST_PUBKEYS_FILE")
    else keys=$(ssh-add -L 2>/dev/null | grep -E '^(ssh|ecdsa)-' || true)
        [ -n "$keys" ] || keys=$(cat "$HOME"/.ssh/id_*.pub 2>/dev/null || true)
    fi
    [ -n "$keys" ] || { echo "No SSH public key found (ssh-add -L, ~/.ssh/id_*.pub, or MANUAL_GUEST_PUBKEYS_FILE)" >&2; exit 1; }
    printf '%s\n' "$keys"
}

# A stock Ubuntu cloud image's first boot: user ubuntu with sudo and the
# operator's keys, no root over SSH. GUEST_SSH_PORT moves sshd the way an
# operator with a custom port has it (ssh.socket on Ubuntu 26.04).
pristine_user_data() {
    local port=${GUEST_SSH_PORT:-22}
    echo '#cloud-config'
    echo 'users:'
    echo '  - name: ubuntu'
    echo '    groups: [sudo]'
    echo '    shell: /bin/bash'
    echo '    sudo: "ALL=(ALL) NOPASSWD:ALL"'
    echo '    ssh_authorized_keys:'
    public_keys | sed 's/^/      - /'
    echo 'disable_root: true'
    echo 'packages: [openssh-server]'
    if [ "$port" != 22 ]; then
        cat <<EOF
write_files:
  - path: /etc/systemd/system/ssh.socket.d/port.conf
    content: |
      [Socket]
      ListenStream=
      ListenStream=0.0.0.0:$port
      ListenStream=[::]:$port
runcmd:
  - [systemctl, daemon-reload]
  - [systemctl, restart, ssh.socket]
EOF
    fi
}

# DHCP on the LXD bridge hands out the search domain .lxd, so `hostname -f`
# would answer NAME.lxd. A stock cloud server's hostname has no domain, which
# is what makes setup ask for the server's full name and put it in /etc/hosts:
# ignore the DHCP domain so the guest takes that path too.
pristine_network_config='version: 2
ethernets:
  eth0:
    dhcp4: true
    dhcp4-overrides:
      use-domains: false'

print_entry() {
    local g=$1 ip=$2 kind=$3 h port=${GUEST_SSH_PORT:-22}
    h=$(host)
    echo "Guest:   $g on $h ($ip)"
    if [ "$kind" = pristine ]; then
        echo "Enter:   ssh -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -J $h -p $port ubuntu@$ip"
    fi
    echo "Shell:   ops/lxd-fleet/guest.sh enter ${g#manual-}   (ssh -t $h lxc exec $g -- sudo -iu ${4:-root})"
    echo "Stop:    ops/lxd-fleet/guest.sh stop ${g#manual-}    Remove: ops/lxd-fleet/guest.sh down ${g#manual-}"
}

case "$cmd" in
up)
    [ $# -ge 2 ] || usage
    g=$(guest_name "$1"); shift
    mode=; base=; checkpoint=
    while [ $# -gt 0 ]; do
        case "$1" in
            --pristine) mode=pristine ;;
            --candidate) mode=fork; label=${2:?--candidate LABEL}; shift ;;
            --checkpoint) checkpoint=${2:?--checkpoint CP}; shift ;;
            --base) mode=fork; base=${2:?--base INSTANCE}; shift ;;
            *) usage ;;
        esac
        shift
    done
    [ -n "$mode" ] || usage
    if [ "$mode" = fork ] && [ -z "$base" ]; then
        safe=${label//[^a-zA-Z0-9-]/-}
        base="s2-base-$safe-${checkpoint:-installed-$safe-standalone}"
    fi
    if remote lxc info "$g" >/dev/null 2>&1; then
        require_ours "$g"
        echo "$g exists; showing it (ops/lxd-fleet/guest.sh down ${g#manual-} to start over)." >&2
        [ "$(remote lxc list "$g" -c s -f csv)" = RUNNING ] || { take_slot "$g"; remote lxc start "$g"; }
        touch_marker "$g"
        print_entry "$g" "$(guest_ip "$g")" "$(remote lxc config get "$g" user.statbus.kind)" statbus
        exit 0
    fi
    if [ "$mode" = fork ]; then
        remote lxc info "$base" 2>/dev/null | grep -qE '^\| checkpoint +\|' || {
            echo "No checkpoint at $base/checkpoint. Build the candidate's installed checkpoint first:" >&2
            echo "  ./dev.sh test-install-recovery 0-happy-install   (on a checkout at the candidate)" >&2
            exit 1; }
    fi
    lxd_marker_acquire_wait "$(host)" "$(marker_of "$g")"
    trap 'echo "up failed; removing the partial guest" >&2; remote lxc delete "$g" --force >/dev/null 2>&1 || true; lxd_slot_release_owned "$(host)" "$(marker_of "$g")" || true; lxd_marker_release "$(host)" "$(marker_of "$g")"' ERR
    lxd_slot_acquire "$(host)" "$(marker_of "$g")" "${GUEST_SLOT_WAIT_S:-3600}"
    slot=$LXD_SLOT
    owner="$(id -un)@$(hostname -s)"
    if [ "$mode" = pristine ]; then
        # lxc init reads stdin as YAML when stdin is not a terminal: </dev/null.
        remote lxc init ubuntu:26.04 "$g" -c security.nesting=true -c limits.cpu=2 -c limits.memory=6GiB \
            -c user.statbus.purpose=manual-guest -c user.statbus.kind=pristine -c "user.statbus.owner=$owner" \
            -c "user.statbus.slot=$slot" -c "cloud-init.user-data=$(pristine_user_data)" \
            -c "cloud-init.network-config=$pristine_network_config" </dev/null
    else
        remote lxc copy "$base/checkpoint" "$g" -c user.statbus.purpose=manual-guest -c user.statbus.kind=fork \
            -c "user.statbus.base=$base" -c "user.statbus.owner=$owner" -c "user.statbus.slot=$slot" </dev/null
    fi
    remote lxc start "$g"
    ip=$(guest_ip "$g")
    if [ "$mode" = pristine ]; then
        echo "Waiting for cloud-init (ubuntu user, sshd)..." >&2
        remote lxc exec "$g" -- cloud-init status --wait >/dev/null || true
        remote lxc exec "$g" -- bash -c 'id ubuntu >/dev/null && systemctl is-active --quiet ssh.socket || systemctl is-active --quiet ssh'
    fi
    trap - ERR
    print_entry "$g" "$ip" "$mode" "$([ "$mode" = pristine ] && echo ubuntu || echo statbus)"
    ;;
enter)
    g=$(guest_name "${1:-}"); require_ours "$g"; touch_marker "$g"
    user=${2:-}
    if [ -z "$user" ]; then
        [ "$(remote lxc config get "$g" user.statbus.kind)" = pristine ] && user=ubuntu || user=statbus
    fi
    [[ "$user" =~ ^[a-z_][a-z0-9_-]*$ ]] || { echo "Not a user name: $user" >&2; exit 2; }
    exec env LC_ALL=C.UTF-8 LANG=C.UTF-8 ssh -t "${HOST_OPTS[@]}" "$(host)" lxc exec "$g" -- sudo -iu "$user"
    ;;
ip)
    g=$(guest_name "${1:-}"); require_ours "$g"; touch_marker "$g"; guest_ip "$g"; echo
    ;;
stop)
    g=$(guest_name "${1:-}"); require_ours "$g"
    remote lxc stop "$g" --force 2>/dev/null || true
    free_slot "$g"; touch_marker "$g"
    echo "Stopped $g; its host slot is free. Start again: ops/lxd-fleet/guest.sh start ${g#manual-}"
    ;;
start)
    g=$(guest_name "${1:-}"); require_ours "$g"
    if [ "$(remote lxc list "$g" -c s -f csv)" != RUNNING ]; then take_slot "$g"; remote lxc start "$g"; fi
    touch_marker "$g"
    print_entry "$g" "$(guest_ip "$g")" "$(remote lxc config get "$g" user.statbus.kind)"
    ;;
down)
    g=$(guest_name "${1:-}")
    if ! remote lxc info "$g" >/dev/null 2>&1; then
        echo "No guest $g; nothing to delete."
    else
        require_ours "$g"
        free_slot "$g"
        remote lxc delete "$g" --force
        echo "Deleted $g."
    fi
    lxd_slot_release_owned "$(host)" "$(marker_of "$g")" || true
    lxd_marker_release "$(host)" "$(marker_of "$g")"
    ;;
ls)
    remote lxc list 'user.statbus.purpose=manual-guest' -c ns4 -f compact
    ;;
*) usage ;;
esac
exit
}
