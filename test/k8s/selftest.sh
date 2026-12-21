#!/usr/bin/env bash
# Offline selftest of test/k8s/run.sh: every scenario runs against a fake
# cluster (a kubectl and a curl on PATH) whose upgrader plays the steps the
# real one logs, so the harness's own logic is proven before a box is paid
# for. It proves what the harness decides, not what the cluster does: the
# gates on a box (gates.sh) prove that.
#
#   test/k8s/selftest.sh [RUN_SH] [SCENARIO...]
#
# RUN_SH defaults to test/k8s/run.sh beside this script. Each scenario must
# PASS, and a scenario that deletes the upgrader pod must delete it while
# the upgrader is parked at the scenario's fault point (park). The pod's log
# starts with every trigger line from an earlier scenario, as a pod that ran
# one before does: a harness that reads the pod's whole log deletes the pod
# at once, in the wrong step.
# SCENARIO+FAULT runs SCENARIO against an upgrader that breaks one of its
# rules (want_failure): run.sh must FAIL and name it.
# Logs: tmp/k8s-gate/selftest-*.log, state: tmp/k8s-selftest/.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../.." && pwd)
run=${1:-$here/run.sh}
[ $# -gt 0 ] && shift
scenarios=${*:-happy-upgrade missing-images unsigned-target killed-after-commit killed-during-binary-swap failed-migration killed-during-rollback drifted-role-password install-repairs-rollback failed-migration+services-early failed-migration+db-sigkill killed-during-binary-swap+sb-left drifted-role-password+install-no-sync drifted-role-password+upgrader-stays-activating install-repairs-rollback+install-no-repair happy-upgrade+settings-stale happy-upgrade+bundle-no-logs happy-upgrade+bundle-no-journal happy-upgrade+frame-same happy-upgrade+frame-stale happy-upgrade+frame-restart failed-migration+settings-kept killed-during-rollback+api-drops killed-during-rollback+follow-stops failed-migration+restore-between-reads workstation-rerun pod-setting-survives-upgrade happy-upgrade+caddy-stale happy-upgrade+sealed-stale workstation-rerun+rerun-from-workstation workstation-rerun+rerun-unapplied pod-setting-survives-upgrade+sealed-stale unreachable-5432 unreachable-5432+unnamed unreachable-5432+reached-blocked}
from=from0001 to=to000001
base=$root/tmp/k8s-selftest
mkdir -p "$base/bin"

# The fake kubectl. State in $FAKE_STATE: version (the db image tag), pod
# (the upgrader pod), pods/<pod>.log (lines "STAMP<TAB>text", STAMP the
# kubelet's, as logs --since-time filters on), pods/<pod>.deleted, serving,
# maint, marker, dumps, probe, snapshot, rows/<v>.{state,error,images},
# armed (the fault point's class) and release (its release file), kill (a
# one-shot kill's class), head and sb (the checkout's and ./sb's version),
# step (the upgrader's step) and deleted_at (the step a deletion hit).
cat > "$base/bin/kubectl" <<'FAKE'
#!/usr/bin/env bash
set -u
S=$FAKE_STATE
stamp() { date -u +%Y-%m-%dT%H:%M:%SZ; }
pod() { cat "$S/pod"; }
hms() { printf '%02d:%02d:%02d' $(($1 / 3600 % 24)) $(($1 % 3600 / 60)) $(($1 % 60)); }
log() { printf '%s\t%s\n' "$(stamp)" "$*" >> "$S/pods/$(pod).log"; }
row() { echo "$2" > "$S/rows/$1.state"; }
# next_pod: the deployment starts the next upgrader pod.
next_pod() {
    n=$(( $(ls "$S/pods" | grep -c '\.log$') + 1 ))
    echo "statbus-upgrader-$n" > "$S/pod"
    : > "$S/pods/statbus-upgrader-$n.log"
}
# step NAME: the upgrader is in step NAME for two seconds; fails when its
# pod was deleted meanwhile (the next pod then carries on).
step() {
    echo "$1" > "$S/step"
    sleep 2
    [ -e "$S/pods/$(pod).deleted" ] || return 0
    next_pod
    return 1
}
# seal: the upgrader seals the pod checkout's .env and .env.config
# ($S/pod-env, $S/pod-env-config) into the site repository's
# objects/project-files.sops.json, as Reseal does (skjn5m); the fake sops
# keeps it plain. FAKE_FAULT=sealed-stale: it never does (the pod before).
seal() {
    [ "${FAKE_FAULT:-}" != sealed-stale ] || return 0
    w=$S/site-work
    [ -d "$w/.git" ] || git clone -q "$S/site.git" "$w"
    mkdir -p "$w/objects"
    printf '{"data":{".env":"%s",".env.config":"%s"}}\n' "$(base64 < "$S/pod-env" | tr -d '\n')" "$(base64 < "$S/pod-env-config" | tr -d '\n')" > "$w/objects/project-files.sops.json"
    git -C "$w" add -A && git -C "$w" -c user.name=u -c user.email=u@x -c commit.gpgsign=false commit -q -m seal && git -C "$w" push -q origin HEAD:main
    git -C "$S/site.git" rev-parse main > "$S/applied"
}
# park CLASS: the fault point CLASS (inject.StallHere): when armed with
# its release file present, the upgrader says so and waits there; its pod
# deleted, the next pod carries on (fails). Unarmed, a plain step.
park() {
    [ "$(cat "$S/armed" 2>/dev/null)" = "$1" ] && [ -e "$S/release" ] || { step "at-$1"; return; }
    echo "parked-at-$1" > "$S/step"
    log "INJECT: stalling at \"$1\" until /home/statbus/k8s-gate-fault-release is removed"
    for _ in $(seq 600); do
        [ -e "$S/pods/$(pod).deleted" ] && break
        [ -e "$S/release" ] || return 0
        sleep 0.2
    done
    next_pod
    return 1
}
sim() {
    v=$1
    echo start > "$S/step"
    row "$v" in_progress
    echo "{\"to\":\"$v\"}" > "$S/marker"
    touch "$S/maint"; rm -f "$S/serving"
    cp "$S/probe" "$S/snapshot"
    log "Applied: switch app worker rest off"
    # The snapshot takes a while, as a real one does: a deletion triggered
    # by an earlier scenario's line lands here, before any fault point.
    step snapshot || true
    log "  Replacing ./sb with the $v binary (./sb.old kept for rollback) ... ok"
    # inject.KillHere, one-shot: the service exits 137 and the supervisor
    # restarts it; it rolls back from before the commit point.
    # FAKE_FAULT=sb-left: the rollback leaves the target's ./sb (2rex64).
    if [ "$(cat "$S/kill" 2>/dev/null)" = killed-by-system-during-binary-swap ]; then
        rm -f "$S/kill"
        echo "$v" > "$S/sb"
        log "statbus-upgrader[1]: Main process exited, code=exited, status=137/FAILURE"
        log "M Upgrade 1 ($v) was interrupted before it changed anything; rolling back to the previous version."
        [ "${FAKE_FAULT:-}" = sb-left ] || { cp "$S/head" "$S/sb"; log "  Restoring ./sb from ./sb.old ... ok"; }
        touch "$S/serving"
        rm -f "$S/maint" "$S/marker"; row "$v" rolled_back
        echo done > "$S/step"
        return
    fi
    park pod-deleted-after-binary-swap || log "Resuming the upgrade to $v from the marker"
    # The target's db starts with the target's settings: its Secret takes
    # the key the target adds (9ffe6m).
    cp "$S/settings" "$S/settings.source"
    echo "db K8S_GATE_SETTING=set-by-the-target" >> "$S/settings"
    case $FAKE_SCENARIO in failed-migration|killed-during-rollback|install-repairs-rollback)
        echo changed > "$S/probe"
        log "NOTICE: k8s gate fixture fails on purpose"
        log "M Rolling back to the previous version:"
        # The db switched off: SIGINT stops it at once; FAKE_FAULT=db-sigkill
        # plays the image without a stop signal (1qdkwf), 122 s and a crash
        # recovery at the next start.
        w=$(date -u +%s); a=$((w + 1)); [ "${FAKE_FAULT:-}" != db-sigkill ] || { a=$((w + 122)); touch "$S/db-crashed"; }
        log "$(hms $w) Waiting: switch app worker rest db off: db: 1 pod(s) still running"
        log "$(hms $a) Applied: switch app worker rest db off"
        # FAKE_FAULT=services-early: app and worker start before the data
        # is restored, which the harness must report.
        [ "${FAKE_FAULT:-}" != services-early ] || touch "$S/serving"
        log "Restoring database from statbus-upgrade-snapshots/pre-upgrade ..."
        if ! park pod-deleted-during-rollback-restore; then
            log "M Rolling back to the previous version:"
            log "Restoring database from statbus-upgrade-snapshots/pre-upgrade ..."
        fi
        step restoring || true
        # FAKE_FAULT=restore-between-reads: the restore and the source's
        # services start just as the harness asks which pods run (the pods
        # handler below): a harness that read the log before the pods sees
        # them running with no restore logged.
        if [ "${FAKE_FAULT:-}" = restore-between-reads ]; then
            touch "$S/restore-waits"
            for _ in $(seq 300); do [ -e "$S/pods-asked" ] && break; sleep 0.2; done
        fi
        cp "$S/snapshot" "$S/probe"
        log "Restoring database from statbus-upgrade-snapshots/pre-upgrade ... ok"
        log "  Regenerating source-version configuration with ./sb.old ... ok"
        # The source's settings written back (FAKE_FAULT=settings-kept: the
        # target's stay, the pod before 9ffe6m).
        [ "${FAKE_FAULT:-}" = settings-kept ] || cp "$S/settings.source" "$S/settings"
        touch "$S/serving"
        touch "$S/restore-done"
        log "  Starting services for the previous version ... ok"
        rm -f "$S/maint" "$S/marker"; row "$v" rolled_back
        echo done > "$S/step"
        return ;;
    esac
    echo "$v" > "$S/version"
    # The services recreated at the target take its settings
    # (FAKE_FAULT=settings-stale: they keep the source's, the pod before
    # 9ffe6m).
    if [ "${FAKE_FAULT:-}" != settings-stale ]; then
        sed -i.bak "s/^app PUBLIC_STATBUS_COMMIT_SHORT=.*/app PUBLIC_STATBUS_COMMIT_SHORT=$v/" "$S/settings"
        echo "app K8S_GATE_SETTING=set-by-the-target" >> "$S/settings"
    fi
    # The target's settings in the pod's checkout, sealed; its Caddyfile
    # served (FAKE_FAULT=caddy-stale: the proxy keeps the source's).
    echo "K8S_GATE_SETTING=set-by-the-target" >> "$S/pod-env"
    seal
    [ "${FAKE_FAULT:-}" = caddy-stale ] || touch "$S/caddy-target"
    touch "$S/serving" "$S/dumps"
    log "Scheduled backup written"
    rm -f "$S/maint" "$S/marker"; row "$v" completed
    # The last finishing step names <to>'s frame; a changed digest replaces
    # the upgrader pod (FAKE_FAULT=frame-stale: it stays on the old frame,
    # frame-restart: an unchanged one is replaced anyway).
    want=$(cat "$S/frame-of/$v")
    if [ "$want" != "$(cat "$S/frame")" ]; then
        [ "${FAKE_FAULT:-}" = frame-stale ] || { echo "$want" > "$S/frame"; next_pod; log "Supervisor started; starting the upgrader's unit"; }
    elif [ "${FAKE_FAULT:-}" = frame-restart ]; then
        next_pod; log "Supervisor started; starting the upgrader's unit"
    fi
    echo done > "$S/step"
}
[ "${1:-}" = __sim ] && { sim "$2"; exit 0; }
[ "${1:-}" = -n ] && shift 2
a="$*"
# FAKE_FAULT=api-drops: the tunnel to the API server is down for every
# seventh call, as when the laptop's connection drops: kubectl's own error,
# nothing reached the cluster.
if [ "${FAKE_FAULT:-}" = api-drops ]; then
    n=$(( $(cat "$S/calls" 2>/dev/null || echo 0) + 1 )); echo $n > "$S/calls"
    if [ $((n % 7)) -eq 0 ] && [ $n -le 21 ]; then
        # kubectl's two shapes: apply's per request, and its summary line.
        if [ $n -eq 7 ]; then
            echo 'error when creating "STDIN": Post "https://127.0.0.1:16443/api/v1/namespaces/statbus/configmaps?fieldManager=kubectl-client-side-apply": dial tcp 127.0.0.1:16443: connect: connection refused' >&2; exit 1
        fi
        echo "Unable to connect to the server: dial tcp 127.0.0.1:16443: connect: connection refused" >&2; exit 1
    fi
