#!/usr/bin/env bash
# Kubernetes gate scenarios (task 3rpv14). The Kubernetes counterpart of
# test/install-recovery: each scenario drives a real site on a real cluster
# (ops/k8s-box.sh + ops/k8s/site-up.sh) through one upgrade, healthy or
# broken at one point, and asserts the state the site must reach: the
# version it runs, its data, and that it serves.
#
#   test/k8s/run.sh <argo|flux|manual> <site-dir> <scenario> <from> <to>
#
# Scenarios:
#   happy-upgrade        <from> -> <to> succeeds; data kept; maintenance only
#   missing-images       target without images is refused; nothing changes
#   unsigned-target      a target no trusted signer signed is refused; nothing changes
#   killed-after-commit  the upgrader pod is deleted right after the upgrader
#                        put <to>'s ./sb in the checkout (the server's commit
#                        point); the next pod's upgrader finishes the upgrade
#   failed-migration     <to> carries a migration that fails; the upgrader
#                        rolls back to <from> with the data of before
#   killed-during-rollback  as failed-migration, but the upgrader pod is
#                        deleted while the rollback restores the snapshot;
#                        the next pod's upgrader finishes the rollback
#   killed-during-binary-swap  the upgrade service is killed once after it
#                        put <to>'s ./sb in the checkout, before its commit
#                        point; the restarted service rolls back: checkout,
#                        ./sb and database at <from>
#   drifted-role-password  the database holds another password for
#                        authenticator than .env; ./sb install in the
#                        upgrader pod makes it equal to .env again, as on a
#                        server (no upgrade: <to> is unused)
#   install-repairs-rollback  as failed-migration, and while the rollback
#                        restores the snapshot the operator runs ./sb install
#                        in the upgrader pod, which stops the upgrader and
#                        finishes the rollback itself, as on a server
#   workstation-rerun    <from> -> <to> (which adds a setting), then the
#                        operator's install runs again from the workstation
#                        at <to> (test/k8s/workstation-install.sh): the site
#                        keeps the setting, taken from the site repository
#                        that the upgrader sealed it into (skjn5m)
#   pod-setting-survives-upgrade  a setting changed in the upgrader pod's
#                        checkout (.env.config, ./sb config generate, ./sb
#                        install), the site's one home of its settings, is
#                        in effect and sealed into the site repository, and
#                        still is after <from> -> <to> (skjn5m)
#   unreachable-5432     the box's address stops answering on 5432; the
#                        workstation's install at <from> names that step and
#                        fails; answering again, it reaches the site through
#                        its name on 443 and 5432 (d48tfk; <to> is unused)
#   network-policy       a pod in another namespace is blocked on rest 3000,
#                        PostgREST's admin 3001 and db 5432; the upgrader
#                        reaches rest and db; the site serves (jyyebx; <to>
#                        is unused)
#   metrics              /metrics answers 200 text/plain with /monitor's
#                        statuses and the numbers of its checks, serving and
#                        in maintenance (gz4hf7; <to> is unused)
#
# The rollback scenarios also assert the db stops within 30 s (fast
# shutdown) and starts clean.
#
# The site must run <from> when a scenario starts (site-up.sh or an earlier
# scenario). Prerequisite as for the install-recovery harness: <to>'s images
# exist on ghcr.io (CI built them).
# One block, read whole before it runs, so an edit to this shared file
# cannot shift a running gate.
{
set -euo pipefail
flavour=${1:?usage: run.sh <argo|flux> <site-dir> <scenario> <from> <to>}
site=$(cd "${2:?}" && pwd)
scenario=${3:?}
from=${4:?}
to=${5:?}
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../.." && pwd)
# kubectl that rides out a dropped tunnel (test/k8s/bin/kubectl).
PATH=$here/bin:$PATH
ns=statbus
domain=$(grep -E '^SITE_DOMAIN=' "$site/.env" | cut -d= -f2)
log_dir=$root/tmp/k8s-gate
mkdir -p "$log_dir"
log=$log_dir/$flavour-$scenario-$to.log
: > "$log"

say() { printf '%s %s\n' "$(date -u +%T)" "$*" | tee -a "$log"; }
fail() { say "FAIL: $*"; exit 1; }
pass() { say "PASS: $scenario ($flavour) $*"; exit 0; }

running_version() { kubectl -n "$ns" get statefulset db -o jsonpath='{.spec.template.spec.containers[0].image}' | sed 's/.*://'; }
# block_5432/unblock_5432: the box's address stops / starts answering on
# 5432, dropped before the node's NAT sends it on to Caddy or Traefik.
box_ssh() { ssh -o UserKnownHostsFile="$root/tmp/statbus-k8s-$flavour/known_hosts" -o StrictHostKeyChecking=yes -o BatchMode=yes "root@$K8S_BOX_IP" "$@"; }
block_5432() { ${K8S_GATE_BLOCK_5432:-box_ssh iptables -t raw -I PREROUTING -p tcp --dport 5432 -j DROP}; }
unblock_5432() { ${K8S_GATE_UNBLOCK_5432:-box_ssh iptables -t raw -D PREROUTING -p tcp --dport 5432 -j DROP}; }
db() { kubectl -n "$ns" exec db-0 -- psql -U postgres -d "$(grep -E '^POSTGRES_APP_DB=' "$site/.env" | cut -d= -f2)" -Atc "$1"; }
# The site's certificate is from the box's test CA (ops/k8s/site-up.sh);
# --resolve reaches the box by its address whatever the local resolver does.
site_code() { curl -s ${K8S_BOX_IP:+--resolve "$domain:443:$K8S_BOX_IP"} --cacert "$root/tmp/statbus-k8s-$flavour/ca/ca.crt" -o /dev/null -w '%{http_code}' "https://$domain/rest/rpc/auth_status" || true; }
# site_header: the value of header X-K8s-Gate the site answers with, which
# the Caddyfile of a gate fixture's target adds (test/k8s/gate-fixtures.sh).
site_header() { curl -s ${K8S_BOX_IP:+--resolve "$domain:443:$K8S_BOX_IP"} --cacert "$root/tmp/statbus-k8s-$flavour/ca/ca.crt" -o /dev/null -D - "https://$domain/rest/rpc/auth_status" | tr -d '\r' | sed -n 's/^[Xx]-[Kk]8[Ss]-[Gg][Aa][Tt][Ee]: *//p' || true; }
# The local copy of the site repository (gate-site.sh's, site-up.sh's
# STATBUS_K8S_SITE_REPO).
site_repo=${STATBUS_K8S_SITE_REPO:-$site-repo-hostpod}
# sealed_project_file NAME: file NAME of Secret statbus-project-files as the
# site repository holds it sealed (its main branch, fetched now), decrypted
# with the operator's age key (SOPS_AGE_KEY_FILE).
sealed_project_file() {
    fetch_site_repo || return 1
    git -C "$site_repo" show origin/main:objects/project-files.sops.json \
        | sops --decrypt --input-type json --output-type json /dev/stdin \
        | jq -r --arg f "$1" '.data[$f] // empty' | base64 -d
}
# fetch_site_repo: the local copy learns the site repository's main.
fetch_site_repo() {
    local ssh=""
    [ -z "${STATBUS_SITE_DEPLOY_KEY:-}" ] || ssh="ssh -i $STATBUS_SITE_DEPLOY_KEY -o IdentitiesOnly=yes -o UserKnownHostsFile=$STATBUS_SITE_KNOWN_HOSTS -o StrictHostKeyChecking=yes -o ControlMaster=no -o ControlPath=none"
    GIT_SSH_COMMAND=${ssh:-ssh} git -C "$site_repo" fetch -q origin main
}
# site_applied: the GitOps tool applied the site repository's main as it
# is now (a values-site.yaml the chart cannot read is never applied).
site_applied() {
    local head
    fetch_site_repo || return 1
    head=$(git -C "$site_repo" rev-parse origin/main)
    case ${K8S_BOX_STACK:-$flavour} in
    flux)
        kubectl -n flux-system get gitrepository statbus-site -o jsonpath='{.status.artifact.revision}' | grep -q "$head\$" &&
        [ "$(kubectl -n flux-system get helmrelease statbus -o jsonpath='{.status.conditions[?(@.type=="Ready")].status}')" = True ] ;;
    *)  [ "$(kubectl -n argocd get application statbus -o jsonpath='{.status.sync.revision} {.status.sync.status}')" = "$head Synced" ] ;;
    esac
}
# sealed_has NAME LINE: the sealed file NAME holds LINE.
sealed_has() { sealed_project_file "$1" > "$log.sealed" 2>&1; grep -qxF -- "$2" "$log.sealed"; }
# env_secret SVC KEY: KEY in Secret statbus-env-SVC, which a pod of SVC
# takes when it starts.
env_secret() { kubectl -n "$ns" get secret "statbus-env-$1" -o go-template="{{index .data \"$2\"}}" 2>/dev/null | base64 -d 2>/dev/null || true; }
# The proxy shows maintenance while the marker maintenance/active exists in
# the maintenance volume the upgrader writes (cli/internal/maintenance):
# print "active" when it does.
maintenance_key() { kubectl -n "$ns" exec deploy/statbus-upgrader -- sh -c 'test -e ~/statbus/maintenance/active && echo active' 2>/dev/null || true; }

