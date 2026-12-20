#!/usr/bin/env bash
# A plain Ubuntu 26.04 server for testing setup.sh, install.sh and
# uninstall.sh by hand, exactly as an operator would on a fresh machine.
# It starts the way a stock Ubuntu cloud image does: the operator logs in as
# the sudo user "ubuntu" with their key, and root cannot log in over SSH.
# Nothing else is pre-configured: default hostname, no StatBus user, no
# firewall, no DNS name. The point is to prove the published scripts work on
# a default box, along the path most operators take (ubuntu, then sudo).
#
# The box is an LXD guest on the shared fleet host (default, MANUAL_BOX_ON=lxd:
# ready in about a minute, one admission slot, reached with ssh -J through the
# host) or a standalone Hetzner server (MANUAL_BOX_ON=hetzner: a real VM with
# its own kernel, public address and disk, and the offline/online firewall).
# 'up' records the choice in tmp/<name>.on; later commands follow it.
#
#   ops/manual-box.sh up       create the box (or show it if it exists)
#   ops/manual-box.sh ssh [user]
#                              log in (as ubuntu by default) to a tmux session
#                              ON THE BOX: a dropped connection leaves the shell
#                              and anything running in it alive; ssh again
#                              rejoins it. Detach with Ctrl-] d (the box's
#                              prefix, so it never clashes with a laptop tmux).
#   ops/manual-box.sh log [user]
#                              copy the box's session log to the laptop and
#                              print it (tail -f the file to follow along)
#   ops/manual-box.sh try-ssh [user]
#                              the "second terminal" login check setup asks
#                              for: logs in as user (statbus by default), runs
#                              id, logs out; no tmux, nothing else changes
#   ops/manual-box.sh cert [pfx|pem|check|remove]
#                              after setup: hand the box a test certificate the
#                              way an NSO would, into ~statbus/Documents/
#                              certificate-from-it: pfx (default) is a
#                              password-protected PFX as Windows exports it;
#                              pem is a fullchain.pem plus privkey.pem pair;
#                              check shows the certificate the site serves now;
#                              remove takes the handed-out files away again, so
#                              an install can start with no certificate to find
#   ops/manual-box.sh guide    print the test walkthrough (setup, certificate,
#                              install, health, uninstall)
#   ops/manual-box.sh offline  (Hetzner) cut the box off the internet the way an
#                              administrator would: a Hetzner Cloud firewall
#                              that drops all outbound traffic and all inbound
#                              except SSH on the box's ssh port, so logins
#                              (and the open tmux session) keep working
#   ops/manual-box.sh online   remove that firewall: full internet again
#   ops/manual-box.sh rebuild  wipe it back to a blank Ubuntu 26.04
#   ops/manual-box.sh down     delete it (billing stops; on LXD only this
#                              box's own guest is removed, its slot freed)
#   ops/manual-box.sh status   (or info) the box: address, live logins, ssh
#                              commands and session log
#
# Session log: everything the box's tmux session shows is appended on the box
# to ~<user>/manual-box-session.log and copied to the laptop as
# tmp/<name>-session.log (ubuntu) or tmp/<name>-<user>-session.log after every
# ssh exit and by status and log. That laptop file is what a person or an AI
# reads to see what happened on the box, including while disconnected.
#
# MANUAL_BOX_SSH_PORT=713 ops/manual-box.sh up (or rebuild) moves sshd to that
# port before anyone logs in, through ssh.socket as on Ubuntu 26.04 boxes in the
# field (Uganda listens on 713), so setup's custom-port path is exercised: its
# firewall stage must open OpenSSH (22) and that port and say so in the summary.
# Every command here then reaches the box on that port; set the
# same variable for later commands. Default 22.
#
# Cost: on LXD, a slot on the fleet host (stop work there and run down when
# done). On Hetzner, cx33 (4 cores, 8 GB) is about EUR 0.017 per hour, billed
# hourly. Delete it when the session is over.