fi
case "$a" in
"get statefulset db "*) echo "ghcr.io/statbus/db:$(cat "$S/version")" ;;
# The GitOps tool's application: the revision it applied (the site
# repository's main when the fake upgrader last sealed).
"get application statbus -o jsonpath="*) echo "$(git -C "$S/site.git" rev-parse main | grep -xF "$(cat "$S/applied")") Synced" ;;
# The Secret's data (here plain), one "svc key=value" line per key, as
# run.sh's go-template prints it.
"get secret statbus-env-"*"{{index .data "*)
    s=${a#get secret statbus-env-}; s=${s%% *}; k=${a##*index .data \"}; k=${k%%\"*}
    sed -n "s/^$s $k=//p" "$S/settings" | tr -d '\n' | base64 ;;
"get secret statbus-env-"*) s=${a#get secret statbus-env-}; s=${s%% *}; grep "^$s " "$S/settings" | sort; true ;;
# The app pod's environment is its Secret's.
"exec deploy/app -- printenv "*) sed -n "s/^app ${!#}=//p" "$S/settings" | grep . ;;
# A get that finds nothing prints nothing and exits 0, as kubectl's does.
*"test -e ~/statbus/maintenance/active && echo active"*) [ ! -e "$S/maint" ] || echo active ;;
"get deploy "*readyReplicas*) [ ! -e "$S/serving" ] || echo 1 ;;
"get pods -l app.kubernetes.io/component=upgrader -o jsonpath="*) [ -e "$S/pods/$(pod).deleted" ] || echo "$(pod)-uid ghcr.io/statisticsnorway/statbus-upgrader@$(cat "$S/frame") true" ;;
"get pods -l app.kubernetes.io/component=upgrader "*) [ -e "$S/pods/$(pod).deleted" ] || echo "pod/$(pod)" ;;
"get pods -l app.kubernetes.io/component in (app,worker) "*)
    if [ -e "$S/restore-waits" ] && [ ! -e "$S/pods-asked" ]; then
        touch "$S/pods-asked"
        for _ in $(seq 50); do [ -e "$S/restore-done" ] && break; sleep 0.2; done
    fi
    [ ! -e "$S/serving" ] || printf 'pod/app-1\npod/worker-1\n' ;;