# The upgrader runs in the upgrader pod (helm/statbus upgrader.yaml), as sb
# runs on a server's host: the statbus-upgrader supervisor runs the
# upgrader's unit from the checkout on the pod's home volume, and a new pod
# (deleted, rescheduled) starts that unit again, which finishes what the
# marker records. A scenario starts the upgrade with kubectl exec and judges
# the outcome by the site's state, not the exec.
# The upgrader pod runs sb upgrade service, as a server runs it under
# systemd; a scenario asks it for an upgrade the way an operator does on a
# server (sb upgrade apply registers and schedules; the service runs it).
# apply takes the full commit SHA, as a server's does for a commit the box
# has not fetched (register fetches a full SHA, never a commit_short).
start_upgrade() {
    local sha
    sha=$(git -C "$root" rev-parse --verify -q "$1^{commit}" 2>/dev/null || echo "$1")
    # K8S_GATE_START=ui schedules as the web UI does (ui-schedule.sh).
    if [ "${K8S_GATE_START:-cli}" = ui ]; then "$root/test/k8s/ui-schedule.sh" "$flavour" "$site" "$sha" >> "$log" 2>&1; return; fi
    kubectl -n "$ns" exec deploy/statbus-upgrader -- sh -c 'cd ~/statbus && ./sb upgrade apply "$1"' sh "$sha" >> "$log" 2>&1
}
# upgrade_error VERSION: why the newest public.upgrade row for VERSION failed.
upgrade_error() { db "select coalesce(failure_code::text, '') || ': ' || coalesce(error, '') from public.upgrade where left(commit_sha, 8) = '${1:0:8}' order by id desc limit 1"; }
# upgrade_state VERSION: the state of the newest public.upgrade row for
# VERSION (a commit_short), as the admin page shows it.
upgrade_state() { db "select state from public.upgrade where left(commit_sha, 8) = '${1:0:8}' order by id desc limit 1"; }
# Every upgrader pod's log from the scenario's start, kept: a scenario
# deletes the pod, and the steps the deleted pod logged are evidence too.
# A pod's log also holds what it logged before this scenario (an earlier
# scenario on the same pod), so every read starts at t0, read from the
# pod's own clock (the kubelet stamps the lines with the node's): a pattern
# an earlier scenario logged never matches this one.
t0=$(kubectl -n "$ns" exec deploy/statbus-upgrader -- date -u +%Y-%m-%dT%H:%M:%SZ)
pod_log=$log.pods
: > "$pod_log"
# The log of a pod deleted while parked at a fault point, kept whole
# (delete_upgrader_parked_at).
parked_log=$log.parked
: > "$parked_log"
follow_pods() {
    local seen=" "
    while :; do
        # Only running pods: kubectl logs -f on a pod still starting exits
        # at once, and that pod would never be followed again.
        for p in $(kubectl -n "$ns" get pods -l app.kubernetes.io/component=upgrader --field-selector=status.phase=Running -o name 2>/dev/null); do
            case "$seen" in *" $p "*) continue ;; esac
            seen="$seen$p "
            kubectl -n "$ns" logs -f --since-time="$t0" "$p" >> "$pod_log" 2>/dev/null &
        done
        sleep 2
    done
}
follow_pods &
follower=$!
disown $follower
stop_followers() {
    local rc=${1:-$?}
    pkill -P "$follower" 2>/dev/null || true
    kill "$follower" 2>/dev/null || true
    exit "$rc"
}
trap stop_followers EXIT
upgrader_logs() { cat "$pod_log" "$parked_log"; kubectl -n "$ns" logs --since-time="$t0" deploy/statbus-upgrader 2>/dev/null || true; }
# upgrader_logged TEXT: the upgrader logged TEXT (a fixed string) in this
# scenario. grep reads all of the logs, so the writer never meets a closed
# pipe, which pipefail would report as no match.
upgrader_logged() { upgrader_logs | grep -F -- "$1" >/dev/null; }
# The upgrade marker, in the server's format and place (the checkout's tmp/
# on the upgrader's home volume).
state_file() { kubectl -n "$ns" exec deploy/statbus-upgrader -- cat /home/statbus/statbus/tmp/upgrade-in-progress.json 2>/dev/null || true; }
# upgrader_status: the upgrader unit's state as ./sb upgrader status shows
# it in the pod; it exits 0 when the unit is active and runs the ./sb on
# disk.
upgrader_status() { kubectl -n "$ns" exec deploy/statbus-upgrader -- sh -c 'cd ~/statbus && ./sb upgrader status' 2>&1; }
# wait_upgrader_active: until the upgrader unit is active, as ./sb install
# leaves it starting ("the upgrader is starting": the start is queued, on a
# server and in the pod alike); its start must end within the bound
# (K8S_GATE_UPGRADER_START_S seconds, 300 by default). Exits non-zero when it
# does not.
wait_upgrader_active() {
    local deadline=$(( $(date +%s) + ${K8S_GATE_UPGRADER_START_S:-300} ))
    while :; do
        upgrader_status >/dev/null && return 0
        [ "$(date +%s)" -lt "$deadline" ] || return 1
        sleep 2
    done
}
# wait_settled: until the upgrade row for $to is final (completed, failed,
# rolled_back), no upgrade is recorded in the checkout, the upgrader pod is
# ready and its upgrader unit is active.
wait_settled() {
    for _ in $(seq 180); do
        case "$(upgrade_state "$to" 2>/dev/null)" in completed|failed|rolled_back) ;; *) sleep 10; continue ;; esac
        if kubectl -n "$ns" rollout status deploy/statbus-upgrader --timeout=5s >/dev/null 2>&1 && [ -z "$(state_file)" ] && upgrader_status >/dev/null; then
            upgrader_logs >> "$log"
            echo settled; return
        fi
        sleep 10
    done
    upgrader_logs >> "$log"
    { echo "not settled; ./sb upgrader status:"; upgrader_status; } >> "$log"
    echo timeout
}
# wait_log PATTERN: until the upgrader (the exec or any upgrader pod) logged
# PATTERN in this scenario.
wait_log() {
    for _ in $(seq 240); do
        { grep -qF -- "$1" "$log" || upgrader_logged "$1"; } && return 0
        sleep 2
    done
    return 1
}
# Fault points (cli/internal/inject), armed as the install-recovery harness
# arms them on a server: a drop-in of the upgrader's unit (inject.conf) sets
# STATBUS_INJECT_AT and the release file, TimeoutStopSec=5s so a stop does
# not wait out the 15 min the unit gives a rollback, and WatchdogSec=0 so the
# parked upgrader stays parked until its pod is deleted: with the unit's 120 s
# watchdog, a harness slower than that (a dropped tunnel, 2026-12-16) sees the
# supervisor abort the parked process instead, a different fault. The
# supervisor reads drop-ins as systemd does; ./sb upgrader install reloads,
# stop and start apply it. Both files are on the upgrader's home volume, so
# the next pod reads them too.
# arm_fault CLASS: park the upgrader at CLASS's site until the release file
# is removed.
arm_fault() {
    kubectl -n "$ns" exec deploy/statbus-upgrader -- sh -c '
        set -e
        d=$HOME/.config/statbus-upgrader/statbus-upgrader@.service.d
        r=$HOME/k8s-gate-fault-release
        mkdir -p "$d"
        printf "[Service]\nEnvironment=STATBUS_INJECT_AT=%s\nEnvironment=STATBUS_INJECT_STALL_UNTIL_REMOVED_FILE=%s\nTimeoutStopSec=5s\nWatchdogSec=0\n" "$1" "$r" > "$d/inject.conf"
        touch "$r"
        cd ~/statbus && ./sb upgrader install && ./sb upgrader stop && ./sb upgrader start' sh "$1" >> "$log" 2>&1 || fail "could not arm fault point $1"
    say "armed fault point $1"
}
# delete_upgrader_parked_at CLASS: once the upgrader is parked at CLASS's
# site (its INJECT line in this scenario), delete its pod and wait until it
# is gone, so the parked process ends there; then, in the next pod, remove
# the release file and the drop-in, so that pod's upgrader runs through.
# The kill lands in the step however late the harness looks.
delete_upgrader_parked_at() {
    local parked
    wait_log "INJECT: stalling at \"$1\"" || return 1
    # The parked pod's log is whole up to its fault point: keep it before the
    # pod and its log are gone (the followers' streams can lag or stop).
    parked=$(kubectl -n "$ns" get pods -l app.kubernetes.io/component=upgrader -o name)
    kubectl -n "$ns" logs --since-time="$t0" "$parked" > "$parked_log"
    kubectl -n "$ns" delete pod -l app.kubernetes.io/component=upgrader --grace-period=5 --wait=true --timeout=2m >/dev/null
    say "deleted the upgrader pod parked at $1"
    kubectl -n "$ns" rollout status deploy/statbus-upgrader --timeout=5m >/dev/null
    kubectl -n "$ns" exec deploy/statbus-upgrader -- sh -c 'rm -f "$HOME/k8s-gate-fault-release" "$HOME/.config/statbus-upgrader/statbus-upgrader@.service.d/inject.conf"' >> "$log" 2>&1
    say "released fault point $1 in the next pod"
}

