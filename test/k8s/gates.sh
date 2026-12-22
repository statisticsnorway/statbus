#!/bin/bash
# The test/k8s gates on one test box: before each gate, site <flavour> from
# nothing at FROM (test/k8s/gate-site.sh, a fresh statbus-upgrader host pod
# and fresh volumes), run test/k8s/run.sh for it, judge the end state, and
# write one line per gate to tmp/k8s-gate/summary-<flavour>.txt.
#
#   test/k8s/gates.sh <flux|argo> FROM HAPPY FRAME FAILING NOIMG UNSIGNED RUNSHA
#
# FROM and the fixtures come from test/k8s/gate-fixtures.sh FROM. run.sh is a
# committed copy (RUNSHA). Run this script from a committed copy as well,
# placed beside run.sh so it finds the checkout, and never edit a script a run
# is executing: git show SHA:test/k8s/gates.sh > test/k8s/.gates-SHA.sh.
# GATES="a b" selects gates. K8S_GATE_AIRGAP=1 runs them at air-gap level 1.
# The first failing gate stops the run, leaving its site and the box's claim
# in place for diagnosis by hand.
{
set -u
root=$(cd "$(dirname "$0")/../.." && pwd); cd "$root" || exit
# kubectl that rides out a dropped tunnel (test/k8s/bin/kubectl), for
# this script and the scripts and sb it runs.
export PATH=$root/test/k8s/bin:$PATH
fl=$1; FROM=$2; HAPPY=$3; FRAME=$4; FAILING=$5; NOIMG=$6; UNSIGNED=$7; RUNSHA=$8
# Every gate site is made through sb k8s cluster-setup and the cluster
# team's ConfigMap statbus-cluster (ops/k8s/site-up.sh): FROM must define
# it (ClusterInfo in cli/internal/k8s/clustersetup.go), or it is refused
# before the first gate. The check reads FROM's tree, not a commit's
# ancestry, so a rebase that rewrites the commit that brought it still
# finds it.
if ! git grep -q 'ClusterInfo = "statbus-cluster"' "$FROM" -- cli/internal/k8s/clustersetup.go 2>/dev/null; then
    echo "gates: FROM $FROM has no cluster-setup ConfigMap statbus-cluster (ClusterInfo in cli/internal/k8s/clustersetup.go); use a FROM that has it" >&2
    exit 2
fi
# Beside run.sh: it resolves the checkout as ../.. of itself.
run=test/k8s/.run-gates-$fl-${RUNSHA:0:8}.sh; git show "$RUNSHA":test/k8s/run.sh > $run
# The box's environment, K8S_BOX_IP included (run.sh reaches the site by it).
export STATBUS_CREDENTIALS_FILE=tmp/k8s-prototype/hcloud.env
set -a; eval "$(ops/k8s-box.sh "$fl" env)" >/dev/null; set +a
if [ "$fl" = flux ]; then site=tmp/k8s-prototype/site-flux-parrot; else site=tmp/k8s-prototype/site-argo; fi
siteup="test/k8s/gate-site.sh $fl"
job=gates-$fl-$$
# The set changes the box from its first site-up to its last gate: it
# claims the box for the whole run (ops/k8s-box.sh claim; its site-ups claim
# under K8S_BOX_CLAIM), and another job's claim stops it before it starts.
export K8S_BOX_CLAIM=$job
release() { STATBUS_CREDENTIALS_FILE=tmp/k8s-prototype/hcloud.env ops/k8s-box.sh "$fl" unclaim $job >/dev/null 2>&1 || true; }
reclaim() { STATBUS_CREDENTIALS_FILE=tmp/k8s-prototype/hcloud.env ops/k8s-box.sh "$fl" claim $job >/dev/null 2>&1 || echo "  claim $job on $fl failed" >> "$sum"; }
mkdir -p tmp/k8s-gate
sum=tmp/k8s-gate/summary-$fl.txt; : > "$sum"
claim_err=$(STATBUS_CREDENTIALS_FILE=tmp/k8s-prototype/hcloud.env ops/k8s-box.sh "$fl" claim $job 2>&1) || { echo "NOT STARTED: $claim_err" >> "$sum"; cat "$sum"; exit 43; }
trap release EXIT
psqlc() { kubectl -n statbus exec db-0 -- psql -U postgres -d "$(grep -E '^POSTGRES_APP_DB=' $site/.env | cut -d= -f2)" -Atc "$1"; }
# endstate: why the site is not in the clean, serving state a gate must leave ("" when it is).
endstate() {
  local why="" m q
  m=$(kubectl -n statbus exec deploy/statbus-upgrader -- cat /home/statbus/statbus/tmp/upgrade-in-progress.json 2>/dev/null | tr -d '\n' | cut -c1-200)
  [ -n "$m" ] && why="$why marker left: $m;"
  kubectl -n statbus exec deploy/statbus-upgrader -- sh -c 'cd ~/statbus && ./sb upgrader status' >/dev/null 2>&1 \
    || why="$why upgrader unit not active: $(kubectl -n statbus exec deploy/statbus-upgrader -- sh -c 'cd ~/statbus && ./sb upgrader status' 2>&1 | head -2 | tr '\n' ' ');"
  q=$(psqlc "select left(commit_sha, 8) from public.upgrade where state = 'scheduled'")
  [ -n "$q" ] && why="$why row scheduled: $q;"
  [ -n "$(psqlc "select 1 from public.upgrade where state = 'in_progress'")" ] && why="$why row in_progress: $(psqlc "select id||' '||left(commit_sha,8) from public.upgrade where state = 'in_progress'");"
  [ -n "$(psqlc "select 1 from pg_db_role_setting s join pg_database d on d.oid=s.setdatabase where d.datname=current_database() and s.setrole=0 and 'default_transaction_read_only=on'=any(s.setconfig)")" ] && why="$why database read-only;"
  kubectl -n statbus exec deploy/statbus-upgrader -- sh -c 'test -e ~/statbus/maintenance/active' 2>/dev/null && why="$why maintenance on;"
  for s in app worker rest; do [ "$(kubectl -n statbus get deploy $s -o jsonpath='{.status.readyReplicas}')" = 1 ] || why="$why $s not serving;"; done
  [ -n "${K8S_GATE_AIRGAP:-}" ] && why="$why$(airgap)"
  echo "$why"
}
# K8S_GATE_AIRGAP=1 runs the gates at air-gap level 1 (wmjjy4): the node's
# own outbound HTTP(S) is blocked (gate-site.sh turns ops/k8s/zot-up.sh's
# firewall on before each install) and every pod runs an image pulled
# through the site's registry mirror.
# airgap: why the site is not at level 1 ("" when it is).
airgap() {
  local why="" reg=${STATBUS_REGISTRY%%/*} off
  [ "$(ssh -o BatchMode=yes -o UserKnownHostsFile="$K8S_BOX_KNOWN_HOSTS" root@"$K8S_BOX_IP" 'iptables -S OUTPUT' 2>/dev/null | grep -c 'dports 80,443.*REJECT')" -ge 1 ] || why=" node firewall off;"
  off=$(kubectl -n statbus get pods -o jsonpath='{range .items[*]}{.metadata.name}={.status.containerStatuses[0].imageID}{"\n"}{end}' | grep -v "=$reg/" | tr '\n' ' ')
  [ -n "$off" ] && why="$why images not from the mirror $reg: $off;"
  echo "$why"
}
gate() { # scenario to
  case " ${GATES:-$1} " in *" $1 "*) ;; *) return;; esac
  reclaim
  timeout 1200 bash $siteup "$FROM" > "tmp/k8s-gate/siteup-$fl-$1.log" 2>&1 || { r="SITE NOT READY at ${FROM:0:8}: $(tail -1 "tmp/k8s-gate/siteup-$fl-$1.log") (log tmp/k8s-gate/siteup-$fl-$1.log)"; echo "$1: $r" >> "$sum"; trap - EXIT; echo "STOPPED at $1 (site-up): box $fl held as $job" >> "$sum"; cat "$sum"; exit 1; }
  # gate-site.sh read the mirror into its own environment; the judge needs it too.
  # shellcheck source=/dev/null
  [ -z "${K8S_GATE_AIRGAP:-}" ] || { set -a; . tmp/statbus-k8s-$fl/env; set +a; }
  bash $run "$fl" $site "$1" "${FROM:0:8}" "${2:0:8}" > /dev/null 2>&1
  local r e
  r=$(tail -1 "tmp/k8s-gate/$fl-$1-${2:0:8}.log"); e=$(endstate)
  [ -n "$e" ] && r="FAIL (end state:$e) [run.sh: $r]"
  echo "$1 ${FROM:0:8}->${2:0:8}: $r (log tmp/k8s-gate/$fl-$1-${2:0:8}.log)" >> "$sum"
  # The first failure stops the run with the site as the failure left it
  # and the box still held: the next gate would re-site from nothing and
  # destroy the evidence. Diagnose and drive it on by hand from there.
  # run.sh's last line is "HH:MM:SS PASS: ..." for a pass.
  if [ -n "$e" ] || case "$r" in *" PASS: "*) false ;; *) true ;; esac; then
     trap - EXIT
     echo "STOPPED at $1: the site is left as it failed, box $fl held as $job (release: ops/k8s-box.sh $fl unclaim $job)" >> "$sum"
     cat "$sum"; exit 1
  fi
}
[ -z "${K8S_GATE_AIRGAP:-}" ] || echo "air-gap level 1: node outbound 80/443 blocked, images only through the box's registry mirror" >> "$sum"
# missing-images asserts the 'images still building' hold. The upgrader marks an
# imageless row 'failed' 20 min (manifestTimeout) after discovery, so the gate
# needs a no-images commit at most 15 min old; it runs first. Each gate's
# site is new, so it has no row for the commit yet.
noimg_fresh() {
  local age=$(( $(date +%s) - $(git log -1 --format=%ct "$NOIMG") ))
  [ $age -le 900 ] || { echo "missing-images: REFUSED, fixture ${NOIMG:0:8} is $((age/60)) min old (make a fresh one, test/k8s/gate-fixtures.sh)" >> "$sum"; return 1; }
}
case " ${GATES:-missing-images} " in *" missing-images "*) noimg_fresh && gate missing-images "$NOIMG";; esac
gate unsigned-target "$UNSIGNED"
gate happy-upgrade "$HAPPY"
# FRAME's statbus-upgrader differs from FROM's: the upgrader pod moves to it
# (HAPPY's is FROM's, built the same day: the pod stays).
gate happy-upgrade "$FRAME"
# The site's settings have one home, the upgrader pod's checkout (skjn5m):
# the workstation's install run again keeps what an upgrade set, and a
# setting changed in the pod survives the next upgrade.
gate workstation-rerun "$HAPPY"
gate pod-setting-survives-upgrade "$HAPPY"
gate killed-after-commit "$HAPPY"
gate killed-during-binary-swap "$HAPPY"
gate failed-migration "$FAILING"
gate killed-during-rollback "$FAILING"
gate install-repairs-rollback "$FAILING"
# No upgrade: the site's own version repairs a drifted role password.
gate drifted-role-password "$FROM"
# No upgrade: the install names the box's 5432 not answering (d48tfk).
gate unreachable-5432 "$FROM"
# No upgrade: db, rest and PostgREST's admin port answer only the pods that
# use them (jyyebx).
gate network-policy "$FROM"
# No upgrade: /metrics carries /monitor's reading, also in maintenance (gz4hf7).
gate metrics "$FROM"
cat "$sum"
exit
}