"rollout status deploy/statbus-upgrader "*)
    for _ in $(seq 50); do [ -e "$S/pods/$(pod).deleted" ] || exit 0; sleep 0.2; done; exit 1 ;;
"delete pod -l app.kubernetes.io/component=upgrader "*) touch "$S/pods/$(pod).deleted"; cat "$S/step" > "$S/deleted_at" ;;
"logs db-0"*)
    if [ -e "$S/db-crashed" ]; then echo "LOG:  database system was not properly shut down; automatic recovery in progress"
    else echo "LOG:  database system was shut down at 2026-12-17 00:00:00 GMT"; fi ;;
logs*)
    since=1970-01-01T00:00:00Z follow= p=
    for x in "$@"; do case "$x" in --since-time=*) since=${x#*=} ;; -f) follow=1 ;; pod/*) p=${x#pod/} ;; deploy/*) p=$(pod) ;; esac; done
    show() { awk -F '\t' -v t="$since" '$1 >= t { sub(/^[^\t]*\t/, ""); print }' "$S/pods/$p.log"; }
    # FAKE_FAULT=follow-stops: the stream ends at once, as a real one that
    # stopped mid-scenario (flux, 2026-12-16): later lines never arrive.
    if [ -z "$follow" ] || [ "${FAKE_FAULT:-}" = follow-stops ]; then show; exit 0; fi
    # Follows until the pod is deleted, as kubectl logs -f until the
    # container ends.
    n=0
    while :; do
        gone=; [ -e "$S/pods/$p.deleted" ] && gone=1
        show | tail -n +$((n + 1)) > "$S/follow.$p.$$"
        n=$((n + $(wc -l < "$S/follow.$p.$$")))
        cat "$S/follow.$p.$$"
        [ -n "$gone" ] && exit 0
        sleep 0.3
    done ;;
"exec db-0 -- psql "*)
    q=${!#}
    v=$(printf '%s' "$q" | sed -n "s/.*left(commit_sha, 8) = '\([^']*\)'.*/\1/p")
    case "$q" in
    *"insert into public.k8s_gate_probe values ('"*) printf '%s' "$q" | sed -n "s/.*values ('\(.*\)')$/\1/p" > "$S/probe" ;;
    "select v from public.k8s_gate_probe") cat "$S/probe" ;;
    "select count(*) || ' ' || max(version) from db.migration") echo "540 20261216183000" ;;
    "select state from public.upgrade"*) cat "$S/rows/$v.state" 2>/dev/null ;;
    "select coalesce(failure_code"*) cat "$S/rows/$v.error" 2>/dev/null ;;
    "select docker_images_status"*) cat "$S/rows/$v.images" 2>/dev/null ;;
    "select left(commit_sha, 8) from public.upgrade where state = 'scheduled'")
        for f in "$S"/rows/*.state; do [ -e "$f" ] && [ "$(cat "$f")" = scheduled ] && basename "$f" .state; done; true ;;
    "update public.upgrade set state = 'available'"*)
        for f in "$S"/rows/*.state; do [ -e "$f" ] && [ "$(cat "$f")" = scheduled ] && echo available > "$f"; done; true ;;
    "alter role authenticator password '"*) printf '%s' "$q" | sed -n "s/.*password '\(.*\)'$/\1/p" > "$S/authpw" ;;
    *) echo "fake kubectl: unknown SQL: $q" >&2; exit 2 ;;
    esac ;;
# authenticator's TCP login: succeeds with the password the database holds.
"exec db-0 -- env PGPASSWORD="*)
    pw=${a#exec db-0 -- env PGPASSWORD=}; pw=${pw%% *}
    [ "$pw" = "$(cat "$S/authpw")" ] && echo 1 || { echo 'psql: error: password authentication failed for user "authenticator"' >&2; exit 2; } ;;
# ./sb install stops the upgrader and repairs what the marker records (here
# the rollback it was parked in; FAKE_FAULT=install-no-repair: it does not),
# exiting 75 for a finished rollback, then repairs a drifted password as
# dbroles does (FAKE_FAULT=install-no-sync: it does not, the pod before
# 6jckre).
"exec deploy/statbus-upgrader -- sh -c cd ~/statbus && ./sb install")
    if [ -e "$S/marker" ]; then
        v=$(sed -n 's/.*"to":"\([^"]*\)".*/\1/p' "$S/marker")
        echo "Repairing upgrade 1 to $v (rolling_back) ..."
        kill "$(cat "$S/sim.pid")" 2>/dev/null || true
        echo stopped-by-install > "$S/step"
        [ "${FAKE_FAULT:-}" = install-no-repair ] && exit 1
        log "Restoring database from statbus-upgrade-snapshots/pre-upgrade ... ok"
        cp "$S/snapshot" "$S/probe"
        log "  Regenerating source-version configuration with ./sb.old ... ok"
        touch "$S/serving"
        rm -f "$S/maint" "$S/marker"; row "$v" rolled_back
        exit 75
    fi
    if [ "$(cat "$S/authpw")" != selftest-auth ] && [ "${FAKE_FAULT:-}" != install-no-sync ]; then
        echo selftest-auth > "$S/authpw"
        echo '  The database held older passwords for authenticator; they now match .env.credentials.'
    fi
    echo 3 > "$S/activating"
    echo 'Installed: the site runs this version and the upgrader is starting.' ;;
