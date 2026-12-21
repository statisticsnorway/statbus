#!/usr/bin/env bash
# A Kubernetes development box for the Helm chart work (hug task 3rpv14):
# a clean Ubuntu 26.04 server with k3s, Helm, sops and age, plus one GitOps
# controller, Argo CD or Flux. Two flavours run side by side as two servers,
# so the chart can be developed against both:
#
#   ops/k8s-box.sh argo up       create statbus-k8s-argo and install Argo CD
#   ops/k8s-box.sh flux up       create statbus-k8s-flux and install Flux
#   ops/k8s-box.sh manual up     create statbus-k8s-manual, a box to try StatBus on
#                                Kubernetes by hand (install.sh --k8s from the
#                                laptop, the Argo CD UI, the site), apart from
#                                the test boxes. Its stack is chosen at up and
#                                rebuild with K8S_BOX_STACK: argo (default: k3s,
#                                Traefik, Argo CD, as a partner runs it) or flux
#                                (k3s, Flux, Caddy as the LoadBalancer)
#
# Every command takes the flavour first:
#   ops/k8s-box.sh <flavour>   up       create the server and provision it
#                                       (or show it if it exists; re-running
#                                       provisions again, which is idempotent)
#   ops/k8s-box.sh <flavour>   ssh      log in as root
#   ops/k8s-box.sh <flavour>   env      print the env file for scripts and make
#                                       sure the tunnel it names is running:
#                                       eval "$(ops/k8s-box.sh argo env)"
#                                       then kubectl, helm, sops, argocd work
#   ops/k8s-box.sh <flavour>   tunnel [up|down|status|attach]
#                                       the laptop-to-box ssh tunnel, kept in
#                                       tmux session statbus-k8s-<flavour>-tunnel
#                                       (reconnects by itself; attach to watch
#                                       or stop it). up, env, ui and kubeconfig
#                                       start it; down and rebuild replace it.
#                                       Local ports: argo API 16443, UI 18080;
#                                       flux API 26443; manual API 36443,
#                                       UI 38080 (argo stack)
#   ops/k8s-box.sh <flavour>   ui       argo only: open https://localhost:18080
#                                       (password in the env file)
#   ops/k8s-box.sh <flavour>   kubeconfig
#                                       print the kubeconfig path (tunnel up)
#   ops/k8s-box.sh <flavour>   rebuild  wipe back to blank Ubuntu and provision
#   ops/k8s-box.sh <flavour>   git      test prerequisite, part of up: Soft
#                                       Serve stands in for the partner's Git
#                                       host (repository site, deploy key with
#                                       write access); writes STATBUS_SITE_*
#                                       to the env file for ops/k8s/site-up.sh
#   ops/k8s-box.sh <flavour>   down     delete it (billing stops)
#   ops/k8s-box.sh <flavour>   hold ID | release ID
#                                       mark a job active on the box (a file
#                                       under /root/k8s-active), so reap
#                                       leaves it alone; release on exit
#   ops/k8s-box.sh <flavour>   claim ID | unclaim ID
#                                       take the box for one job that changes
#                                       it, refusing (exit 43, naming the
#                                       holder) while another job has it
#                                       (ops/k8s/box-claim.sh). site-up, the
#                                       gate scripts, up, rebuild and down
#                                       claim it themselves, under
#                                       K8S_BOX_CLAIM when a parent job set
#                                       it.
#   ops/k8s-box.sh <flavour>   reap     delete the box only when it is idle:
#                                       no held job and no use for
#                                       K8S_BOX_IDLE_S (default 1 hour:
#                                       Hetzner bills by the hour). Use is the
#                                       /root/last-k8s-activity stamp that
#                                       env, ssh, hold and release refresh.
#                                       Holds older than 8 hours count as
#                                       left by a killed job and are swept.
#                                       Exit 42 means 'not idle yet'.
#   ops/k8s-box.sh <flavour>   status   address, versions, cluster state
#
# Secrets: tmp/<name>/age.key (kept across rebuild and down, reused by up),
# tmp/<name>/argocd-admin-password and tmp/<name>/kubeconfig, all mode 600
# and gitignored. For scripts, tmp/<name>/env holds every value as KEY=value
# (K8S_BOX_IP, K8S_BOX_SSH, K8S_BOX_KNOWN_HOSTS, KUBECONFIG, SOPS_AGE_KEY_FILE,
# SOPS_AGE_RECIPIENTS, ARGOCD_SERVER, ARGOCD_ADMIN_PASSWORD, tunnel names).
#
# Versions: K8S_BOX_K3S_VERSION, K8S_BOX_ARGOCD_VERSION, K8S_BOX_FLUX_VERSION
# pin a release; empty means the current stable one, recorded by status.
# K8S_BOX_LOCATION (default hel1) and K8S_BOX_TYPE (default cx43) choose
# where and how big; hel1 sometimes has no cx43 capacity, then use fsn1.
#
# Cost: cx43 (8 cores, 16 GB) is about EUR 0.03 per hour, billed hourly.
# Delete it when the session is over.