# The whole script is one block, so bash reads it completely before running:
# an ssh session lasts hours, and editing this file meanwhile (a commit, a
# pull) changes nothing for the running copy. The block ends in exit.
{
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
# shellcheck disable=SC1090
source "${STATBUS_CREDENTIALS_FILE:-$ROOT/.env.credentials}"
: "${HCLOUD_TOKEN:?HCLOUD_TOKEN is required in .env.credentials}"
export HCLOUD_TOKEN

name=${MANUAL_BOX_NAME:-statbus-manual}
type=cx33
image=ubuntu-26.04
location=hel1
ssh_key='jorgen@veridit.no'
label=statbus-purpose=manual-box
log="$ROOT/tmp/$name-session.log"
box_log=manual-box-session.log
laptop_log() { if [ "$1" = ubuntu ]; then echo "$log"; else echo "$ROOT/tmp/$name-$1-session.log"; fi; }
ssh_port=${MANUAL_BOX_SSH_PORT:-22}
[[ "$ssh_port" =~ ^[0-9]+$ ]] && [ "$ssh_port" -ge 1 ] && [ "$ssh_port" -le 65535 ] \
    || { echo "MANUAL_BOX_SSH_PORT must be a port number, got: $ssh_port" >&2; exit 1; }
# Where the box lives: an LXD guest on the shared fleet host (the default:
# ready in a minute, no Hetzner address of its own) or a standalone Hetzner
# server (a real VM: its own kernel, public address and 40 GB disk, and the
# Hetzner firewall behind offline/online). 'up' records the choice in
# tmp/<name>.on and every later command follows it; MANUAL_BOX_ON=lxd|hetzner
# picks it for 'up'.
on_file="$ROOT/tmp/$name.on"
recorded_on=$(cat "$on_file" 2>/dev/null || true)
on=${MANUAL_BOX_ON:-${recorded_on:-lxd}}
case "$on" in lxd|hetzner) ;; *) echo "MANUAL_BOX_ON must be lxd or hetzner, got: $on" >&2; exit 1 ;; esac
if [ -n "$recorded_on" ] && [ "$on" != "$recorded_on" ] && [ "${1:-}" != guide ]; then
    echo "REFUSE: box '$name' is on $recorded_on; run ops/manual-box.sh down first, then up with MANUAL_BOX_ON=$on" >&2; exit 1
fi
# The LXD guest is reached through the fleet host (ssh -J). Resolved on first
# use: up.sh ramps the host when none runs and prints its address.
lxd_host() {
    [ -n "${LXD_HOST:-}" ] || LXD_HOST=root@$(LANG=C.UTF-8 LC_ALL=C.UTF-8 "$ROOT/ops/lxd-fleet/up.sh")
    export LXD_HOST
}
guest() { GUEST_SSH_PORT=$ssh_port "$ROOT/ops/lxd-fleet/guest.sh" "$@"; }
# Every ssh to the box goes through this, so a moved port applies everywhere.
# A guest's bridge address is reused by later guests: its host key is not kept.
ssh_jump=()
if [ "$on" = lxd ] && [ "${1:-}" != guide ] && [ -n "${1:-}" ]; then
    lxd_host
    ssh_jump=(-J "$LXD_HOST" -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR)
fi
ssh() { command ssh -p "$ssh_port" ${ssh_jump[@]+"${ssh_jump[@]}"} "$@"; }
# The login user of a stock Ubuntu cloud image. Setup later adds devops and
# statbus; the guide reaches statbus with sudo -iu, as an operator would.
login_user=ubuntu

# ssh forwards LANG and LC_* (the default SendEnv), and a plain Ubuntu box has
# only C.UTF-8 and en_US.UTF-8, so a laptop locale such as nb_NO.UTF-8 makes
# every remote shell warn "cannot change locale". C.UTF-8 exists on every
# Ubuntu box; this script's ssh sessions use it.
export LANG=C.UTF-8 LC_ALL=C.UTF-8
unset LANGUAGE