"exec deploy/statbus-upgrader -- date "*) stamp ;;
# A setting changed in the pod's checkout and ./sb install: the app takes
# it, and the upgrader seals it into the site repository.
'exec deploy/statbus-upgrader -- sh -c cd ~/statbus && sed -i "s/^PUBLIC_DEBUG=.*/PUBLIC_DEBUG=true/" .env.config && ./sb config generate && ./sb install')
    sed -i.bak 's/^PUBLIC_DEBUG=.*/PUBLIC_DEBUG=true/' "$S/pod-env-config"
    sed -i.bak 's/^app PUBLIC_DEBUG=.*/app PUBLIC_DEBUG=true/' "$S/settings"
    seal
    echo 3 > "$S/activating"
    echo 'Installed: the site runs this version and the upgrader is starting.' ;;
# sb support gather: the bundle's db section holds db-0's log lines
# (FAKE_FAULT=bundle-no-logs: the API refused them, the Role before pods/log)
# and its journal section the upgrader's last lines (FAKE_FAULT=
# bundle-no-journal: journalctl's, which the pod lacks).
"exec deploy/statbus-upgrader -- sh -c cd ~/statbus && ./sb support gather")
    { echo "=== kubectl -n statbus logs db (tail 200) ==="; echo
      if [ "${FAKE_FAULT:-}" = bundle-no-logs ]; then echo '(could not read the logs: GET /api/v1/namespaces/statbus/pods/db-0/log?tailLines=200: HTTP 403)'
      else "$0" logs db-0 -c db --tail=200; fi
      echo; echo "=== kubectl -n statbus logs rest (tail 200) ==="
      echo; echo "=== automatic update service logs (tail 200) ==="; echo
      if [ "${FAKE_FAULT:-}" = bundle-no-journal ]; then echo '(journal unavailable)'
      else "$0" -n statbus logs deploy/statbus-upgrader | tail -20; fi
      echo; echo "=== git log -20 ==="; } > "$S/bundle"
    echo "Support bundle written to /home/statbus/statbus/support-bundle-selftest.txt" ;;