# One block, so bash reads it all before running (see ops/manual-box.sh).
{
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
# shellcheck disable=SC1090
source "${STATBUS_CREDENTIALS_FILE:-$ROOT/.env.credentials}"
: "${HCLOUD_TOKEN:?HCLOUD_TOKEN is required in .env.credentials}"
export HCLOUD_TOKEN

usage() {
    awk 'NR == 1 { next } /^#/ { sub(/^# ?/, ""); print; next } { exit }' "$0" | sed '/^Cost:/,$d'
    exit 2
}

flavour=${1:-}
case "$flavour" in argo|flux|manual) ;; *) usage ;; esac
cmd=${2:-}

name=statbus-k8s-$flavour
type=${K8S_BOX_TYPE:-cx43}
image=ubuntu-26.04
location=${K8S_BOX_LOCATION:-hel1}
ssh_key='jorgen@veridit.no'
label=statbus-purpose=k8s-box
# The box's secrets live on the laptop, gitignored under tmp/: the age key
# (the source of truth: uploaded on every up/rebuild, so a rebuilt box can
# still decrypt files encrypted to it) and the Argo CD admin password.
secrets_dir="$ROOT/tmp/$name"
age_key_file="$secrets_dir/age.key"
env_file="$secrets_dir/env"
git_dir="$secrets_dir/git"
# The box's host key, in a file of its own: up records it on first contact
# (after deleting a rebuilt box's old one) and every ssh to the box reads it.
# The operator's ~/.ssh/known_hosts is never touched, so boxes brought up
# side by side cannot drop each other's key from a shared file.
known_hosts="$secrets_dir/known_hosts"
box_ssh() { ssh -o UserKnownHostsFile="$known_hosts" -o StrictHostKeyChecking=accept-new "$@"; }
# claim_box claim|unclaim JOB: the box's exclusive claim (ops/k8s/box-claim.sh,
# run on the box), for jobs that change the box.
claim_box() { box_ssh -o BatchMode=yes "root@$ip" "bash -s $1 $2" < "$(dirname "$0")/k8s/box-claim.sh"; }
# own_claim IP: up, rebuild and down change the box, so they claim it, under
# the parent job's claim (K8S_BOX_CLAIM) or their own, given up on exit.
# claim_job names it, for rebuild to claim the wiped box again.
own_claim() {
    ip=$1
    if [ -n "${K8S_BOX_CLAIM:-}" ]; then claim_job=$K8S_BOX_CLAIM; claim_box claim "$claim_job" || exit
    else
        claim_job=k8s-box-$cmd-$$
        claim_box claim "$claim_job" || exit
        # shellcheck disable=SC2064
        trap "claim_box unclaim $claim_job >/dev/null 2>&1 || true" EXIT
    fi
}
# The stack: argo and flux are their own; manual's is chosen at up and
# rebuild (K8S_BOX_STACK, default argo) and recorded in its secrets folder,
# so every later command, and a rebuild without K8S_BOX_STACK, follows it.
case "$flavour" in
    manual)
        stack_file="$secrets_dir/stack"
        stack=${K8S_BOX_STACK:-$(cat "$stack_file" 2>/dev/null || echo argo)}
        case "$stack" in argo|flux) ;; *) echo "K8S_BOX_STACK is argo or flux, not '$stack'" >&2; exit 2 ;; esac
        if [ "$cmd" = up ] || [ "$cmd" = rebuild ]; then
            mkdir -p "$secrets_dir" && chmod 700 "$secrets_dir" && echo "$stack" > "$stack_file"
        fi
        ;;
    *) stack=$flavour ;;
esac
# The laptop reaches the box only through one ssh tunnel, kept alive in a
# detached tmux session with a fixed name, so scripts and people find it the
# same way: tmux attach -t statbus-k8s-argo-tunnel. Fixed local ports per
# flavour let the argo and flux boxes tunnel at the same time.
tunnel_session=$name-tunnel
case "$flavour" in
    argo) api_port=16443 ui_port=18080 git_port=23231 ;;
    flux) api_port=26443 ui_port= git_port=33231 ;;
    manual) api_port=36443 git_port=43231; ui_port=; [ "$stack" = argo ] && ui_port=38080 ;;
esac
export LANG=C.UTF-8 LC_ALL=C.UTF-8
unset LANGUAGE

describe() { hcloud server describe "$name" -o json 2>/dev/null || true; }
ip_of() { jq -er '.public_net.ipv4.ip' <<<"$1"; }