# watch_rollback_services: from the rollback's start until it has restored
# the data and the checkout and regenerated the source's settings (the step
# before it starts the source's services), no app or worker pod runs: the
# upgrade stopped them before its handover, and they never meet the
# database between. Each round reads the pods first and the log after, so
# pods seen running while the later log still lacks the restore ran before
# it. A read that fails (a dropped tunnel) tells nothing, and the next round
# reads again. Runs in the background; its verdict is in $log.services.
watch_rollback_services() {
    : > "$log.services"
    (
        wait_log "Rolling back to the previous version" || exit 0
        restored="Regenerating source-version configuration with ./sb.old ... ok"
        for _ in $(seq 900); do
            if ! pods=$(kubectl -n "$ns" get pods -l 'app.kubernetes.io/component in (app,worker)' --field-selector=status.phase=Running -o name); then
                sleep 2; continue
            fi
            read_ok=1
            pod_now=$(kubectl -n "$ns" logs --since-time="$t0" deploy/statbus-upgrader 2>/dev/null) || read_ok=0
            if { cat "$pod_log" "$parked_log"; printf '%s\n' "$pod_now"; } | grep -F -- "$restored" >/dev/null; then
                echo "source restored" >> "$log.services"
                exit 0
            fi
            [ "$read_ok" -eq 1 ] || { sleep 2; continue; }
            n=$(printf '%s' "$pods" | grep -c . || true)
            [ "$n" -eq 0 ] || echo "app/worker running before the source was restored: $n" >> "$log.services"
            sleep 2
        done
    ) &
}
services_stayed_off() { grep -q "source restored" "$log.services" && ! grep -q "running before" "$log.services"; }

# A rollback switches the db off with the image's stop signal (SIGINT, a
# fast shutdown, 1qdkwf): db_off_seconds prints how long the rollback's
# 'switch app worker rest db off' took, from its first Waiting line to its
# Applied line (the db pod's 120 s grace ends in SIGKILL, so a smart
# shutdown waiting on a session shows as about 120). db_started_clean: the
# db's current start found it shut down cleanly.
db_off_seconds() {
    upgrader_logs | grep -o '[0-9][0-9]:[0-9][0-9]:[0-9][0-9] \(Waiting\|Applied\): switch app worker rest db off' \
        | awk '{split($1, t, ":"); s = t[1]*3600 + t[2]*60 + t[3]; if (w == "" && $2 == "Waiting:") w = s; if ($2 == "Applied:") { if (w == "") w = s; d = s - w; if (d < 0) d += 86400; print d; exit } }'
}
db_started_clean() { ! kubectl -n "$ns" logs db-0 | grep -q "not properly shut down"; }
rollback_stopped_db_fast() {
    local s
    s=$(db_off_seconds)
    [ -n "$s" ] || fail "the rollback logged no 'switch app worker rest db off'"
    [ "$s" -le 30 ] || fail "the rollback's db stop took ${s}s, want at most 30 (fast shutdown, 1qdkwf)"
    db_started_clean || fail "the db's start after the rollback logged 'not properly shut down'"
    say "rollback switched the db off in ${s}s; its next start was clean"
}
# checkout_at VERSION: the upgrader's checkout and its ./sb are both VERSION
# (2rex64: a rollback that leaves the target's ./sb on the source checkout).
checkout_at() {
    local head sb
    head=$(kubectl -n "$ns" exec deploy/statbus-upgrader -- sh -c 'cd ~/statbus && git rev-parse --short=8 HEAD')
    sb=$(kubectl -n "$ns" exec deploy/statbus-upgrader -- sh -c 'cd ~/statbus && ./sb --version' | head -1)
    [ "$head" = "${1:0:8}" ] || fail "checkout HEAD is $head, want ${1:0:8}"
    case "$sb" in *"sb version ${1:0:8} "*) ;; *) fail "./sb is '$sb', want ${1:0:8} (the checkout's)" ;; esac
}
migrations() { db "select count(*) || ' ' || max(version) from db.migration"; }
# arm_kill CLASS: the upgrade service exits 137 at CLASS's site once (the
# marker file is consumed), as a process the OS kills there; the supervisor
# restarts the unit in the same pod, as systemd does on a server. disarm
# removes the drop-in afterwards.
arm_kill() {
    kubectl -n "$ns" exec deploy/statbus-upgrader -- sh -c '
        set -e
        d=$HOME/.config/statbus-upgrader/statbus-upgrader@.service.d
        k=$HOME/k8s-gate-kill-armed
        mkdir -p "$d"
        printf "[Service]\nEnvironment=STATBUS_INJECT_AT=%s\nEnvironment=STATBUS_INJECT_KILL_AND_REMOVE_FILE=%s\nTimeoutStopSec=5s\nWatchdogSec=0\n" "$1" "$k" > "$d/inject.conf"
        touch "$k"
        cd ~/statbus && ./sb upgrader install && ./sb upgrader stop && ./sb upgrader start' sh "$1" >> "$log" 2>&1 || fail "could not arm fault point $1"
    say "armed one-shot kill at $1"
}
disarm() {
    kubectl -n "$ns" exec deploy/statbus-upgrader -- sh -c 'rm -f "$HOME/k8s-gate-kill-armed" "$HOME/.config/statbus-upgrader/statbus-upgrader@.service.d/inject.conf" && cd ~/statbus && ./sb upgrader install && ./sb upgrader stop && ./sb upgrader start' >> "$log" 2>&1 || fail "could not disarm the fault point"
}