"exec deploy/statbus-upgrader -- cat /home/statbus/statbus/support-bundle-selftest.txt") cat "$S/bundle" ;;
"exec deploy/statbus-upgrader -- cat "*) cat "$S/marker" 2>/dev/null ;;
# Dumps are on the backups volume at the checkout's dbdumps/ (a mount
# point), none on the snapshots volume.
"exec deploy/statbus-upgrader -- sh -c mountpoint -q "*) [ -e "$S/dumps" ] ;;
"exec deploy/statbus-upgrader -- sh -c find \"\$HOME\"/statbus-upgrade-snapshots "*) echo 0 ;;
# arm_kill: the drop-in names the one-shot kill's class; disarm removes it.
*"STATBUS_INJECT_KILL_AND_REMOVE_FILE="*) echo "${!#}" > "$S/kill" ;;
*"rm -f \"\$HOME/k8s-gate-kill-armed\""*) rm -f "$S/kill" ;;
"exec deploy/statbus-upgrader -- sh -c cd ~/statbus && git rev-parse --short=8 HEAD") cat "$S/head" ;;
"exec deploy/statbus-upgrader -- sh -c cd ~/statbus && ./sb --version") echo "sb version $(cat "$S/sb") (commit $(cat "$S/sb"))" ;;
# arm_fault: the drop-in names the class (the script's last argument); the
# release file is made.
*"STATBUS_INJECT_AT="*) echo "${!#}" > "$S/armed"; touch "$S/release" ;;
*"rm -f \"\$HOME/k8s-gate-fault-release\""*) rm -f "$S/release" "$S/armed" ;;
# The drop-in alone: the next upgrader runs without the fault point.
*"rm -f \"\$HOME/.config/statbus-upgrader/statbus-upgrader@.service.d/inject.conf\""*) rm -f "$S/armed" ;;
"exec deploy/statbus-upgrader -- sh -c cd ~/statbus && ./sb upgrader status"*)
    if [ -e "$S/pods/$(pod).deleted" ]; then echo 'State:   inactive'; exit 1; fi
    # After ./sb install the unit is activating for a few looks
    # (FAKE_FAULT=upgrader-stays-activating: it never becomes active).
    if [ -e "$S/activating" ]; then
        n=$(cat "$S/activating")
        if [ "$n" -gt 0 ] || [ "${FAKE_FAULT:-}" = upgrader-stays-activating ]; then
            echo $((n - 1)) > "$S/activating"; echo 'State:   activating (enabled: enabled)'; exit 1
        fi
        rm -f "$S/activating"
    fi
    echo 'State:   active' ;;