require_ours() {
    [ "$(jq -r '.labels["statbus-purpose"] // empty' <<<"$1")" = k8s-box ] \
        || { echo "REFUSE: server '$name' exists but is not labelled $label" >&2; exit 1; }
}

# The box's last-use stamp, read by reap. Every way a person or script starts
# using the box (env, ssh, hold, release) refreshes it.
touch_activity() {
    box_ssh -o BatchMode=yes -o ConnectTimeout=10 "root@$1" 'date +%s > /root/last-k8s-activity' >/dev/null
}

require_server() {
    server=$(describe)
    [ -n "$server" ] || { echo "No server '$name'; run: ops/k8s-box.sh $flavour up" >&2; exit 1; }
    require_ours "$server"
    ip=$(ip_of "$server")
}

wait_for_ssh() {
    local ip=$1 i
    mkdir -p "$secrets_dir" && chmod 700 "$secrets_dir"
    rm -f "$known_hosts"
    for ((i = 0; i < 90; i++)); do
        box_ssh -o BatchMode=yes -o ConnectTimeout=5 "root@$ip" true 2>/dev/null && return 0
        sleep 2
    done
    echo "SSH did not answer on $ip within 3 minutes" >&2
    exit 1
}

# Before provisioning: an existing local age key goes to the box, so the
# box keeps the same identity across rebuilds.
push_age_key() {
    [ -f "$age_key_file" ] || return 0
    box_ssh -o BatchMode=yes "root@$1" 'umask 077; cat > /root/age.key' < "$age_key_file"
}

# After provisioning: keep the box's secrets on the laptop (mode 600).
save_secrets() {
    local ip=$1
    mkdir -p "$secrets_dir"
    chmod 700 "$secrets_dir"
    if [ ! -f "$age_key_file" ]; then
        (umask 077; box_ssh -o BatchMode=yes "root@$ip" cat /root/age.key > "$age_key_file")
    fi
    if [ "$stack" = argo ]; then
        (umask 077; box_ssh -o BatchMode=yes "root@$ip" \
            "KUBECONFIG=/etc/rancher/k3s/k3s.yaml kubectl -n argocd get secret argocd-initial-admin-secret -o jsonpath='{.data.password}' | base64 -d" \
            > "$secrets_dir/argocd-admin-password")
    fi
    echo "Secrets:    $secrets_dir/ (gitignored): age.key$([ "$stack" = argo ] && echo ', argocd-admin-password')"
    write_env "$ip"
    echo "Env file:   $env_file   (source it, or: eval \"\$(ops/k8s-box.sh $flavour env)\")"
    echo "age public: $(grep -o 'age1[0-9a-z]*' "$age_key_file" | head -1)"
}