probe_before() {
    db "create table if not exists public.k8s_gate_probe(v text); truncate public.k8s_gate_probe; insert into public.k8s_gate_probe values ('$scenario before $to')" >/dev/null
}
probe_kept() { [ "$(db "select v from public.k8s_gate_probe")" = "$scenario before $to" ]; }
# app_env KEY: KEY in the running app pod's environment, which it took from
# Secret statbus-env-app when it started (9ffe6m).
app_env() { kubectl -n "$ns" exec deploy/app -- printenv "$1" 2>/dev/null || true; }
# gather_bundle: ./sb support gather in the upgrader pod, the bundle kept
# beside the log as $log.bundle.
gather_bundle() {
    local f
    f=$(kubectl -n "$ns" exec deploy/statbus-upgrader -- sh -c 'cd ~/statbus && ./sb support gather' 2>&1 | sed -n 's/^Support bundle written to //p')
    [ -n "$f" ] || return 1
    kubectl -n "$ns" exec deploy/statbus-upgrader -- cat "$f" > "$log.bundle"
}
# bundle_section TITLE: the non-empty lines of the bundle's section TITLE.
bundle_section() { awk -v h="=== $1 ===" '$0 == h { on = 1; next } /^=== .* ===$/ { on = 0 } on && NF' "$log.bundle"; }
# bundle_has_db_log: the bundle carries the db's recent output as the
# cluster shows it: a line of its section is a line of `kubectl logs db-0`
# (c1b7dx: the bundle reads the services through the Runtime).
bundle_has_db_log() {
    bundle_section "kubectl -n $ns logs db (tail 200)" > "$log.bundle-db"
    kubectl -n "$ns" logs db-0 -c db --tail=200 | grep -v '^$' > "$log.db-tail"
    grep -Fxqf "$log.db-tail" "$log.bundle-db"
}
# bundle_has_journal: the bundle carries the upgrader's journal, as a
# server's carries journalctl's: its last lines are lines the supervisor
# echoed to the upgrader pod's log (ap7ydw).
bundle_has_journal() {
    bundle_section "automatic update service logs (tail 200)" | tail -5 > "$log.bundle-journal"
    kubectl -n "$ns" logs deploy/statbus-upgrader > "$log.upgrader-tail" 2>/dev/null
    [ -s "$log.bundle-journal" ] && ! grep -Fxvqf "$log.upgrader-tail" "$log.bundle-journal"
}
# upgrader_pod: '<uid> <image digest> <ready>' of the upgrader's pod, one
# line per pod. frame_digest VERSION: the digest of VERSION's
# statbus-upgrader where releases are published, which a site's mirror
# keeps. upgrader_pod_runs DIGEST: one pod, on DIGEST, ready.
upgrader_pod() {
    kubectl -n "$ns" get pods -l app.kubernetes.io/component=upgrader \
        -o jsonpath='{range .items[*]}{.metadata.uid} {.status.containerStatuses[0].imageID} {.status.containerStatuses[0].ready}{"\n"}{end}' |
        awk '{ sub(/.*@/, "", $2); print }'
}
frame_digest() {
    docker buildx imagetools inspect "ghcr.io/statisticsnorway/statbus-upgrader:${1:0:8}" --format '{{json .Manifest}}' |
        python3 -c 'import json, sys; print(json.load(sys.stdin)["digest"])'
}
upgrader_pod_runs() { [ "$(upgrader_pod | awk '{ print $2, $3 }')" = "$1 true" ]; }
# settings: every service's Secret statbus-env-<svc>, key=value sorted, as
# the upgrader last wrote it from the checkout's .env.
settings() {
    local s
    for s in db rest app worker proxy; do
        kubectl -n "$ns" get secret "statbus-env-$s" -o go-template="{{range \$k, \$v := .data}}$s {{\$k}}={{\$v}}{{\"\\n\"}}{{end}}"
    done
}

[ "$(running_version)" = "$from" ] || fail "site runs $(running_version), scenario needs $from"
[ -z "$(state_file)" ] || fail "an upgrade is recorded in the upgrader pod before the scenario: $(state_file | tr -d '\n' | cut -c1-300)"
for s in app worker rest; do
    [ "$(kubectl -n "$ns" get deploy "$s" -o jsonpath='{.status.readyReplicas}')" = 1 ] || fail "$s is not serving before the scenario"
done
[ -z "$(db "select left(commit_sha, 8) from public.upgrade where state = 'scheduled'")" ] || fail "an upgrade is already scheduled: $(db "select left(commit_sha, 8) from public.upgrade where state = 'scheduled'")"
say "start: $scenario on $flavour, $from -> $to, site https://$domain"
probe_before
settings_before=$(settings) || fail "could not read the services' settings (Secrets statbus-env-*)"
frame_before=$(upgrader_pod) || fail "could not read the upgrader pod"

