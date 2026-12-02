#!/usr/bin/env bash
# Kubernetes gate scenarios (task 3rpv14). The Kubernetes counterpart of
# test/install-recovery: each scenario drives a real site on a real cluster
# (ops/k8s-box.sh + ops/k8s/site-up.sh) through one upgrade, healthy or
# broken at one point, and asserts the state the site must reach: the
# version it runs, its data, and that it serves.
#
#   test/k8s/run.sh <argo|flux> <site-dir> <scenario> <from> <to>
#
# Scenarios:
#   happy-upgrade        <from> -> <to> succeeds; data kept; maintenance only
#   missing-images       target without images is refused; nothing changes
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
site_code() { curl -s -o /dev/null -w '%{http_code}' "https://$domain/rest/rpc/auth_status" || true; }
maintenance_key() { kubectl -n "$ns" get cm statbus-maintenance -o jsonpath='{.data.active}' 2>/dev/null || true; }

# upgrade_job TARGET JOB [IMAGE_VERSION]: the upgrader runs from the target's
# db image unless IMAGE_VERSION names another (a target without images).
upgrade_job() {
    local version=$1 job=$2 image=${3:-$1}
    kubectl -n "$ns" delete job "$job" --ignore-not-found >/dev/null
    sed -e "s/name: upgrade-VERSION/name: $job/" -e "s/statbus-db:VERSION/statbus-db:$image/" -e "s/VERSION/$version/g" \
        -e "s|ssh://SITE-REPOSITORY-URL|ssh://soft-serve.git.svc.cluster.local:23231/site.git|" \
        -e "s|https://SITE_DOMAIN|https://$domain|" \
        -e "s|\"--gitops\", \"argocd\"|\"--gitops\", \"$([ "$flavour" = argo ] && echo argocd || echo flux)\"|" \
        "$root/ops/k8s/upgrade-job.yaml" | kubectl -n "$ns" apply -f - >/dev/null
}

wait_job() {
    local job=$1
    for _ in $(seq 240); do
        local s
        s=$(kubectl -n "$ns" get job "$job" -o jsonpath='{.status.succeeded}/{.status.failed}')
        case "$s" in 1/*) kubectl -n "$ns" logs "job/$job" >> "$log"; echo succeeded; return ;;
                     */1) kubectl -n "$ns" logs "job/$job" >> "$log"; echo failed; return ;; esac
        sleep 10
    done
    echo timeout
}

probe_before() {
    db "create table if not exists public.k8s_gate_probe(v text); truncate public.k8s_gate_probe; insert into public.k8s_gate_probe values ('$scenario before $to')" >/dev/null
}
probe_kept() { [ "$(db "select v from public.k8s_gate_probe")" = "$scenario before $to" ]; }

[ "$(running_version)" = "$from" ] || fail "site runs $(running_version), scenario needs $from"
say "start: $scenario on $flavour, $from -> $to, site https://$domain"
probe_before

case "$scenario" in
happy-upgrade)
    upgrade_job "$to" "upgrade-$to"
    [ "$(wait_job "upgrade-$to")" = succeeded ] || fail "upgrade Job did not succeed"
    [ "$(running_version)" = "$to" ] || fail "runs $(running_version), want $to"
    probe_kept || fail "data written before the upgrade is gone"
    [ -z "$(maintenance_key)" ] || fail "maintenance page still on"
    [ "$(site_code)" = 200 ] || fail "site answers $(site_code)"
    pass "runs $to, data kept, serving"
    ;;
missing-images)
    upgrade_job "$to" "upgrade-missing" "$from"
    [ "$(wait_job "upgrade-missing")" = failed ] || fail "upgrade to a version without images did not fail"
    grep -q "preflight: image .* does not exist; nothing changed" "$log" || fail "refusal was not the preflight"
    [ "$(running_version)" = "$from" ] || fail "runs $(running_version), want $from unchanged"
    [ -z "$(maintenance_key)" ] || fail "maintenance page on after a refusal"
    probe_kept || fail "data changed"
    pass "refused at preflight, site untouched"
    ;;
killed-after-commit)
    upgrade_job "$to" "upgrade-$to"
    for _ in $(seq 120); do
        kubectl -n "$ns" logs "job/upgrade-$to" 2>/dev/null | grep -q "^.* Committed $to as" && break
        sleep 2
    done
    kubectl -n "$ns" logs "job/upgrade-$to" >> "$log" 2>&1 || true
    kubectl -n "$ns" delete job "upgrade-$to" --wait=true >/dev/null
    say "killed the upgrader right after its commit"
    upgrade_job "$to" "upgrade-$to-rerun"
    [ "$(wait_job "upgrade-$to-rerun")" = succeeded ] || fail "re-run did not finish the upgrade"
    grep -q "finishing that upgrade" "$log" || fail "re-run did not recognise the interrupted upgrade"
    [ "$(running_version)" = "$to" ] || fail "runs $(running_version), want $to"
    probe_kept || fail "data lost"
    [ -z "$(maintenance_key)" ] || fail "maintenance page still on"
    [ "$(site_code)" = 200 ] || fail "site answers $(site_code)"
    pass "re-run finished the interrupted upgrade"
    ;;
failed-migration)
    upgrade_job "$to" "upgrade-$to"
    [ "$(wait_job "upgrade-$to")" = failed ] || fail "upgrade with a failing migration did not report failure"
    # The fixture changes the probe row and commits before it fails: the
    # migrate Job's log must show it got that far, or the gate proves only
    # a version rollback, not the snapshot restore.
    kubectl -n "$ns" logs "job/migrate-$to" 2>&1 | tee -a "$log" | grep -q "fails on purpose" || fail "the fixture migration did not reach its deliberate failure (data was never changed)"
    grep -q "was rolled back to $from" "$log" || fail "no rollback in the log"
    [ "$(running_version)" = "$from" ] || fail "runs $(running_version), want $from"
    probe_kept || fail "data not restored to before the upgrade"
    [ -z "$(maintenance_key)" ] || fail "maintenance page still on"
    [ "$(site_code)" = 200 ] || fail "site answers $(site_code)"
    pass "rolled back to $from with the data of before"
    ;;
killed-during-rollback)
    upgrade_job "$to" "upgrade-$to"
    for _ in $(seq 240); do
        kubectl -n "$ns" logs "job/upgrade-$to" 2>/dev/null | grep -q "Rolling back to $from" && break
        sleep 2
    done
    kubectl -n "$ns" logs "job/upgrade-$to" >> "$log" 2>&1 || true
    kubectl -n "$ns" logs "job/migrate-$to" 2>&1 | tee -a "$log" | grep -q "fails on purpose" || fail "the fixture migration did not reach its deliberate failure (data was never changed)"
    kubectl -n "$ns" delete job "upgrade-$to" --wait=true >/dev/null
    say "killed the upgrader as its rollback started"
    upgrade_job "$to" "upgrade-$to-rerun"
    [ "$(wait_job "upgrade-$to-rerun")" = failed ] || fail "re-run did not report the failed upgrade"
    grep -q "was rolled back to $from" "$log" || fail "re-run did not finish the rollback"
    [ "$(running_version)" = "$from" ] || fail "runs $(running_version), want $from"
    probe_kept || fail "data not restored to before the upgrade"
    [ -z "$(maintenance_key)" ] || fail "maintenance page still on"
    [ "$(site_code)" = 200 ] || fail "site answers $(site_code)"
    pass "re-run finished the interrupted rollback"
    ;;
*)
    fail "unknown scenario $scenario"
    ;;
esac