describe() { hcloud server describe "$name" -o json 2>/dev/null || true; }

# Hetzner's Ubuntu image has only root with the chosen key. This cloud-init
# makes it look like a stock Ubuntu cloud image instead: an "ubuntu" user with
# passwordless sudo and the same key, and no root login over SSH.
stock_ubuntu_user_data() {
    local key
    key=$(hcloud ssh-key describe "$ssh_key" -o json | jq -er '.public_key')
    cat <<EOF
#cloud-config
users:
  - name: $login_user
    groups: [sudo]
    shell: /bin/bash
    sudo: "ALL=(ALL) NOPASSWD:ALL"
    ssh_authorized_keys:
      - $key
disable_root: true
EOF
    # A moved SSH port: ssh.socket listens on it instead of 22, before the first
    # login, as an operator who moved SSH would have it.
    if [ "$ssh_port" != 22 ]; then
        cat <<EOF
write_files:
  - path: /etc/systemd/system/ssh.socket.d/port.conf
    content: |
      [Socket]
      ListenStream=
      ListenStream=0.0.0.0:$ssh_port
      ListenStream=[::]:$ssh_port
runcmd:
  - [systemctl, daemon-reload]
  - [systemctl, restart, ssh.socket]
EOF
    fi
}

# A same-name server that is not labelled as ours is someone else's: refuse.
require_ours() {
    local server=$1
    [ "$(jq -r '.labels["statbus-purpose"] // empty' <<<"$server")" = manual-box ] \
        || { echo "REFUSE: server '$name' exists but is not labelled $label" >&2; exit 1; }
}

wait_for_ssh() {
    local ip=$1 i
    ssh-keygen -R "$ip" >/dev/null 2>&1 || true
    ssh-keygen -R "[$ip]:$ssh_port" >/dev/null 2>&1 || true
    for ((i = 0; i < 90; i++)); do
        if ssh -o BatchMode=yes -o StrictHostKeyChecking=accept-new -o ConnectTimeout=5 "$login_user@$ip" 'sudo -n true' 2>/dev/null; then
            return 0
        fi
        sleep 2
    done
    echo "SSH as $login_user (with sudo) did not answer on $ip within 3 minutes" >&2
    exit 1
}

# The box's address: the Hetzner server's public IPv4, or the LXD guest's
# bridge address (reached through the fleet host).
box_ip() {
    local server
    if [ "$on" = lxd ]; then
        guest ip "$name" 2>/dev/null | grep -m1 . || { echo "No LXD guest for '$name'; run: ops/manual-box.sh up" >&2; exit 1; }
        return 0
    fi
    server=$(describe)
    [ -n "$server" ] || { echo "No server '$name'; run: ops/manual-box.sh up" >&2; exit 1; }
    require_ours "$server"
    jq -er '.public_net.ipv4.ip' <<<"$server"
}

show() {
    local ip=$1 where plain logins user
    if [ "$on" = lxd ]; then
        where="LXD guest manual-$name on $LXD_HOST ($ip, Ubuntu 26.04)"
        plain="ssh -J $LXD_HOST -p $ssh_port <user>@$ip"
    else
        where="$ip ($type, $image, $location), created $(describe | jq -r '.created')"
        plain="ssh -p $ssh_port <user>@$ip"
    fi
    # Which accounts take this key right now (ubuntu always; devops and
    # statbus once setup has created them). A quick BatchMode probe each.
    logins=""
    for user in "$login_user" devops statbus; do
        if ssh -o BatchMode=yes -o ConnectTimeout=5 "$user@$ip" true 2>/dev/null; then
            logins="${logins:+$logins, }$user"
            fetch_log "$ip" "$user" || true
        fi
    done
    cat <<EOF
Box:          $name, $where
Site name:    $cert_domain (not in DNS; the test certificate covers it)
Logins now:   ${logins:-none answer yet}

Log in:       ops/manual-box.sh ssh [user]      (tmux on the box survives a drop, default $login_user)
Plain ssh:    $plain
Internet:     $(net_state)
Session log:  $log   (ops/manual-box.sh log prints it)
Walkthrough:  ops/manual-box.sh guide
EOF
}