case "$scenario" in
happy-upgrade)
    start_upgrade "$to"
    [ "$(wait_settled)" = settled ] || fail "upgrade did not settle"
    [ "$(upgrade_state "$to")" = completed ] || fail "upgrade row is $(upgrade_state "$to"), want completed: $(upgrade_error "$to")"
    # The upgrader pod runs <to>'s statbus-upgrader by digest (0edbym): the
    # same pod when <from>'s frame had that digest, else a new one, which
    # the checks below then exec into.
    want=$(frame_digest "$to") || fail "statbus-upgrader:${to:0:8} has no digest in the release registry"
    for _ in $(seq 60); do upgrader_pod_runs "$want" && break; sleep 5; done
    upgrader_pod_runs "$want" || fail "the upgrader pod runs '$(upgrader_pod)', want ready on $want (statbus-upgrader:${to:0:8}); before: $frame_before"
    if [ "${frame_before#* }" = "$want true" ]; then
        [ "$(upgrader_pod)" = "$frame_before" ] || fail "the frame kept its digest $want, but the upgrader pod was replaced: $frame_before -> $(upgrader_pod)"
        frame="the upgrader pod stayed on its unchanged frame ${want:7:12}"
    else
        frame="the upgrader pod moved to ${to:0:8}'s frame ${want:7:12} from $(echo "$frame_before" | awk '{ print substr($2, 8, 12) }')"
    fi
    [ "$(running_version)" = "$to" ] || fail "runs $(running_version), want $to"
    probe_kept || fail "data written before the upgrade is gone"
    [ -z "$(maintenance_key)" ] || fail "maintenance page still on"
    [ "$(site_code)" = 200 ] || fail "site answers $(site_code)"
    # <to> (test/k8s/gate-fixtures.sh) adds .env key K8S_GATE_SETTING for
    # app and db, as a release adds a setting: the upgrade carries the
    # target's settings to the pods, as Compose recreates from .env.
    [ "$(app_env K8S_GATE_SETTING)" = set-by-the-target ] || fail "the app runs without the setting $to adds: K8S_GATE_SETTING='$(app_env K8S_GATE_SETTING)', want set-by-the-target"
    [ "$(app_env PUBLIC_STATBUS_COMMIT_SHORT)" = "${to:0:8}" ] || fail "the app's settings name commit '$(app_env PUBLIC_STATBUS_COMMIT_SHORT)', want ${to:0:8}"
    # <to> also changes the generated Caddyfile: the proxy serves the new
    # one, and the site repository holds the upgrade's settings, sealed by
    # the upgrader (skjn5m).
    [ "$(site_header)" = set-by-the-target ] || fail "the site does not serve the Caddyfile $to generates: X-K8s-Gate='$(site_header)', want set-by-the-target"
    sealed_has .env K8S_GATE_SETTING=set-by-the-target || fail "the site repository's sealed .env lacks the setting $to adds: $(head -c 300 "$log.sealed")"
    gather_bundle || fail "./sb support gather wrote no bundle in the upgrader pod"
    bundle_has_db_log || fail "the support bundle in the upgrader pod lacks the db's log lines: $(head -2 "$log.bundle-db" 2>/dev/null | cut -c1-160)"
    bundle_has_journal || fail "the support bundle in the upgrader pod lacks the upgrader's journal: $(head -2 "$log.bundle-journal" 2>/dev/null | cut -c1-160)"
    # Scheduled logical backups run in the upgrader pod (due at its start
    # when the newest dump is older than BACKUP_INTERVAL, 24h) and land on
    # the backups volume db-backups at the checkout's dbdumps/, as on a
    # server: after the upgrade a dump younger than 24h is there, and the
    # snapshots volume holds none.
    fresh_dump() { kubectl -n "$ns" exec deploy/statbus-upgrader -- sh -c 'mountpoint -q "$HOME"/statbus/dbdumps && find "$HOME"/statbus/dbdumps -name "*.pg_dump" -mmin -1440 | grep -q .' >/dev/null 2>&1; }
    for _ in $(seq 120); do fresh_dump && break; sleep 2; done
    fresh_dump || fail "no dump younger than 24h on the backups volume: $(upgrader_logs | grep 'Scheduled backup' | tail -1)"
    snapshot_dumps=$(kubectl -n "$ns" exec deploy/statbus-upgrader -- sh -c 'find "$HOME"/statbus-upgrade-snapshots -name "*.pg_dump" | wc -l' 2>&1)
    [ "$snapshot_dumps" = 0 ] || fail "the snapshots volume holds dumps: $snapshot_dumps"
    pass "runs $to, data kept, serving, scheduled backup on the backups volume, $frame"
    ;;
missing-images)
    # As on a server, a version without published images is held: the row
    # stays scheduled with its images 'building' (the upgrader looks each
    # discovery cycle) and nothing is claimed, so the site keeps running.
    start_upgrade "$to" || true
    wait_log "images still building" || fail "the upgrader never looked at the images of $to"
    sleep 60
    [ "$(upgrade_state "$to")" = scheduled ] || fail "upgrade row is '$(upgrade_state "$to")', want scheduled (held for images): $(upgrade_error "$to")"
    [ "$(db "select docker_images_status from public.upgrade where left(commit_sha, 8) = '${to:0:8}' order by id desc limit 1")" = building ] || fail "images of $to not 'building'"
    [ "$(running_version)" = "$from" ] || fail "runs $(running_version), want $from unchanged"
    [ -z "$(maintenance_key)" ] || fail "maintenance page on while held"
    [ -z "$(state_file)" ] || fail "an upgrade is recorded while held"
    probe_kept || fail "data changed"
    [ "$(site_code)" = 200 ] || fail "site answers $(site_code)"
    # Unschedule as the admin UI does, so the next scenario starts clean.
    db "update public.upgrade set state = 'available', scheduled_at = null where state = 'scheduled'" >/dev/null
    pass "held for its images, site untouched"
    ;;
killed-after-commit)
    # A server's upgrade commits to <to> when it puts <to>'s ./sb in the
    # checkout and hands over to it; the pod lost right then is a server's
    # host losing power there.
    arm_fault pod-deleted-after-binary-swap
    start_upgrade "$to"
    delete_upgrader_parked_at pod-deleted-after-binary-swap || fail "the upgrader never parked after putting the ./sb of $to in the checkout"
    [ "$(wait_settled)" = settled ] || fail "upgrade did not settle"
    [ "$(upgrade_state "$to")" = completed ] || fail "upgrade row is '$(upgrade_state "$to")', want completed (a later upgrader pod finished it)"
    [ "$(running_version)" = "$to" ] || fail "runs $(running_version), want $to"
    probe_kept || fail "data lost"
    [ -z "$(maintenance_key)" ] || fail "maintenance page still on"
    [ "$(site_code)" = 200 ] || fail "site answers $(site_code)"
    pass "a new upgrader pod finished the interrupted upgrade"
    ;;
failed-migration)
    watch_rollback_services
    start_upgrade "$to"
    [ "$(wait_settled)" = settled ] || fail "upgrade did not settle"
    services_stayed_off || fail "app/worker ran during the rollback: $(cat "$log.services")"
    # The fixture changes the probe row and commits before it fails: the
    # upgrader's log must show it got that far, or the gate proves only a
    # version rollback, not the snapshot restore.
    { grep -q "fails on purpose" "$log" || upgrader_logged "fails on purpose"; } || fail "the fixture migration did not reach its deliberate failure (data was never changed)"
    [ "$(upgrade_state "$to")" = rolled_back ] || fail "upgrade row is $(upgrade_state "$to"), want rolled_back (rollback finished: rolled_back_at set, see the state CHECK on public.upgrade)"
    [ "$(running_version)" = "$from" ] || fail "runs $(running_version), want $from"
    probe_kept || fail "data not restored to before the upgrade"
    [ -z "$(maintenance_key)" ] || fail "maintenance page still on"
    [ "$(site_code)" = 200 ] || fail "site answers $(site_code)"
    rollback_stopped_db_fast
    # The target's db started with the target's settings (its added key)
    # before the migration failed; the rollback writes the source's back.
    [ "$(settings)" = "$settings_before" ] || fail "the services' settings after the rollback differ from before the upgrade in: $(diff <(echo "$settings_before") <(settings) | grep '^[<>]' | sed 's/^[<>] //' | cut -d= -f1 | sort -u | tr '\n' ' ')"
    [ "$(app_env PUBLIC_STATBUS_COMMIT_SHORT)" = "${from:0:8}" ] || fail "the app's settings name commit '$(app_env PUBLIC_STATBUS_COMMIT_SHORT)', want ${from:0:8}"
    pass "rolled back to $from with the data and settings of before"
    ;;
