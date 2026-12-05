#!/usr/bin/env bash
# Kubernetes gate scenarios (task 3rpv14). The Kubernetes counterpart of
# test/install-recovery: each scenario drives a real site on a real cluster
# (ops/k8s-box.sh + ops/k8s/site-up.sh) through one upgrade, healthy or
# broken at one point, and asserts the state the site must reach: the
# version it runs, its data, and that it serves.
#
#   test/k8s/run.sh <argo|flux|partner> <site-dir> <scenario> <from> <to>
#
# Scenarios:
#   happy-upgrade        <from> -> <to> succeeds; data kept; maintenance only
#   missing-images       target without images is refused; nothing changes
#   unsigned-target      a target no trusted signer signed is refused; nothing changes
#   killed-after-commit  the upgrade Job is killed right after its commit;
#                        re-running the upgrader finishes the upgrade
#   failed-migration     <to> carries a migration that fails; the upgrader
#                        rolls back to <from> with the data of before
#   killed-during-rollback  as failed-migration, but the upgrade Job is killed
#                        as its rollback starts; re-running the upgrader for
#                        <to> finishes the rollback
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
db() { kubectl -n "$ns" exec db-0 -- psql -U postgres -d "$(grep -E '^POSTGRES_APP_DB=' "$site/.env" | cut -d= -f2)" -Atc "$1"; }
# The site's certificate is from the box's test CA (ops/k8s/site-up.sh);
# --resolve reaches the box by its address whatever the local resolver does.
site_code() { curl -s ${K8S_BOX_IP:+--resolve "$domain:443:$K8S_BOX_IP"} --cacert "$root/tmp/statbus-k8s-$flavour/ca/ca.crt" -o /dev/null -w '%{http_code}' "https://$domain/rest/rpc/auth_status" || true; }
# The proxy shows maintenance while the key "active" exists, whatever its
# value (an empty value still serves 503): print "active" when it does.
maintenance_key() { kubectl -n "$ns" get cm statbus-maintenance -o go-template='{{range $k, $v := .data}}{{if eq $k "active"}}active{{end}}{{end}}' 2>/dev/null || true; }

# The upgrader runs in the upgrader pod (helm/statbus upgrader.yaml), as sb
# runs on a server's host. The upgrade commit replaces that pod; the new
# pod finishes the upgrade at start. So a scenario starts the upgrade with
# kubectl exec and judges the outcome by the site's state, not the exec.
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
# Every upgrader pod's log, kept: the handover and the rollback's last commit
# replace the pod, and the steps a replaced pod logged are evidence too.
pod_log=$log.pods
: > "$pod_log"
follow_pods() {
    local seen=" "
    while :; do
        # Only running pods: kubectl logs -f on a pod still starting exits
        # at once, and that pod would never be followed again.
        for p in $(kubectl -n "$ns" get pods -l app.kubernetes.io/component=upgrader --field-selector=status.phase=Running -o name 2>/dev/null); do
            case "$seen" in *" $p "*) continue ;; esac
            seen="$seen$p "
            kubectl -n "$ns" logs -f "$p" >> "$pod_log" 2>/dev/null &
        done
        sleep 2
    done
}
follow_pods &
follower=$!
disown $follower
stop_followers() {
    local rc=$?
    pkill -P "$follower" 2>/dev/null || true
    kill "$follower" 2>/dev/null || true
    exit "$rc"
}
trap stop_followers EXIT
upgrader_logs() { cat "$pod_log"; kubectl -n "$ns" logs deploy/statbus-upgrader 2>/dev/null || true; }
# The upgrade marker, in the server's format and place (the checkout's tmp/
# on the upgrader's home volume).
state_file() { kubectl -n "$ns" exec deploy/statbus-upgrader -- cat /home/statbus/statbus/tmp/upgrade-in-progress.json 2>/dev/null || true; }
# wait_settled: until the upgrade row for $to is final (completed, failed,
# rolled_back), no upgrade is recorded on the backup volume and the
# upgrader pod is ready.
wait_settled() {
    for _ in $(seq 180); do
        case "$(upgrade_state "$to" 2>/dev/null)" in completed|failed|rolled_back) ;; *) sleep 10; continue ;; esac
        if kubectl -n "$ns" rollout status deploy/statbus-upgrader --timeout=5s >/dev/null 2>&1 && [ -z "$(state_file)" ]; then
            upgrader_logs >> "$log"
            echo settled; return
        fi
        sleep 10
    done
    upgrader_logs >> "$log"
    echo timeout
}
# wait_log PATTERN: until the running upgrader (exec or pod) logged PATTERN.
wait_log() {
    for _ in $(seq 240); do
        { grep -q "$1" "$log" || upgrader_logs | grep -q "$1"; } && return 0
        sleep 2
    done
    return 1
}

# no_source_services_before_source_upgrader: from the rollback's return
# commit until the source's upgrader pod runs, no app or worker pod runs
# (the return commit keeps their switches off; the source upgrader starts
# them). Runs in the background; its verdict is in $log.services.
watch_rollback_services() {
    : > "$log.services"
    (
        wait_log "Returning the site to the source version" || exit 0
        for _ in $(seq 600); do
            up=$(kubectl -n "$ns" get deploy upgrader -o jsonpath='{.spec.template.spec.containers[0].image}' | sed 's/.*://')
            ready=$(kubectl -n "$ns" get deploy upgrader -o jsonpath='{.status.updatedReplicas}')
            [ "$up" = "$from" ] && [ "${ready:-0}" -ge 1 ] && { echo "source upgrader up" >> "$log.services"; exit 0; }
            n=$(kubectl -n "$ns" get pods -l 'app.kubernetes.io/component in (app,worker)' --field-selector=status.phase=Running -o name | wc -l)
            [ "$n" -eq 0 ] || echo "app/worker running before the source upgrader: $n" >> "$log.services"
            sleep 2
        done
    ) &
}
services_stayed_off() { grep -q "source upgrader up" "$log.services" && ! grep -q "running before" "$log.services"; }