# The firewall 'offline' applies. Hetzner Cloud firewalls are stateful and,
# per direction, drop whatever no rule allows once that direction has a rule.
# Inbound: only the ssh port. Outbound: one rule to a documentation address
# (192.0.2.1, TEST-NET-1, reaches nothing), so every real destination is
# dropped. Replies to the allowed inbound SSH still flow.
fw_name="$name-offline"
net_state() {
    [ "$on" = hetzner ] || { echo "online (LXD guest; offline/online need MANUAL_BOX_ON=hetzner)"; return 0; }
    if hcloud firewall describe "$fw_name" -o json 2>/dev/null \
        | jq -e '[.applied_to[]? | select(.type == "server")] | length > 0' >/dev/null 2>&1; then
        echo "OFFLINE (firewall $fw_name: only SSH on port $ssh_port in, nothing out; undo: ops/manual-box.sh online)"
    else
        echo "online"
    fi
}
fw_rules() {
    printf '%s\n' "[
  {\"direction\": \"in\", \"protocol\": \"tcp\", \"port\": \"$ssh_port\", \"source_ips\": [\"0.0.0.0/0\", \"::/0\"], \"description\": \"SSH only\"},
  {\"direction\": \"out\", \"protocol\": \"tcp\", \"port\": \"9\", \"destination_ips\": [\"192.0.2.1/32\"], \"description\": \"nothing real: all other egress is dropped\"}
]"
}

# The operator walkthrough for a manual test run, so the box carries its own
# instructions. Each step is what a real operator does, plus the checks that
# turn the run into ticket evidence. The site name and certificate details
# are the ones 'cert' produces. The box tests the newest release candidate:
# every command goes through statbus.org/rc/ (STATBUS-570), which runs that
# candidate's own scripts and installs it. The Release line names it, read
# the same way (newest prerelease), so the run's evidence names its version.
guide_text() {
    local release
    release=$(gh release list --limit 20 --exclude-drafts --json tagName,isPrerelease \
        -q '[.[] | select(.isPrerelease)][0].tagName') \
        || { echo "Cannot list releases with gh; run gh auth login." >&2; exit 1; }
    cat <<GUIDE
  Release:           $release (the newest candidate; statbus.org/rc/ runs it)
  1. Log in:         ops/manual-box.sh ssh      (you are $login_user, a sudo user; SSH on port $ssh_port)
  2. Root shell:     sudo -i
  3. Setup:          curl -fsSL https://statbus.org/rc/setup.sh | bash
                     Full name of this server: $cert_domain
                     At "Did that connect?": on your laptop run
                     ops/manual-box.sh try-ssh statbus, then answer y
                     With MANUAL_BOX_SSH_PORT set: the firewall stage says it
                     allows OpenSSH (22) and $ssh_port/tcp, and so does the summary
  4. Certificate:    on your laptop: ops/manual-box.sh cert      (a Windows-style PFX)
                     or: ops/manual-box.sh cert pem          (fullchain.pem + privkey.pem)
  5. Install:        from the root shell: sudo -iu statbus
                     (or log in again directly: ops/manual-box.sh ssh statbus)
                     curl -fsSL https://statbus.org/rc/install.sh | bash
                     Domain: $cert_domain
                     Country name: United Nations, country code: un
                     (a test box serves no real country; un is in the
                     country list, so the installer accepts it without a note)
                     Certificate: yes, pick ~/Documents/certificate-from-it,
                     password $cert_password
  6. Health:         cd ~/statbus && ./sb monitor status; curl -s https://$cert_domain/monitor
  7. Uninstall:      (as statbus) curl -fsSL https://statbus.org/rc/uninstall.sh | bash
                     (keep users, credentials and the database backup: the defaults)
  8. Reinstall:      (as statbus) step 5 again; it ends by naming the newest kept backup and ./sb db restore
  Start over:        ops/manual-box.sh rebuild
GUIDE
}

# The shell lives in tmux on the box, so a dropped laptop connection leaves it
# (and a running install) alive; ssh again rejoins the same session. The box's
# tmux has no status bar and the prefix Ctrl-], so a laptop tmux keeps Ctrl-b.
# pipe-pane appends everything the session shows to ~/manual-box-session.log on
# the box, written even while nobody is connected. fetch_log copies it over the
# laptop log: the box's file is the whole session, so the copy is complete.
remote_session() {
    cat <<EOF
if ! tmux has-session -t =manual-box 2>/dev/null; then
    printf '\n===== %s session start as %s %s =====\n' '$name' "\$(id -un)" "\$(date -u +%Y-%m-%dT%H:%M:%SZ)" >> ~/$box_log
    tmux new-session -d -s manual-box -x 200 -y 50
    tmux set-option -g status off \; set-option -g prefix C-] \; unbind-key C-b \; bind-key C-] send-prefix
    tmux pipe-pane -o -t =manual-box: 'cat >> ~/$box_log'