killed-during-rollback)
    watch_rollback_services
    arm_fault pod-deleted-during-rollback-restore
    start_upgrade "$to"
    # The pod lost while the rollback restores the snapshot: the next pod's
    # upgrader finds the rollback marker and restores again (the restore
    # makes the data volume equal to the snapshot, so a second one over a
    # partial one is the same).
    delete_upgrader_parked_at pod-deleted-during-rollback-restore || fail "the rollback never parked at its snapshot restore"
    { grep -q "fails on purpose" "$log" || upgrader_logged "fails on purpose"; } || fail "the fixture migration did not reach its deliberate failure (data was never changed)"
    [ "$(wait_settled)" = settled ] || fail "rollback did not settle"
    [ "$(upgrade_state "$to")" = rolled_back ] || fail "upgrade row is $(upgrade_state "$to"), want rolled_back (rollback finished: rolled_back_at set, see the state CHECK on public.upgrade)"
    services_stayed_off || fail "app/worker ran during the rollback: $(cat "$log.services")"
    [ "$(running_version)" = "$from" ] || fail "runs $(running_version), want $from"
    probe_kept || fail "data not restored to before the upgrade"
    [ -z "$(maintenance_key)" ] || fail "maintenance page still on"
    [ "$(site_code)" = 200 ] || fail "site answers $(site_code)"
    rollback_stopped_db_fast
    pass "a new upgrader pod finished the interrupted rollback"
    ;;
killed-during-binary-swap)
    # The upgrade service killed after it put <to>'s ./sb in the checkout and
    # before it recorded that it did (before its commit point): nothing of
    # <to> has run yet, so the restarted service rolls back, and the box is
    # at <from> on every axis: checkout, ./sb, database.
    before=$(migrations)
    arm_kill killed-by-system-during-binary-swap
    start_upgrade "$to"
    wait_log "status=137" || fail "the upgrade service was never killed at the binary swap"
    [ "$(wait_settled)" = settled ] || fail "upgrade did not settle"
    disarm
    [ "$(running_version)" = "$from" ] || fail "runs $(running_version), want $from"
    checkout_at "$from"
    [ "$(migrations)" = "$before" ] || fail "db.migration is '$(migrations)', want '$before' as before the upgrade"
    [ "$(upgrade_state "$to")" = rolled_back ] || fail "upgrade row is $(upgrade_state "$to"), want rolled_back"
    probe_kept || fail "data changed"
    [ -z "$(maintenance_key)" ] || fail "maintenance page still on"
    [ "$(site_code)" = 200 ] || fail "site answers $(site_code)"
    pass "the restarted upgrader rolled back: checkout, ./sb and database at $from"
    ;;
drifted-role-password)
    # A database volume that outlived its .env.credentials holds older
    # passwords (dbroles): here authenticator's, PostgREST's login. The
    # repair is the one install command, run where the upgrader runs.
    pw=$(grep -E '^POSTGRES_AUTHENTICATOR_PASSWORD=' "$site/.env" | cut -d= -f2-)
    [ -n "$pw" ] || fail "no POSTGRES_AUTHENTICATOR_PASSWORD in $site/.env"
    # authenticator_login PASSWORD: "1" when authenticator logs in over TCP
    # with PASSWORD, as PostgREST does.
    authenticator_login() { kubectl -n "$ns" exec db-0 -- env PGPASSWORD="$1" psql -h 127.0.0.1 -U authenticator -d postgres -Atc 'select 1' 2>/dev/null || true; }
    [ "$(authenticator_login "$pw")" = 1 ] || fail "authenticator does not log in with the .env password before the scenario"
    db "alter role authenticator password 'k8s-gate-drifted'" >/dev/null
    [ "$(authenticator_login "$pw")" != 1 ] || fail "the drift did not take: authenticator still logs in with the .env password"
    say "authenticator's password in the database now differs from .env"
    kubectl -n "$ns" exec deploy/statbus-upgrader -- sh -c 'cd ~/statbus && ./sb install' >> "$log" 2>&1 || fail "./sb install failed: $(tail -3 "$log" | tr '\n' ' ')"
    grep -F "The database held older passwords for" "$log" | grep -qF authenticator || fail "./sb install did not report repairing authenticator's password"
    [ "$(authenticator_login "$pw")" = 1 ] || fail "authenticator does not log in with the .env password after ./sb install"
    wait_upgrader_active || fail "the upgrader did not become active after ./sb install: $(upgrader_status | head -2 | tr '\n' ' ')"
    [ "$(running_version)" = "$from" ] || fail "runs $(running_version), want $from"
    probe_kept || fail "data changed"
    [ -z "$(maintenance_key)" ] || fail "maintenance page still on"
    [ "$(site_code)" = 200 ] || fail "site answers $(site_code)"
    pass "./sb install made authenticator's password equal to .env again"
    ;;
install-repairs-rollback)
    # The repair an operator runs when an upgrade is stuck (a server's
    # ./sb install, run where the upgrader runs): it stops the upgrader,
    # finds the rollback in the marker and finishes it. The upgrader is
    # parked in the rollback's restore; the drop-in goes first, so the
    # upgrader that install starts again runs without the fault point, and
    # the parked process keeps the environment it started with until
    # install stops it.
    arm_fault pod-deleted-during-rollback-restore
    start_upgrade "$to"
    wait_log 'INJECT: stalling at "pod-deleted-during-rollback-restore"' || fail "the rollback never parked at its snapshot restore"
    { grep -q "fails on purpose" "$log" || upgrader_logged "fails on purpose"; } || fail "the fixture migration did not reach its deliberate failure (data was never changed)"
    kubectl -n "$ns" exec deploy/statbus-upgrader -- sh -c 'rm -f "$HOME/.config/statbus-upgrader/statbus-upgrader@.service.d/inject.conf"' >> "$log" 2>&1
    say "the upgrader is parked in the rollback's restore; running ./sb install"
    # Exit 75 is install's report of a rollback it finished (the previous
    # version back and serving; install.sh says so); the state decides.
    rc=0; kubectl -n "$ns" exec deploy/statbus-upgrader -- sh -c 'cd ~/statbus && ./sb install' >> "$log" 2>&1 || rc=$?
    say "./sb install exited $rc"
    kubectl -n "$ns" exec deploy/statbus-upgrader -- sh -c 'rm -f "$HOME/k8s-gate-fault-release"' >> "$log" 2>&1
    case $rc in 0|75) ;; *) fail "./sb install failed (exit $rc): $(tail -3 "$log" | tr '\n' ' ')" ;; esac
    grep -qF "Repairing upgrade" "$log" || fail "./sb install did not take up the recorded upgrade"
    [ "$(wait_settled)" = settled ] || fail "rollback did not settle after ./sb install"
    [ "$(upgrade_state "$to")" = rolled_back ] || fail "upgrade row is $(upgrade_state "$to"), want rolled_back"
    [ "$(running_version)" = "$from" ] || fail "runs $(running_version), want $from"
    checkout_at "$from"
    probe_kept || fail "data not restored to before the upgrade"
    [ -z "$(maintenance_key)" ] || fail "maintenance page still on"
    [ "$(site_code)" = 200 ] || fail "site answers $(site_code)"
    pass "./sb install finished the interrupted rollback"
    ;;