probe_before() {
    db "create table if not exists public.k8s_gate_probe(v text); truncate public.k8s_gate_probe; insert into public.k8s_gate_probe values ('$scenario before $to')" >/dev/null
}
probe_kept() { [ "$(db "select v from public.k8s_gate_probe")" = "$scenario before $to" ]; }

[ "$(running_version)" = "$from" ] || fail "site runs $(running_version), scenario needs $from"
[ -z "$(state_file)" ] || fail "an upgrade is recorded in the upgrader pod before the scenario: $(state_file | tr -d '\n' | cut -c1-300)"
for s in app worker rest; do
    [ "$(kubectl -n "$ns" get deploy "$s" -o jsonpath='{.status.readyReplicas}')" = 1 ] || fail "$s is not serving before the scenario"
done
[ -z "$(db "select left(commit_sha, 8) from public.upgrade where state = 'scheduled'")" ] || fail "an upgrade is already scheduled: $(db "select left(commit_sha, 8) from public.upgrade where state = 'scheduled'")"
say "start: $scenario on $flavour, $from -> $to, site https://$domain"
probe_before

case "$scenario" in
happy-upgrade)
    start_upgrade "$to"
    [ "$(wait_settled)" = settled ] || fail "upgrade did not settle"
    [ "$(upgrade_state "$to")" = completed ] || fail "upgrade row is $(upgrade_state "$to"), want completed: $(upgrade_error "$to")"
    [ "$(running_version)" = "$to" ] || fail "runs $(running_version), want $to"
    probe_kept || fail "data written before the upgrade is gone"
    [ -z "$(maintenance_key)" ] || fail "maintenance page still on"
    [ "$(site_code)" = 200 ] || fail "site answers $(site_code)"
    # Scheduled logical backups run in the upgrader pod (due at its start
    # when the newest dump is older than BACKUP_INTERVAL, 24h) and land on
    # the snapshot volume: after the upgrade a dump younger than 24h is there.
    fresh_dump() { kubectl -n "$ns" exec deploy/statbus-upgrader -- sh -c 'find "$HOME"/statbus-upgrade-snapshots/dbdumps -name "*.pg_dump" -mmin -1440 | grep -q .' >/dev/null 2>&1; }
    for _ in $(seq 120); do fresh_dump && break; sleep 2; done
    fresh_dump || fail "no dump younger than 24h on the snapshot volume: $(upgrader_logs | grep 'Scheduled backup' | tail -1)"
    pass "runs $to, data kept, serving, scheduled backup on the snapshot volume"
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
    start_upgrade "$to"
    wait_log "Committed $to as" || fail "the upgrader never committed"
    kubectl -n "$ns" delete pod -l app.kubernetes.io/component=upgrader --wait=false >/dev/null
    say "killed the upgrader pod right after its commit"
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
    services_stayed_off || fail "app/worker ran before the source upgrader: $(cat "$log.services")"
    # The fixture changes the probe row and commits before it fails: the
    # migrate Job's log must show it got that far, or the gate proves only
    # a version rollback, not the snapshot restore.
    { grep -q "fails on purpose" "$log" || upgrader_logs | grep -q "fails on purpose"; } || fail "the fixture migration did not reach its deliberate failure (data was never changed)"
    [ "$(upgrade_state "$to")" = rolled_back ] || fail "upgrade row is $(upgrade_state "$to"), want rolled_back (rollback finished: rolled_back_at set, see the state CHECK on public.upgrade)"
    [ "$(running_version)" = "$from" ] || fail "runs $(running_version), want $from"
    probe_kept || fail "data not restored to before the upgrade"
    [ -z "$(maintenance_key)" ] || fail "maintenance page still on"
    [ "$(site_code)" = 200 ] || fail "site answers $(site_code)"
    pass "rolled back to $from with the data of before"
    ;;
killed-during-rollback)
    watch_rollback_services
    start_upgrade "$to"
    wait_log "Returning the site to the source version" || fail "no rollback started"
    { grep -q "fails on purpose" "$log" || upgrader_logs | grep -q "fails on purpose"; } || fail "the fixture migration did not reach its deliberate failure (data was never changed)"
    kubectl -n "$ns" delete pod -l app.kubernetes.io/component=upgrader --wait=false >/dev/null
    say "killed the upgrader pod as its rollback started"
    [ "$(wait_settled)" = settled ] || fail "rollback did not settle"
    [ "$(upgrade_state "$to")" = rolled_back ] || fail "upgrade row is $(upgrade_state "$to"), want rolled_back (rollback finished: rolled_back_at set, see the state CHECK on public.upgrade)"
    services_stayed_off || fail "app/worker ran before the source upgrader: $(cat "$log.services")"
    [ "$(running_version)" = "$from" ] || fail "runs $(running_version), want $from"
    probe_kept || fail "data not restored to before the upgrade"
    [ -z "$(maintenance_key)" ] || fail "maintenance page still on"
    [ "$(site_code)" = 200 ] || fail "site answers $(site_code)"
    pass "a new upgrader pod finished the interrupted rollback"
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