fi
exec tmux attach-session -t =manual-box
EOF
}
fetch_log() {
    local ip=$1 user=$2 dest tmp
    dest=$(laptop_log "$user"); tmp="$dest.part"
    mkdir -p "$(dirname "$dest")"
    if ssh -o BatchMode=yes -o ConnectTimeout=10 "$user@$ip" "cat ~/$box_log 2>/dev/null || true" > "$tmp" 2>/dev/null && [ -s "$tmp" ]; then
        mv "$tmp" "$dest"
    else
        rm -f "$tmp"; return 1
    fi
}
connect() {
    local ip=$1 user=$2 rc=0
    ssh -t -o StrictHostKeyChecking=accept-new "$user@$ip" "$(remote_session)" || rc=$?
    fetch_log "$ip" "$user" || true
    echo "Session log: $(laptop_log "$user")   (the box session keeps running; ops/manual-box.sh ssh $user rejoins it)" >&2
    return "$rc"
}

# The certificate an NSO hands over, recreated for a box with no public name:
# a password-protected PFX for the site name, signed by a throwaway test CA,
# copied into the operator's home the way someone would scp it there. The CA
# goes into the box's trust store, standing in for the public CA a real
# certificate chains to, so the installer's verified site check can pass.
# Nothing else on the box changes. The password is a fixed test value, not a
# secret: the certificate is for this throwaway box only.
cert_domain=statbus-manual.statbus-test.local
cert_password=manual-box-test
give_certificate() {
    local ip=$1 domain=$2 format=$3
    [[ "$domain" =~ ^[a-zA-Z0-9.-]+$ ]] || { echo "Not a host name: $domain" >&2; exit 1; }
    ssh -o BatchMode=yes "$login_user@$ip" "sudo DOMAIN='$domain' PASSWORD='$cert_password' FORMAT='$format' bash -s" <<'REMOTE'
set -euo pipefail
if ! id statbus >/dev/null 2>&1; then
    echo "There is no statbus user yet. Run setup first; the certificate goes into its home." >&2
    exit 1
fi
home=$(getent passwd statbus | cut -d: -f6)
work=$(mktemp -d); trap 'rm -rf "$work"' EXIT
# One test CA per box, kept under /root, so a PFX and a PEM pair handed out by
# separate runs both chain to the CA in the trust store.
ca_dir=/root/statbus-manual-box-test-ca
if [ ! -s "$ca_dir/ca.key" ]; then
    install -d -m 0700 "$ca_dir"
    openssl req -x509 -newkey rsa:2048 -nodes -days 30 -sha256 \
        -subj '/CN=StatBus manual-box test CA' -keyout "$ca_dir/ca.key" -out "$ca_dir/ca.crt" 2>/dev/null
fi
cp "$ca_dir/ca.key" "$ca_dir/ca.crt" "$work/"
# One site certificate per box too: `cert` and `cert pem` export the same
# certificate in two formats, as an NSO given both files would have it.
if [ ! -s "$ca_dir/site.key" ]; then
    openssl req -newkey rsa:2048 -nodes -sha256 -subj "/CN=*.${DOMAIN#*.}" \
        -keyout "$ca_dir/site.key" -out "$ca_dir/site.csr" 2>/dev/null
    printf 'subjectAltName=DNS:%s,DNS:*.%s\nextendedKeyUsage=serverAuth\n' "$DOMAIN" "${DOMAIN#*.}" > "$ca_dir/ext"
    openssl x509 -req -in "$ca_dir/site.csr" -CA "$ca_dir/ca.crt" -CAkey "$ca_dir/ca.key" -CAcreateserial \
        -days 30 -sha256 -extfile "$ca_dir/ext" -out "$ca_dir/site.crt" 2>/dev/null
fi
cp "$ca_dir/site.key" "$ca_dir/site.crt" "$work/"
dest="$home/Documents/certificate-from-it"
install -d -o statbus -g statbus -m 0755 "$home/Documents" "$dest"
if [ "$FORMAT" = pem ]; then
    # The pair most Linux CA tools hand out: the site certificate followed by
    # its chain, and the private key in its own file.
    cat "$work/site.crt" "$work/ca.crt" > "$dest/fullchain.pem"
    install -m 0600 "$work/site.key" "$dest/privkey.pem"
    chown statbus:statbus "$dest/fullchain.pem" "$dest/privkey.pem"; chmod 0644 "$dest/fullchain.pem"
    placed="$dest/fullchain.pem and $dest/privkey.pem"
else
    pfx="$dest/wildcard_${DOMAIN#*.}.pfx"
    openssl pkcs12 -export -inkey "$work/site.key" -in "$work/site.crt" -certfile "$work/ca.crt" \
        -passout "pass:$PASSWORD" -out "$pfx"
    chown statbus:statbus "$pfx"; chmod 0600 "$pfx"
    placed="$pfx"
fi
install -m 0644 "$work/ca.crt" /usr/local/share/ca-certificates/statbus-manual-box-test-ca.crt
update-ca-certificates >/dev/null 2>&1
echo "Placed:   $placed"
echo "Covers:   $DOMAIN and *.${DOMAIN#*.} (valid 30 days)"
[ "$FORMAT" = pem ] || echo "Password: $PASSWORD"
echo "Trusted:  the test CA is in this box's trust store"
REMOTE
    cat <<EOF

Use it like an operator: step 5 of the walkthrough (ops/manual-box.sh guide).
EOF
}