# One sourceable KEY=value file per box, for scripts: shell-quoted values,
# mode 600, gitignored. SOPS_AGE_KEY_FILE and SOPS_AGE_RECIPIENTS are the
# names sops itself reads, so `sops -e` and `sops -d` work after sourcing.
write_env() {
    local ip=$1 pw="" kept=""
    [ -f "$secrets_dir/argocd-admin-password" ] && pw=$(cat "$secrets_dir/argocd-admin-password")
    # Lines other tools own in this file (ops/k8s/zot-up.sh writes the
    # registry mirror's STATBUS_REGISTRY* and STATBUS_DOCKERHUB_REGISTRY) are
    # carried over, so re-provisioning or a git host restart keeps them.
    [ -f "$env_file" ] && kept=$(grep -E '^(STATBUS_REGISTRY|STATBUS_DOCKERHUB_REGISTRY)' "$env_file" || true)
    (umask 077; {
        printf 'K8S_BOX_NAME=%q\n' "$name"
        printf 'K8S_BOX_FLAVOUR=%q\nK8S_BOX_STACK=%q\n' "$flavour" "$stack"
        printf 'K8S_BOX_IP=%q\n' "$ip"
        printf 'K8S_BOX_SSH=%q\n' "root@$ip"
        printf 'K8S_BOX_KNOWN_HOSTS=%q\n' "$known_hosts"
        printf 'KUBECONFIG=%q\n' "$secrets_dir/kubeconfig"
        printf 'K8S_BOX_TUNNEL_SESSION=%q\n' "$tunnel_session"
        printf 'K8S_BOX_API_PORT=%q\n' "$api_port"
        printf 'SOPS_AGE_KEY_FILE=%q\n' "$age_key_file"
        printf 'SOPS_AGE_RECIPIENTS=%q\n' "$(grep -o 'age1[0-9a-z]*' "$age_key_file" | head -1)"
        if [ -f "$git_dir/deploy_key" ]; then
            # The site repository's connection inputs (ops/k8s/site-up.sh).
            printf 'STATBUS_SITE_REPO_URL=%q\n' "ssh://soft-serve.git.svc.cluster.local:23231/site.git"
            printf 'STATBUS_SITE_PUSH_URL=%q\n' "ssh://localhost:$git_port/site.git"
            printf 'STATBUS_SITE_DEPLOY_KEY=%q\n' "$git_dir/deploy_key"
            printf 'STATBUS_SITE_KNOWN_HOSTS=%q\n' "$git_dir/known_hosts"
            printf 'export STATBUS_SITE_REPO_URL STATBUS_SITE_PUSH_URL STATBUS_SITE_DEPLOY_KEY STATBUS_SITE_KNOWN_HOSTS\n'
        fi
        [ "$stack" = argo ] && printf 'ARGOCD_SERVER=%q\nARGOCD_ADMIN_USER=admin\nARGOCD_ADMIN_PASSWORD=%q\n' "localhost:$ui_port" "$pw"
        printf 'export K8S_BOX_NAME K8S_BOX_FLAVOUR K8S_BOX_STACK K8S_BOX_IP K8S_BOX_SSH K8S_BOX_KNOWN_HOSTS KUBECONFIG K8S_BOX_TUNNEL_SESSION K8S_BOX_API_PORT SOPS_AGE_KEY_FILE SOPS_AGE_RECIPIENTS%s\n' \
            "$([ "$stack" = argo ] && echo ' ARGOCD_SERVER ARGOCD_ADMIN_USER ARGOCD_ADMIN_PASSWORD')"
        [ -z "$kept" ] || printf '%s\n' "$kept"
    } > "$env_file.new") && mv "$env_file.new" "$env_file"
    # The kubeconfig the env points at: the API through this box's tunnel port.
    (umask 077; box_ssh -o BatchMode=yes "root@$ip" cat /etc/rancher/k3s/k3s.yaml \
        | sed "s#https://127.0.0.1:6443#https://127.0.0.1:$api_port#" > "$secrets_dir/kubeconfig")
}

port_open() { nc -z -w 2 127.0.0.1 "$1" 2>/dev/null; }

# The tunnel session has one window per part: "api" forwards the Kubernetes
# API and the Git host, "ui" (Argo only) Argo CD's UI port-forward. Each part
# is its own ssh connection, so a refresh restarts only a dead part: the UI
# port-forward drops on its own, and restarting it never cuts the API under a
# kubectl in flight (h1dzn7).

# The ssh process a tunnel window runs right now (a child of the window's
# loop shell), or nothing.
tunnel_ssh_pid() {
    local pane
    pane=$(tmux list-panes -t "=$tunnel_session:$1" -F '#{pane_pid}' 2>/dev/null | head -1)
    [ -n "$pane" ] || return 0
    pgrep -P "$pane" -x ssh 2>/dev/null | head -1 || true
}

# Which process listens on a local port (empty when none; never fails).
listener_pid() { lsof -nP -t -iTCP:"$1" -sTCP:LISTEN 2>/dev/null | head -1 || true; }

# The local ports a tunnel part answers on (its Git port only listens).
part_ports() { case $1 in api) echo "$api_port" ;; ui) echo "$ui_port" ;; esac; }