unreachable-5432)
    # The install ends by reaching the site through its name (d48tfk):
    # with the box's address not answering on 5432 the workstation's
    # install at <from> names that step and fails; answering again, the
    # same install reaches the site on 443 and 5432.
    # stop_followers exits with the status the scenario exits with.
    trap 'rc=$?; unblock_5432 >> "$log" 2>&1; stop_followers "$rc"' EXIT
    block_5432 >> "$log" 2>&1 || fail "could not block 5432 on the box"
    say "5432 blocked on the box; the workstation's install runs at $from"
    if "${K8S_GATE_WORKSTATION_INSTALL:-$here/workstation-install.sh}" "$flavour" "$site" "$from" >> "$log" 2>&1; then
        fail "the workstation's install succeeded with 5432 not answering"
    fi
    grep -qF "does not answer PostgreSQL over TLS on 5432 for $domain" "$log" \
        || fail "the workstation's install did not name 5432 as the missing step: $(tail -3 "$log" | tr '\n' ' ')"
    unblock_5432 >> "$log" 2>&1 || fail "could not unblock 5432 on the box"
    trap stop_followers EXIT
    say "named; 5432 answers again, the install runs again"
    : > "$log.again"
    "${K8S_GATE_WORKSTATION_INSTALL:-$here/workstation-install.sh}" "$flavour" "$site" "$from" >> "$log.again" 2>&1 \
        || fail "the workstation's install with 5432 answering failed: $(tail -3 "$log.again" | tr '\n' ' ')"
    cat "$log.again" >> "$log"
    grep -qF "The site answers through its name: https://$domain and PostgreSQL over TLS on $domain:5432" "$log.again" \
        || fail "the workstation's install did not report reaching the site through its name"
    [ "$(running_version)" = "$from" ] || fail "runs $(running_version), want $from"
    [ "$(site_code)" = 200 ] || fail "site answers $(site_code)"
    pass "with 5432 blocked the install named it and failed; unblocked it reached the site on 443 and 5432"
    ;;
network-policy)
    # The chart's ingress policies (jyyebx), as on a server: db 5432 and
    # rest 3000 answer the StatBus pods that use them, PostgREST's admin
    # 3001 no pod (its probes come from the node). A pod in another
    # namespace, which reaches the app, is blocked on all three; the
    # upgrader connects to db and rest and is blocked on the admin port;
    # rest stays ready and the site serves. No upgrade: <to> is unused.
    probe_ns=k8s-gate-probe
    # The namespace goes on exit; its output stays out of $log, whose last
    # line is the verdict gates.sh reads.
    trap 'rc=$?; kubectl delete ns "$probe_ns" --wait=false >> "$log.probe-ns" 2>&1; stop_followers "$rc"' EXIT
    # The probe runs the db's image, on the node already (and through the
    # mirror at air-gap level 1); bash's /dev/tcp makes the connection.
    img=$(kubectl -n "$ns" get statefulset db -o jsonpath='{.spec.template.spec.containers[0].image}')
    kubectl create ns "$probe_ns" >> "$log" 2>&1 || fail "could not create namespace $probe_ns"
    kubectl -n "$probe_ns" run probe --image="$img" --image-pull-policy=IfNotPresent --restart=Never --command -- sleep 900 >> "$log" 2>&1 \
        || fail "could not start the probe pod"
    kubectl -n "$probe_ns" wait --for=condition=Ready pod/probe --timeout=180s >> "$log" 2>&1 || fail "the probe pod did not become ready"
    rest_ip=$(kubectl -n "$ns" get pods -l app.kubernetes.io/component=rest -o jsonpath='{.items[0].status.podIP}')
    [ -n "$rest_ip" ] || fail "no rest pod address"
    # connect FROM HOST PORT: 'open', or 'blocked (exit N)' when the
    # connection fails (kube-router rejects what a policy denies; 124 is a
    # 5 s timeout, a dropped connection).
    connect() {
        local rc=0
        case $1 in
        probe)    kubectl -n "$probe_ns" exec probe -- timeout 5 bash -c "</dev/tcp/$2/$3" >/dev/null 2>&1 || rc=$? ;;
        upgrader) kubectl -n "$ns" exec deploy/statbus-upgrader -- timeout 5 bash -c "</dev/tcp/$2/$3" >/dev/null 2>&1 || rc=$? ;;
        esac
        case $rc in 0) echo open ;; *) echo "blocked (exit $rc)" ;; esac
    }
    expect() { # FROM HOST PORT WANT (open or blocked)
        local got; got=$(connect "$1" "$2" "$3")
        say "$1 -> $2:$3: $got"
        case $got in "$4"*) ;; *) fail "$1 -> $2:$3 is $got, want $4" ;; esac
    }
    expect probe app.$ns.svc 3000 open
    expect probe rest.$ns.svc 3000 blocked
    expect probe "$rest_ip" 3001 blocked
    expect probe db.$ns.svc 5432 blocked
    expect upgrader rest.$ns.svc 3000 open
    expect upgrader db.$ns.svc 5432 open
    expect upgrader "$rest_ip" 3001 blocked
    [ "$(kubectl -n "$ns" get deploy rest -o jsonpath='{.status.readyReplicas}')" = 1 ] || fail "rest is not ready: its probes on the admin port fail"
    [ "$(site_code)" = 200 ] || fail "site answers $(site_code)"
    pass "another namespace's pod reaches the app and is blocked on rest 3000, the admin 3001 and db 5432; the upgrader reaches rest and db, not the admin port; rest ready, site serving"
    ;;
metrics)
    # /metrics (gz4hf7) answers 200 text/plain with statbus_check_status
    # equal to /monitor's statuses and the numbers of its checks, also
    # during maintenance. No upgrade: <to> is unused.
    get() { curl -s ${K8S_BOX_IP:+--resolve "$domain:443:$K8S_BOX_IP"} --cacert "$root/tmp/statbus-k8s-$flavour/ca/ca.crt" -D "$log.h" -o "$log.$2" "https://$domain$1"; }
    # same_reading WHEN: /monitor and /metrics read once each, from the same
    # reading (its timestamp; the upgrader writes a new one every minute, so
    # a pair can straddle it and is read again).
    same_reading() {
        local i mts pts
        for i in 1 2 3; do
            get /metrics prom || fail "$1: /metrics did not answer"
            mcode=$(awk 'NR==1 {print $2}' "$log.h"); mtype=$(tr -d '\r' < "$log.h" | sed -n 's/^[Cc]ontent-[Tt]ype: *//p')
            [ "$mcode" = 200 ] || fail "$1: /metrics answers $mcode"
            case $mtype in text/plain*) ;; *) fail "$1: /metrics is '$mtype', want text/plain" ;; esac
            get /monitor json || fail "$1: /monitor did not answer"
            ocode=$(awk 'NR==1 {print $2}' "$log.h")
            mts=$(jq -r '.checked_at | sub("\\.[0-9]+"; "") | fromdateiso8601' "$log.json")
            pts=$(awk '$1 == "statbus_reading_timestamp_seconds" {printf "%d", $2}' "$log.prom")
            [ "$mts" = "$pts" ] && return
            say "$1: /monitor at $mts, /metrics at $pts: a new reading between them, read again"
        done
        fail "$1: /monitor and /metrics never showed the same reading"
    }
    judge() {
        same_reading "$1"
        say "$1: /metrics $mcode '$mtype', /monitor $ocode"
        jq -r '.checks[] | .name + " " + ({ok: "0", warning: "1", critical: "2", unknown: "3"}[.status] // ("?" + .status))' "$log.json" | sort > "$log.want"
        sed -n 's/^statbus_check_status{check="\(.*\)"} \(.*\)$/\1 \2/p' "$log.prom" | sort > "$log.got"
        cat "$log.want" >> "$log"
        [ -s "$log.want" ] && diff "$log.want" "$log.got" >> "$log" || fail "$1: statbus_check_status is not /monitor's statuses (diff in $log)"
        # The numbers its details name: the services count ("5/5 running")
        # and a volume's use for each volume the disk check reads.
        svc=$(jq -r '.checks[] | select(.name == "services") | .detail' "$log.json")
        want_n=$(printf '%s' "$svc" | sed -n 's|^\([0-9]*\)/\([0-9]*\) .*|\1 \2|p')
        got_n=$(awk '$1 == "statbus_services_running" {r = $2} $1 == "statbus_services_required" {q = $2} END {print r, q}' "$log.prom")
        [ -n "$want_n" ] && [ "$want_n" = "$got_n" ] || fail "$1: services '$svc' on /monitor, running/required '$got_n' on /metrics"
        vols=$(jq -r '.checks[] | select(.name == "disk") | .detail' "$log.json" | sed -n 's/^\([0-9]*\) volumes.*/\1/p')
        nv=$(grep -c '^statbus_volume_used_ratio{volume="[^"]*"} [0-9.]*$' "$log.prom")
        [ -n "$vols" ] && [ "$nv" = "$vols" ] || fail "$1: /monitor's disk check reads ${vols:-no} volumes, /metrics has $nv statbus_volume_used_ratio"
    }
    judge serving
    trap 'rc=$?; kubectl -n "$ns" exec deploy/statbus-upgrader -- rm -f /home/statbus/statbus/maintenance/active >> "$log.maint" 2>&1; stop_followers "$rc"' EXIT
    kubectl -n "$ns" exec deploy/statbus-upgrader -- touch /home/statbus/statbus/maintenance/active || fail "could not turn maintenance on"
    [ "$(site_code)" = 503 ] || fail "maintenance on, the site answers $(site_code), want 503"
    judge maintenance
    kubectl -n "$ns" exec deploy/statbus-upgrader -- rm -f /home/statbus/statbus/maintenance/active || fail "could not turn maintenance off"
    trap stop_followers EXIT
    for _ in $(seq 30); do [ "$(site_code)" = 200 ] && break; sleep 2; done
    [ "$(site_code)" = 200 ] || fail "maintenance off, site answers $(site_code)"
    pass "/metrics 200 text/plain with /monitor's statuses and the services and volume numbers, serving and during maintenance"
    ;;