case "${1:-}" in
up)
    if [ "$on" = lxd ]; then
        mkdir -p "$(dirname "$on_file")"; echo lxd > "$on_file"
        guest up "$name" --pristine >&2
        ip=$(box_ip)
        wait_for_ssh "$ip"
        show "$ip"
        exit
    fi
    server=$(describe)
    if [ -z "$server" ]; then
        hcloud server create --name "$name" --type "$type" --image "$image" \
            --location "$location" --ssh-key "$ssh_key" --label "$label" \
            --user-data-from-file <(stock_ubuntu_user_data) >/dev/null
        server=$(describe)
    fi
    require_ours "$server"
    mkdir -p "$(dirname "$on_file")"; echo hetzner > "$on_file"
    wait_for_ssh "$(jq -er '.public_net.ipv4.ip' <<<"$server")"
    show "$(jq -er '.public_net.ipv4.ip' <<<"$server")"
    ;;
ssh|connect)
    [[ "${2:-$login_user}" =~ ^[a-z_][a-z0-9_-]*$ ]] || { echo "Not a user name: ${2:-}" >&2; exit 1; }
    connect "$(box_ip)" "${2:-$login_user}"
    ;;
log)
    [[ "${2:-$login_user}" =~ ^[a-z_][a-z0-9_-]*$ ]] || { echo "Not a user name: ${2:-}" >&2; exit 1; }
    user=${2:-$login_user}
    fetch_log "$(box_ip)" "$user" || echo "Could not refresh from the box; showing the last copy." >&2
    cat "$(laptop_log "$user")" 2>/dev/null || { echo "No session log yet: $(laptop_log "$user")" >&2; exit 1; }
    ;;