# A part is alive when its window's own ssh serves its ports and they answer
# HTTPS (any status counts): ssh opens the local ports before anything
# answers behind them. A port held by another process (a stale ssh from an
# earlier run) is not our tunnel.
part_alive() {
    local pid port
    pid=$(tunnel_ssh_pid "$1")
    [ -n "$pid" ] || return 1
    for port in $(part_ports "$1"); do
        [ "$(listener_pid "$port")" = "$pid" ] && port_open "$port" || return 1
        [ "$(curl -sk -o /dev/null -m 3 -w '%{http_code}' "https://127.0.0.1:$port/" 2>/dev/null)" != 000 ] || return 1
    done
}

tunnel_parts() { echo api${ui_port:+ ui}; }

tunnel_alive() {
    local part
    for part in $(tunnel_parts); do part_alive "$part" || return 1; done
}

# Free our local ports from this box's own leftover tunnel ssh; another box's
# tunnel or any other program on them is reported, never killed
# (ops/k8s/tunnel-ports.sh).
# shellcheck source=k8s/tunnel-ports.sh
. "$(dirname "$0")/k8s/tunnel-ports.sh"
free_ports() {
    # shellcheck disable=SC2086 # empty ports drop out
    free_box_ports "$known_hosts" $api_port $ui_port $git_port
}

# Start one tunnel part in its own window, its ssh in a loop so a dropped
# connection (laptop sleep, network change) reconnects by itself;
# ExitOnForwardFailure makes a taken port fail loudly instead of leaving a
# half tunnel.
part_start() {
    local part=$1 ip=$2 forwards remote
    case $part in
    api)
        forwards="-L $api_port:127.0.0.1:6443 -L $git_port:127.0.0.1:30231"
        remote='echo "tunnel up $(date -u +%FT%TZ)"; sleep infinity'
        # shellcheck disable=SC2086 # empty ports drop out
        free_box_ports "$known_hosts" $api_port $git_port
        ;;
    ui)
        forwards="-L $ui_port:127.0.0.1:8080"
        # A port-forward left from a dropped connection still holds 8080 on
        # the box; each one records its pid, and the next connection stops
        # the recorded one first (a pattern kill would also match this shell,
        # whose own command line names port-forward).
        remote='f=/run/statbus-argocd-port-forward.pid; [ -s $f ] && kill $(cat $f) 2>/dev/null; sleep 1; echo $$ > $f; KUBECONFIG=/etc/rancher/k3s/k3s.yaml exec kubectl -n argocd port-forward --address 127.0.0.1 svc/argocd-server 8080:443'
        free_box_ports "$known_hosts" "$ui_port"
        ;;
    esac || return 1
    # ControlMaster=no and ControlPath=none: each part is its own connection.
    # With connection sharing (ControlMaster in ~/.ssh/config) the forwards
    # would attach to a shared master and outlive this ssh, so the loop could
    # neither see nor restart them.
    # The loop is written to a script file with printf %q quoting, so the
    # remote command reaches ssh byte for byte (nested quotes in a tmux
    # command line do not survive the login shell tmux starts).
    local loop="$secrets_dir/tunnel-$part.sh"
    mkdir -p "$secrets_dir"
    {
        echo '#!/usr/bin/env bash'
        echo "# Written by ops/k8s-box.sh: the $name tunnel's $part part, reconnecting forever."
        printf 'while true; do\n'
        # shellcheck disable=SC2086 # $forwards is split into -L options on purpose
        printf '    ssh'; printf ' %q' -o UserKnownHostsFile="$known_hosts" -o StrictHostKeyChecking=accept-new \
            -o ControlMaster=no -o ControlPath=none -o BatchMode=yes \
            -o ExitOnForwardFailure=yes -o ServerAliveInterval=15 -o ServerAliveCountMax=3 \
            $forwards "root@$ip" "$remote"; printf '\n'
        printf '    echo "tunnel dropped (exit $?) at $(date -u +%%FT%%TZ), reconnecting in 3s; Ctrl-C twice to stop"\n'
        printf '    sleep 3\ndone\n'
    } > "$loop"
    chmod 700 "$loop"
    if tmux has-session -t "=$tunnel_session" 2>/dev/null; then
        tmux new-window -d -t "=$tunnel_session:" -n "$part" "$loop"
    else
        tmux new-session -d -s "$tunnel_session" -n "$part" "$loop"
    fi
}

# Bring each dead tunnel part up and leave live ones alone.
tunnel_up() {
    local ip=$1 i part
    tunnel_alive && return 0
    # A session from before the split runs one "tunnel" window that holds
    # every port and reconnects forever; it goes before the parts start.
    tmux kill-window -t "=$tunnel_session:tunnel" 2>/dev/null || true
    for part in $(tunnel_parts); do
        part_alive "$part" && continue
        tmux kill-window -t "=$tunnel_session:$part" 2>/dev/null || true
        part_start "$part" "$ip" || return 1
    done
    for ((i = 0; i < 30; i++)); do
        tunnel_alive && return 0
        sleep 1
    done
    echo "Tunnel did not come up within 30s. See: tmux attach -t $tunnel_session" >&2
    for part in $(tunnel_parts); do
        tmux capture-pane -p -t "=$tunnel_session:$part" 2>/dev/null | grep -v '^$' | tail -5 >&2
    done
    return 1
}

tunnel_down() {
    tmux kill-session -t "=$tunnel_session" 2>/dev/null || true
    free_ports || true
}

tunnel_status() {
    if tunnel_alive; then
        echo "Tunnel:     up, tmux session $tunnel_session; API 127.0.0.1:$api_port${ui_port:+, Argo UI https://localhost:$ui_port}"
    elif tmux has-session -t "=$tunnel_session" 2>/dev/null; then
        echo "Tunnel:     session $tunnel_session exists but ports do not answer (tmux attach -t $tunnel_session)"
        return 1
    else
        echo "Tunnel:     down (ops/k8s-box.sh $flavour tunnel up)"
        return 1
    fi
}