"exec deploy/statbus-upgrader -- sh -c cd ~/statbus && ./sb upgrade apply "*)
    v=${!#}; v=${v:0:8}
    case $FAKE_SCENARIO in
    unsigned-target) echo "Error: commit $v is not signed by a trusted signer (signature verification failed)"; exit 1 ;;
    missing-images)
        row "$v" scheduled; echo building > "$S/rows/$v.images"
        log "Upgrade to $v: images still building, looking again next cycle" ;;
    *)  row "$v" scheduled
        nohup "$0" __sim "$v" > "$S/sim.log" 2>&1 &
        echo $! > "$S/sim.pid" ;;
    esac
    echo "Scheduled $v" ;;
*) echo "fake kubectl: unknown: $a" >&2; exit 2 ;;
esac
FAKE
cat > "$base/bin/curl" <<'FAKE'
#!/usr/bin/env bash
# -D -: the response's headers, X-K8s-Gate when the proxy serves the
# target's Caddyfile.
case " $* " in *" -D - "*)
    printf 'HTTP/2 200\r\n'
    [ ! -e "$FAKE_STATE/caddy-target" ] || printf 'x-k8s-gate: set-by-the-target\r\n'
    exit 0 ;;
esac
if [ -e "$FAKE_STATE/serving" ] && [ ! -e "$FAKE_STATE/maint" ]; then printf 200; else printf 503; fi
FAKE
# The fake sops: the fake upgrader seals in plain text.
cat > "$base/bin/sops" <<'FAKE'
#!/usr/bin/env bash
cat
FAKE
# The workstation's install run again (run.sh workstation-rerun): it takes
# the site's files from the site repository and applies them
# (FAKE_FAULT=rerun-from-workstation: it seals and applies the
# workstation's older files, which lack the upgrade's setting).
cat > "$base/bin/workstation-install" <<'FAKE'
#!/usr/bin/env bash
S=$FAKE_STATE
# The install's last step reaches the site through its name (d48tfk):
# with 5432 blocked it names that step and fails (FAKE_FAULT=unnamed: it
# fails without naming it; reached-blocked: it reports reaching the site).
if [ "$FAKE_SCENARIO" = unreachable-5432 ]; then
    d=selftest.statbus.test
    if [ -f "$S/5432-blocked" ]; then
        case "${FAKE_FAULT:-}" in
        unnamed) exit 1 ;;
        reached-blocked) ;;
        *) echo "203.0.113.10 (the address the cluster gave Caddy) does not answer PostgreSQL over TLS on 5432 for $d: i/o timeout"; exit 1 ;;
        esac
    fi
    echo "The site answers through its name: https://$d and PostgreSQL over TLS on $d:5432 (203.0.113.10)."
    exit 0
fi
if [ "${FAKE_FAULT:-}" = rerun-from-workstation ]; then
    sed -i.bak '/K8S_GATE_SETTING/d' "$S/settings"
    exit 0
fi
if [ "${FAKE_FAULT:-}" = rerun-unapplied ]; then
    # A push the GitOps tool cannot apply (a values-site.yaml the chart
    # cannot read).
    w=$S/site-work; git -C "$w" pull -q; echo '<<<<<<< Updated upstream' >> "$w/values-site.yaml"
    git -C "$w" add -A && git -C "$w" -c user.name=u -c user.email=u@x -c commit.gpgsign=false commit -q -m rerun && git -C "$w" push -q origin HEAD:main