try-ssh)
    # Setup's SSH stage asks the operator to prove a new login works from a
    # second terminal before it disables passwords. This is that login: a
    # fresh ssh as the user, no tmux, so the open walkthrough session is left
    # alone. BatchMode: a key that does not work fails instead of prompting.
    user=${2:-statbus}
    [[ "$user" =~ ^[a-z_][a-z0-9_-]*$ ]] || { echo "Not a user name: $user" >&2; exit 1; }
    ip=$(box_ip)
    echo "ssh -p $ssh_port ${ssh_jump[*]:+-J $LXD_HOST }$user@$ip"
    if ssh -o BatchMode=yes -o ConnectTimeout=10 "$user@$ip" 'echo "Logged in as $(id -un) on $(hostname)"'; then
        echo "That connected: answer y."
    else
        echo "That did not connect: answer n, and fix the access first." >&2
        exit 1
    fi
    ;;
cert)
    format=${2:-pfx}
    case "$format" in
        pfx|pem) ;;
        check|remove) ;;
        *) echo "Usage: ops/manual-box.sh cert [pfx|pem|check|remove]   (pfx is a Windows-style PFX export; pem is fullchain.pem + privkey.pem; check shows what the site serves; remove takes the handed-out files away)" >&2; exit 2 ;;
    esac
    ip=$(box_ip)
    if [ "$format" = check ]; then
        # Asked on the box itself: the site name is not in DNS, so only the
        # box resolves it (setup put it in /etc/hosts) and trusts the test CA.
        ssh -o BatchMode=yes "$login_user@$ip" "DOMAIN='$cert_domain' bash -s" <<'REMOTE'
cert=$(echo | openssl s_client -connect 127.0.0.1:443 -servername "$DOMAIN" 2>/dev/null | openssl x509 -noout -subject -issuer -enddate 2>/dev/null)
if [ -z "$cert" ]; then
    echo "https://$DOMAIN serves no certificate (nothing answers on 443, or the TLS handshake fails)."
    exit 1
fi
printf '%s\n' "$cert" | sed -e 's/^subject=/Serves:   /' -e 's/^issuer=/Issuer:   /' -e 's/^notAfter=/Expires:  /'
code=$(curl -sS -o /dev/null -w '%{http_code}' --max-time 10 "https://$DOMAIN/" 2>/dev/null)
echo "HTTPS:    https://$DOMAIN/ answers HTTP ${code:-none} with a trusted certificate"
REMOTE
        exit $?
    fi
    if [ "$format" = remove ]; then
        # Only the folder `cert` hands out. The test CA stays in the trust
        # store and under /root, so a later `cert` gives the same certificate
        # and an installed copy keeps verifying.
        ssh -o BatchMode=yes "$login_user@$ip" 'sudo bash -s' <<'REMOTE'
set -euo pipefail
home=$(getent passwd statbus | cut -d: -f6)
[ -n "$home" ] || { echo "There is no statbus user."; exit 0; }
dest="$home/Documents/certificate-from-it"
if [ -d "$dest" ]; then
    rm -rf -- "$dest"
    echo "Removed:  $dest"