# Runs on the box as root. Idempotent: each step checks before it installs.
provision() {
    push_age_key "$1"
    box_ssh -o BatchMode=yes "root@$1" \
        "FLAVOUR='$stack' K3S_VERSION='${K8S_BOX_K3S_VERSION:-}' ARGOCD_VERSION='${K8S_BOX_ARGOCD_VERSION:-}' FLUX_VERSION='${K8S_BOX_FLUX_VERSION:-}' bash -s" <<'REMOTE'
set -euo pipefail
export DEBIAN_FRONTEND=noninteractive
step() { printf '\n== %s\n' "$*"; }

step "Base packages"
apt-get update -qq
apt-get install -y -qq curl jq git age >/dev/null

# The argo stack stands for the partner's: k3s with its Traefik
# ingress, which passes TLS through to the StatBus Caddy (design 9i). The
# flux stack is the minimal one: no Traefik, the Caddy LoadBalancer owns
# 80/443/5432 through ServiceLB (design L10).
if [ "$FLAVOUR" = argo ]; then
    step "k3s (single node, with Traefik: partner stack; local-path storage included)"
    k3s_args="--write-kubeconfig-mode 644"
else
    step "k3s (single node, no Traefik: Caddy LoadBalancer owns 80/443/5432 via ServiceLB; local-path storage included)"
    k3s_args="--write-kubeconfig-mode 644 --disable traefik"
fi
if ! command -v k3s >/dev/null; then
    curl -sfL https://get.k3s.io | INSTALL_K3S_VERSION="$K3S_VERSION" sh -s - $k3s_args
fi
export KUBECONFIG=/etc/rancher/k3s/k3s.yaml
grep -q KUBECONFIG /root/.bashrc || echo 'export KUBECONFIG=/etc/rancher/k3s/k3s.yaml' >> /root/.bashrc
for i in $(seq 60); do kubectl get nodes 2>/dev/null | grep -q ' Ready' && break; sleep 2; done
kubectl get nodes

step "Helm"
command -v helm >/dev/null || curl -fsSL https://raw.githubusercontent.com/helm/helm/main/scripts/get-helm-3 | bash >/dev/null
helm version --short

step "sops"
if ! command -v sops >/dev/null; then
    v=$(curl -fsSL https://api.github.com/repos/getsops/sops/releases/latest | jq -r .tag_name)
    curl -fsSL -o /usr/local/bin/sops "https://github.com/getsops/sops/releases/download/$v/sops-$v.linux.amd64"
    chmod +x /usr/local/bin/sops
fi
sops --version | head -1

step "age key for this cluster (private key stays on the box: /root/age.key)"
[ -f /root/age.key ] || age-keygen -o /root/age.key 2>/dev/null
chmod 600 /root/age.key
echo "age public key: $(age-keygen -y /root/age.key)"

if [ "$FLAVOUR" = argo ]; then
    step "Argo CD"
    kubectl get ns argocd >/dev/null 2>&1 || kubectl create namespace argocd
    v=${ARGOCD_VERSION:-stable}
    kubectl apply -n argocd --server-side --force-conflicts \
        -f "https://raw.githubusercontent.com/argoproj/argo-cd/$v/manifests/install.yaml" >/dev/null
    kubectl -n argocd rollout status deploy/argocd-server --timeout=300s
    kubectl -n argocd rollout status statefulset/argocd-application-controller --timeout=300s
    # The sync timeout is the cluster team's decision: site-up.sh sets it
    # through sb k8s cluster-setup, as a partner's team does.
    if ! command -v argocd >/dev/null; then
        curl -fsSL -o /usr/local/bin/argocd https://github.com/argoproj/argo-cd/releases/latest/download/argocd-linux-amd64
        chmod +x /usr/local/bin/argocd
    fi
    argocd version --client --short
else
    step "Flux"
    command -v flux >/dev/null || curl -s https://fluxcd.io/install.sh | FLUX_VERSION="$FLUX_VERSION" bash >/dev/null
    flux check --pre
    flux install >/dev/null
    flux check
fi

step "Ready"
kubectl get pods -A
REMOTE
}

# Test prerequisite: stands in for the partner's Git host. A site's
# operator provides the site repository and a deploy key with write access
# (doc/kubernetes-install.md); on the box, Soft Serve in namespace git plays
# that part, reached in the cluster at soft-serve.git.svc.cluster.local:23231
# and from the laptop through the tunnel (NodePort 30231). StatBus itself
# installs no Git server: ops/k8s/site-up.sh only takes the URL, key and
# known_hosts this writes to the env file.
git_host_up() {
    local ip=$1 i
    mkdir -p "$git_dir" && chmod 700 "$git_dir"
    [ -f "$git_dir/admin_key" ] || ssh-keygen -q -t ed25519 -N '' -C git-admin -f "$git_dir/admin_key"
    [ -f "$git_dir/deploy_key" ] || ssh-keygen -q -t ed25519 -N '' -C statbus-site-deploy -f "$git_dir/deploy_key"
    sed "s|@OPERATOR_SSH_PUBLIC_KEY@|$(cat "$git_dir/admin_key.pub")|" "$ROOT/ops/k8s/soft-serve.yaml" \
        | KUBECONFIG=$secrets_dir/kubeconfig kubectl apply -f - >/dev/null
    KUBECONFIG=$secrets_dir/kubeconfig kubectl -n git rollout status deploy/soft-serve --timeout=180s >/dev/null
    local opts=(-i "$git_dir/admin_key" -o IdentitiesOnly=yes -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o ControlMaster=no -o ControlPath=none -p "$git_port")
    for ((i = 0; i < 60; i++)); do ssh "${opts[@]}" localhost info >/dev/null 2>&1 && break; sleep 2; done
    soft() { ssh "${opts[@]}" localhost "$@"; }
    soft repo list | grep -qx site || soft repo create site >/dev/null
    soft user list | grep -qx upgrader || soft user create upgrader -k "'$(cat "$git_dir/deploy_key.pub")'" >/dev/null
    soft repo collab add site upgrader read-write >/dev/null 2>&1 || true
    # site private first, then anonymous read-only for the StatBus mirror
    # (statbus.git over HTTP, task cdmzy6); the env value only seeds a new
    # Soft Serve, so a box's existing one is set here too.
    soft repo private site true >/dev/null
    soft settings anon-access read-only >/dev/null
    local key
    key=$(ssh-keyscan -p "$git_port" localhost 2>/dev/null | awk '/ed25519/ {print $2" "$3}')
    [ -n "$key" ] || { echo "Soft Serve host key not readable on localhost:$git_port" >&2; return 1; }
    printf '[soft-serve.git.svc.cluster.local]:23231 %s\n[localhost]:%s %s\n' "$key" "$git_port" "$key" > "$git_dir/known_hosts"
    write_env "$ip"
    echo "Git host:   Soft Serve (test prerequisite), repository site, deploy key $git_dir/deploy_key"
}

show() {
    local ip
    ip=$(ip_of "$1")
    cat <<EOF

Box:        $name, $ip ($(jq -r .server_type.name <<<"$1"), $image, $(jq -r .location.name <<<"$1")), created $(jq -r .created <<<"$1")
GitOps:     $([ "$stack" = argo ] && echo 'Argo CD, with Traefik passing TLS through to Caddy (the partner stack)' || echo 'Flux, with Caddy as the LoadBalancer (the minimal stack)')
Log in:     ops/k8s-box.sh $flavour ssh      (root; KUBECONFIG is set)
Scripts:    eval "\$(ops/k8s-box.sh $flavour env)"   (starts the tunnel; then kubectl, helm, sops just work)
EOF
    tunnel_status || true
    [ "$stack" = argo ] && echo "Argo UI:    ops/k8s-box.sh $flavour ui"
    return 0
}

case "$cmd" in
up)
    server=$(describe)
    if [ -z "$server" ]; then
        hcloud server create --name "$name" --type "$type" --image "$image" \
            --location "$location" --ssh-key "$ssh_key" --label "$label" >/dev/null
        server=$(describe)
    fi
    require_ours "$server"
    wait_for_ssh "$(ip_of "$server")"
    own_claim "$(ip_of "$server")"
    provision "$(ip_of "$server")"
    save_secrets "$(ip_of "$server")"
    tunnel_up "$(ip_of "$server")"
    git_host_up "$(ip_of "$server")"
    show "$server"
    ;;