fi
echo "The site's settings: taken from the site repository (the upgrader pod's checkout)."
FAKE
# The fake docker: buildx imagetools inspect <registry>/statbus-upgrader:<v>
# prints the manifest of version v's frame, frame-of/<v>.
cat > "$base/bin/docker" <<'FAKE'
#!/usr/bin/env bash
ref=$4; v=${ref##*:}
[ "$1 $2 $3" = "buildx imagetools inspect" ] && [ -e "$FAKE_STATE/frame-of/$v" ] || { echo "fake docker: unknown: $*" >&2; exit 1; }
echo "{\"mediaType\":\"application/vnd.oci.image.index.v1+json\",\"digest\":\"$(cat "$FAKE_STATE/frame-of/$v")\"}"
FAKE
chmod +x "$base/bin/kubectl" "$base/bin/curl" "$base/bin/docker" "$base/bin/sops" "$base/bin/workstation-install"
mkdir -p "$base/site"
printf 'SITE_DOMAIN=selftest.statbus.test\nPOSTGRES_APP_DB=statbus_selftest\nPOSTGRES_AUTHENTICATOR_PASSWORD=selftest-auth\n' > "$base/site/.env"

# want_deleted_at SCENARIO: the step the scenario's deletion must hit.
want_deleted_at() {
    case $1 in
    killed-after-commit) echo parked-at-pod-deleted-after-binary-swap ;;
    killed-during-rollback) echo parked-at-pod-deleted-during-rollback-restore ;;
    *) echo "" ;;
    esac
}
# want_failure FAULT: what run.sh's FAIL line must say for FAULT; empty when
# run.sh must ride it out and PASS.
want_failure() {
    case $1 in
    services-early) echo "app/worker ran during the rollback" ;;
    db-sigkill) echo "db stop took 122s" ;;
    sb-left) echo "./sb is 'sb version $to" ;;
    install-no-sync) echo "./sb install did not report repairing authenticator's password" ;;
    upgrader-stays-activating) echo "the upgrader did not become active after ./sb install" ;;
    install-no-repair) echo "./sb install failed (exit 1)" ;;
    settings-stale) echo "the app runs without the setting" ;;
    bundle-no-logs) echo "the support bundle in the upgrader pod lacks the db's log lines" ;;
    bundle-no-journal) echo "the support bundle in the upgrader pod lacks the upgrader's journal" ;;
    frame-stale) echo "the upgrader pod runs 'statbus-upgrader-1-uid sha256:aaaa" ;;
    frame-restart) echo "the frame kept its digest sha256:aaaa" ;;
    frame-same) echo "" ;;
    settings-kept) echo "the services' settings after the rollback differ from before the upgrade in: db K8S_GATE_SETTING" ;;
    api-drops|follow-stops|restore-between-reads) echo "" ;;
    caddy-stale) echo "the site does not serve the Caddyfile" ;;
    sealed-stale) echo "the site repository's sealed" ;;
    rerun-from-workstation) echo "the workstation's install did not take the site's settings from the site repository" ;;
    rerun-unapplied) echo "the GitOps tool did not apply the site repository's main" ;;
    unnamed) echo "the workstation's install did not name 5432 as the missing step" ;;
    reached-blocked) echo "the workstation's install succeeded with 5432 not answering" ;;
    *) echo "selftest: unknown fault $1" >&2; exit 2 ;;
    esac
}