workstation-rerun)
    # The operator runs the install again from the workstation, whose files
    # predate the upgrade: it takes the site's files from the site
    # repository, so the site keeps what the upgrade set.
    start_upgrade "$to"
    [ "$(wait_settled)" = settled ] || fail "upgrade did not settle"
    [ "$(upgrade_state "$to")" = completed ] || fail "upgrade row is $(upgrade_state "$to"), want completed: $(upgrade_error "$to")"
    [ "$(app_env K8S_GATE_SETTING)" = set-by-the-target ] || fail "the app runs without the setting $to adds after the upgrade"
    say "upgraded to $to; the workstation's install runs again at $to"
    "${K8S_GATE_WORKSTATION_INSTALL:-$here/workstation-install.sh}" "$flavour" "$site" "$to" >> "$log" 2>&1 \
        || fail "the workstation's install at $to failed: $(tail -3 "$log" | tr '\n' ' ')"
    grep -qF "The site's settings: taken from the site repository" "$log" || fail "the workstation's install did not take the site's settings from the site repository"
    for _ in $(seq 60); do site_applied && break; sleep 5; done
    site_applied || fail "the GitOps tool did not apply the site repository's main after the workstation's install"
    [ "$(env_secret app K8S_GATE_SETTING)" = set-by-the-target ] || fail "after the workstation's install Secret statbus-env-app has K8S_GATE_SETTING='$(env_secret app K8S_GATE_SETTING)', want set-by-the-target"
    [ "$(env_secret db K8S_GATE_SETTING)" = set-by-the-target ] || fail "after the workstation's install Secret statbus-env-db has K8S_GATE_SETTING='$(env_secret db K8S_GATE_SETTING)', want set-by-the-target"
    sealed_has .env K8S_GATE_SETTING=set-by-the-target || fail "after the workstation's install the site repository's sealed .env lacks K8S_GATE_SETTING"
    [ "$(site_header)" = set-by-the-target ] || fail "after the workstation's install the site serves X-K8s-Gate='$(site_header)', want set-by-the-target"
    [ "$(running_version)" = "$to" ] || fail "runs $(running_version), want $to"
    probe_kept || fail "data lost"
    [ -z "$(maintenance_key)" ] || fail "maintenance page still on"
    [ "$(site_code)" = 200 ] || fail "site answers $(site_code)"
    pass "the workstation's install at $to kept the settings the upgrade set"
    ;;
pod-setting-survives-upgrade)
    # As on a server: the operator changes a setting in the checkout and
    # runs ./sb install there; the next upgrade keeps it.
    [ "$(app_env PUBLIC_DEBUG)" != true ] || fail "PUBLIC_DEBUG is already true before the scenario"
    kubectl -n "$ns" exec deploy/statbus-upgrader -- sh -c 'cd ~/statbus && sed -i "s/^PUBLIC_DEBUG=.*/PUBLIC_DEBUG=true/" .env.config && ./sb config generate && ./sb install' >> "$log" 2>&1 \
        || fail "changing PUBLIC_DEBUG with ./sb install in the upgrader pod failed: $(tail -3 "$log" | tr '\n' ' ')"
    wait_upgrader_active || fail "the upgrader did not become active after ./sb install: $(upgrader_status | head -2 | tr '\n' ' ')"
    [ "$(app_env PUBLIC_DEBUG)" = true ] || fail "after ./sb install in the pod the app has PUBLIC_DEBUG='$(app_env PUBLIC_DEBUG)', want true"
    sealed_has .env.config PUBLIC_DEBUG=true || fail "after ./sb install in the pod the site repository's sealed .env.config lacks PUBLIC_DEBUG=true: $(head -c 300 "$log.sealed")"
    say "PUBLIC_DEBUG=true set in the pod's checkout and sealed; upgrading to $to"
    start_upgrade "$to"
    [ "$(wait_settled)" = settled ] || fail "upgrade did not settle"
    [ "$(upgrade_state "$to")" = completed ] || fail "upgrade row is $(upgrade_state "$to"), want completed: $(upgrade_error "$to")"
    [ "$(running_version)" = "$to" ] || fail "runs $(running_version), want $to"
    [ "$(app_env PUBLIC_DEBUG)" = true ] || fail "after the upgrade the app has PUBLIC_DEBUG='$(app_env PUBLIC_DEBUG)', want true (set in the pod before it)"
    [ "$(app_env K8S_GATE_SETTING)" = set-by-the-target ] || fail "the app runs without the setting $to adds"
    sealed_has .env.config PUBLIC_DEBUG=true || fail "after the upgrade the site repository's sealed .env.config lacks PUBLIC_DEBUG=true"
    probe_kept || fail "data lost"
    [ -z "$(maintenance_key)" ] || fail "maintenance page still on"
    [ "$(site_code)" = 200 ] || fail "site answers $(site_code)"
    pass "the setting changed in the pod's checkout is in effect and sealed, before and after the upgrade to $to"
    ;;
unsigned-target)
    # <to> is a commit no trusted signer signed: the upgrader refuses it as a
    # server's does (commit signature verification), before any image tag
    # is committed to the site repository.
    start_upgrade "$to" || true
    for _ in $(seq 60); do
        case "$(upgrade_state "$to")" in failed|"") ;; *) sleep 5; continue ;; esac
        break
    done
    { [ "$(upgrade_state "$to")" = failed ] && upgrade_error "$to" | grep -qi "signature"; } || { grep -qi "signature" "$log" && [ -z "$(upgrade_state "$to")" ]; } \
        || fail "not refused for its signature: row '$(upgrade_state "$to")' $(upgrade_error "$to")"
    [ "$(running_version)" = "$from" ] || fail "runs $(running_version), want $from unchanged"
    [ -z "$(maintenance_key)" ] || fail "maintenance page on after a refusal"
    probe_kept || fail "data changed"
    [ "$(site_code)" = 200 ] || fail "site answers $(site_code)"
    pass "unsigned target refused, site untouched"
    ;;
*) fail "unknown scenario $scenario" ;;
esac
}