git)
    require_server
    [ -f "$env_file" ] || save_secrets "$ip" >/dev/null
    tunnel_up "$ip"
    git_host_up "$ip"
    ;;
ssh)
    require_server
    touch_activity "$ip"
    exec ssh -o UserKnownHostsFile="$known_hosts" -o StrictHostKeyChecking=accept-new -t "root@$ip"
    ;;
ui)
    [ "$stack" = argo ] || { echo "Flux has no web UI." >&2; exit 2; }
    require_server
    [ -f "$secrets_dir/argocd-admin-password" ] || save_secrets "$ip" >/dev/null
    tunnel_up "$ip"
    echo "Argo CD:  https://localhost:$ui_port   user admin   password in $secrets_dir/argocd-admin-password"
    command -v open >/dev/null && open "https://localhost:$ui_port"
    ;;
tunnel)
    require_server
    case "${3:-status}" in
        up) tunnel_up "$ip" && tunnel_status ;;
        down) tunnel_down; echo "Tunnel:     down" ;;
        status) tunnel_status ;;
        attach) tunnel_up "$ip"; exec tmux attach -t "=$tunnel_session" ;;
        *) echo "Usage: ops/k8s-box.sh $flavour tunnel [up|down|status|attach]" >&2; exit 2 ;;
    esac
    ;;