failed=0
for case_ in $scenarios; do
    # SCENARIO+FAULT: the fake upgrader breaks a rule the scenario judges,
    # and run.sh must FAIL saying so (want_failure).
    scenario=${case_%%+*} fault=
    [ "$case_" = "$scenario" ] || fault=${case_#*+}
    export FAKE_STATE=$base/state-$case_ FAKE_SCENARIO=$scenario FAKE_FAULT=$fault
    rm -rf "$FAKE_STATE"; mkdir -p "$FAKE_STATE/pods" "$FAKE_STATE/rows"
    echo "$from" > "$FAKE_STATE/version"
    echo "$from" > "$FAKE_STATE/head"
    echo "$from" > "$FAKE_STATE/sb"
    echo statbus-upgrader-1 > "$FAKE_STATE/pod"
    echo idle > "$FAKE_STATE/step"
    touch "$FAKE_STATE/serving"
    : > "$FAKE_STATE/probe"
    printf 'app PUBLIC_STATBUS_COMMIT_SHORT=%s\napp PUBLIC_DEBUG=false\ndb POSTGRES_ADMIN_USER=postgres\n' "$from" > "$FAKE_STATE/settings"
    # The pod's checkout and the site repository holding it sealed (plain,
    # for the fake sops), as the install left them; run.sh reads its own
    # local copy.
    printf 'COMMIT_SHORT=%s\n' "$from" > "$FAKE_STATE/pod-env"
    printf 'PUBLIC_DEBUG=false\n' > "$FAKE_STATE/pod-env-config"
    git init -q --bare -b main "$FAKE_STATE/site.git"
    git clone -q "$FAKE_STATE/site.git" "$FAKE_STATE/site-work" 2>/dev/null
    mkdir -p "$FAKE_STATE/site-work/objects"
    printf '{"data":{".env":"%s",".env.config":"%s"}}\n' "$(base64 < "$FAKE_STATE/pod-env" | tr -d '\n')" "$(base64 < "$FAKE_STATE/pod-env-config" | tr -d '\n')" > "$FAKE_STATE/site-work/objects/project-files.sops.json"
    git -C "$FAKE_STATE/site-work" add -A
    git -C "$FAKE_STATE/site-work" -c user.name=u -c user.email=u@x -c commit.gpgsign=false commit -q -m install
    git -C "$FAKE_STATE/site-work" push -q origin HEAD:main
    git -C "$FAKE_STATE/site.git" rev-parse main > "$FAKE_STATE/applied"
    git clone -q "$FAKE_STATE/site.git" "$FAKE_STATE/site-local"
    export STATBUS_K8S_SITE_REPO=$FAKE_STATE/site-local K8S_GATE_WORKSTATION_INSTALL=$base/bin/workstation-install
    export K8S_GATE_BLOCK_5432="touch $FAKE_STATE/5432-blocked" K8S_GATE_UNBLOCK_5432="rm $FAKE_STATE/5432-blocked"
    unset STATBUS_SITE_DEPLOY_KEY
    echo selftest-auth > "$FAKE_STATE/authpw"
    # The frames: <to>'s differs from <from>'s, except under frame-same and
    # frame-restart.
    mkdir -p "$FAKE_STATE/frame-of"
    printf 'sha256:%064d\n' 0 | tr 0 a > "$FAKE_STATE/frame-of/$from"
    case $fault in frame-same|frame-restart) cp "$FAKE_STATE/frame-of/$from" "$FAKE_STATE/frame-of/$to" ;;
    *) printf 'sha256:%064d\n' 0 | tr 0 b > "$FAKE_STATE/frame-of/$to" ;; esac
    cp "$FAKE_STATE/frame-of/$from" "$FAKE_STATE/frame"
    # An earlier scenario's lines in the same pod's log.
    old=2000-01-01T00:00:00Z
    for l in "  Replacing ./sb with the $to binary (./sb.old kept for rollback) ... ok" \
             "Restoring database from statbus-upgrade-snapshots/pre-upgrade ..." \
             'INJECT: stalling at "pod-deleted-after-binary-swap" until /home/statbus/k8s-gate-fault-release is removed' \
             'INJECT: stalling at "pod-deleted-during-rollback-restore" until /home/statbus/k8s-gate-fault-release is removed' \
             "M Rolling back to the previous version:" \
             "  Regenerating source-version configuration with ./sb.old ... ok" \
             "  Starting services for the previous version ... ok" \
             "NOTICE: k8s gate fixture fails on purpose" \
             "Upgrade to $to: images still building, looking again next cycle"; do
        printf '%s\t%s\n' "$old" "$l" >> "$FAKE_STATE/pods/statbus-upgrader-1.log"
    done
    out=$(PATH=$base/bin:$PATH K8S_GATE_UPGRADER_START_S=10 bash "$run" selftest "$base/site" "$scenario" "$from" "$to" 2>&1) && rc=0 || rc=$?
    want=$(want_deleted_at "$scenario")
    got=$(cat "$FAKE_STATE/deleted_at" 2>/dev/null || true)
    if [ -n "$fault" ] && [ -n "$(want_failure "$fault")" ]; then
        why=$(want_failure "$fault")
        if [ "$rc" -ne 0 ] && printf '%s' "$out" | grep FAIL | grep -qF -- "$why"; then
            echo "ok   $case_ (run.sh failed: $why)"
        else
            echo "FAIL $case_: run.sh exit $rc, want a failure '$why': $(printf '%s' "$out" | tail -1)"; failed=1
        fi
    elif [ "$rc" -ne 0 ]; then
        echo "FAIL $case_: run.sh exit $rc: $(printf '%s' "$out" | grep FAIL | tail -1)"; failed=1
    elif [ "$got" != "$want" ]; then
        echo "FAIL $case_: upgrader pod deleted in step '${got:-never}', want '${want:-never}'"; failed=1
    else
        echo "ok   $case_${want:+ (pod deleted in step $want)}"
    fi
done
exit $failed