else
    echo "Nothing to remove: $dest does not exist."
fi
REMOTE
        exit $?
    fi
    give_certificate "$ip" "$cert_domain" "$format"
    ;;
guide)
    guide_text
    ;;
offline|online)
    # The Hetzner Cloud firewall is what cuts the box off; an LXD guest has none.
    [ "$on" = hetzner ] || { echo "offline/online use a Hetzner Cloud firewall: run the box with MANUAL_BOX_ON=hetzner" >&2; exit 1; }
    server=$(describe)
    [ -n "$server" ] || { echo "No server '$name'; run: ops/manual-box.sh up" >&2; exit 1; }
    require_ours "$server"
    if [ "$1" = offline ]; then
        if hcloud firewall describe "$fw_name" >/dev/null 2>&1; then
            hcloud firewall replace-rules "$fw_name" --rules-file <(fw_rules) >/dev/null
        else
            hcloud firewall create --name "$fw_name" --label "$label" --rules-file <(fw_rules) >/dev/null
        fi
        if [ "$(net_state)" = online ]; then
            hcloud firewall apply-to-resource "$fw_name" --type server --server "$name" >/dev/null
        fi
    elif hcloud firewall describe "$fw_name" >/dev/null 2>&1; then
        [ "$(net_state)" = online ] \
            || hcloud firewall remove-from-resource "$fw_name" --type server --server "$name" >/dev/null
        hcloud firewall delete "$fw_name" >/dev/null
    fi
    echo "Internet: $(net_state)"
    ;;
rebuild)
    if [ "$on" = lxd ]; then
        box_ip >/dev/null
        guest down "$name" >&2
        guest up "$name" --pristine >&2
        ip=$(box_ip)
        wait_for_ssh "$ip"
        show "$ip"
        exit
    fi
    server=$(describe)
    [ -n "$server" ] || { echo "No server '$name'; run: ops/manual-box.sh up" >&2; exit 1; }
    require_ours "$server"
    hcloud server rebuild "$name" --image "$image" \
        --user-data-from-file <(stock_ubuntu_user_data) >/dev/null
    wait_for_ssh "$(jq -er '.public_net.ipv4.ip' <<<"$server")"
    show "$(jq -er '.public_net.ipv4.ip' <<<"$server")"
    ;;
down)
    if [ "$on" = lxd ]; then
        # guest.sh deletes only its own manual-<name> guest and its marker.
        guest down "$name"
        rm -f "$on_file"
        exit
    fi
    server=$(describe)
    [ -n "$server" ] || { echo "No server '$name'; nothing to delete."; rm -f "$on_file"; exit 0; }
    require_ours "$server"
    ip=$(jq -er '.public_net.ipv4.ip' <<<"$server")
    hcloud server delete "$name" >/dev/null
    hcloud firewall delete "$fw_name" >/dev/null 2>&1 || true
    ssh-keygen -R "$ip" >/dev/null 2>&1 || true
    ssh-keygen -R "[$ip]:$ssh_port" >/dev/null 2>&1 || true
    rm -f "$on_file"
    echo "Deleted $name ($ip). Billing has stopped."
    ;;
status|info)
    if [ "$on" = lxd ]; then
        ip=$(guest ip "$name" 2>/dev/null) || { echo "No LXD guest for '$name'."; exit 0; }
        show "$ip"
        exit
    fi
    server=$(describe)
    [ -n "$server" ] || { echo "No server '$name'."; exit 0; }
    require_ours "$server"
    show "$(jq -er '.public_net.ipv4.ip' <<<"$server")"
    ;;
*)
    # The header comment is the help: every line up to the first non-comment.
    awk 'NR == 1 { next } /^#/ { sub(/^# ?/, ""); print; next } { exit }' "$0" \
        | sed '/^Cost:/,$d'
    exit 2
    ;;
esac
exit
}