kubeconfig)
    require_server
    save_secrets "$ip" >/dev/null
    tunnel_up "$ip"
    echo "$secrets_dir/kubeconfig"
    ;;
env)
    # Machine output only: the env file, for eval "$(ops/k8s-box.sh argo env)".
    # It also makes the env true: the tunnel the env points at is running.
    require_server
    [ -f "$env_file" ] || save_secrets "$ip" >/dev/null
    tunnel_up "$ip" >&2
    touch_activity "$ip"
    cat "$env_file"
    ;;
hold|release)
    job=${3:?Usage: ops/k8s-box.sh $flavour $cmd JOB_ID}
    [[ "$job" =~ ^[A-Za-z0-9._-]+$ ]] || { echo "Job id may hold only letters, digits, . _ -" >&2; exit 2; }
    require_server
    if [ "$cmd" = hold ]; then
        box_ssh -o BatchMode=yes "root@$ip" "mkdir -p /root/k8s-active && touch /root/k8s-active/$job && date +%s > /root/last-k8s-activity"
    else
        box_ssh -o BatchMode=yes "root@$ip" "rm -f /root/k8s-active/$job && date +%s > /root/last-k8s-activity"
    fi
    ;;
claim|unclaim)
    job=${3:?Usage: ops/k8s-box.sh $flavour $cmd JOB_ID}
    [[ "$job" =~ ^[A-Za-z0-9._-]+$ ]] || { echo "Job id may hold only letters, digits, . _ -" >&2; exit 2; }
    require_server
    claim_box "$cmd" "$job"
    ;;
reap)
    server=$(describe)
    [ -n "$server" ] || { echo "No server '$name'; nothing to reap."; exit 0; }
    require_ours "$server"
    ip=$(ip_of "$server")
    idle=${K8S_BOX_IDLE_S:-3600}
    box_ssh -o BatchMode=yes -o ConnectTimeout=10 "root@$ip" "IDLE=$idle bash -s" <<'REMOTE'
set -euo pipefail
find /root/k8s-active -type f -mmin +480 -print -delete 2>/dev/null | sed 's/^/swept stale hold: /' >&2 || true
active=$(ls -A /root/k8s-active 2>/dev/null || true)
[ -z "$active" ] || { echo "REFUSE: jobs hold the box: $active" >&2; exit 42; }
marker=/root/last-k8s-activity
[ -f "$marker" ] || { echo 'REFUSE: activity stamp missing' >&2; exit 1; }
read -r last < "$marker"
[[ "$last" =~ ^[0-9]+$ ]] || { echo 'REFUSE: invalid activity stamp' >&2; exit 1; }
now=$(date +%s)
(( now >= last + IDLE )) || { echo "REFUSE: used $(( (now - last) / 60 )) minutes ago" >&2; exit 42; }
REMOTE
    exec "$0" "$flavour" down
    ;;
rebuild)
    require_server
    own_claim "$ip"
    hcloud server rebuild "$name" --image "$image" >/dev/null
    wait_for_ssh "$ip"
    # The rebuild wiped the claim with the disk: claim the new system at once.
    claim_box claim "$claim_job" || exit
    provision "$ip"
    save_secrets "$ip"
    tunnel_down
    tunnel_up "$ip"
    git_host_up "$ip"
    show "$server"
    ;;
down)
    server=$(describe)
    [ -n "$server" ] || { echo "No server '$name'; nothing to delete."; exit 0; }
    require_ours "$server"
    ip=$(ip_of "$server")
    own_claim "$ip"
    tunnel_down
    hcloud server delete "$name" >/dev/null
    rm -f "$secrets_dir/argocd-admin-password" "$env_file" "$secrets_dir/kubeconfig" "$known_hosts"
    # The stack record belongs to the deleted box: the next up starts from
    # K8S_BOX_STACK or its default, argo, as the usage says.
    [ -z "${stack_file:-}" ] || rm -f "$stack_file"
    echo "Deleted $name ($ip). Billing has stopped."
    echo "Kept $age_key_file: the next up reuses it. Delete it to start with a new key."
    ;;
status|info)
    server=$(describe)
    [ -n "$server" ] || { echo "No server '$name'."; exit 0; }
    require_ours "$server"
    show "$server"
    box_ssh -o BatchMode=yes -o ConnectTimeout=5 "root@$(ip_of "$server")" \
        'export KUBECONFIG=/etc/rancher/k3s/k3s.yaml; echo; k3s --version | head -1; helm version --short; command -v argocd >/dev/null && argocd version --client --short; command -v flux >/dev/null && flux version --client; kubectl get pods -A' || true
    ;;
*)
    usage
    ;;
esac
exit
}
