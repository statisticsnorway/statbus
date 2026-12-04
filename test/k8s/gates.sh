#!/bin/bash
# The test/k8s gates on one test box (c1b7dx): re-site <flavour> at FROM to a
# clean, serving state before each gate, run test/k8s/run.sh for it, judge
# the end state, and write one line per gate to tmp/k8s-gate/summary-<flavour>.txt.
#
#   test/k8s/gates.sh <flux|argo> FROM HAPPY FAILING NOIMG UNSIGNED RUNSHA
#
# FROM and the fixtures come from test/k8s/gate-fixtures.sh FROM. run.sh is a
# committed copy (RUNSHA). Run this script from a committed copy as well,
# placed beside run.sh so it finds the checkout, and never edit a script a run
# is executing: git show SHA:test/k8s/gates.sh > test/k8s/.gates-SHA.sh.
# GATES="a b" selects gates. Clean state (test box only): no marker in the
# upgrader pod, running all true in the site repo, no scheduled row.
{
set -u
root=$(cd "$(dirname "$0")/../.." && pwd); cd "$root"
fl=$1; FROM=$2; HAPPY=$3; FAILING=$4; NOIMG=$5; UNSIGNED=$6; RUNSHA=$7
# Beside run.sh: it resolves the checkout as ../.. of itself.
run=test/k8s/.run-calf-$fl-${RUNSHA:0:8}.sh; git show $RUNSHA:test/k8s/run.sh > $run
if [ $fl = flux ]; then set -a; . tmp/statbus-k8s-flux/env; set +a; site=tmp/k8s-prototype/site-flux-parrot; siteup="test/k8s/gate-site.sh flux"
else export STATBUS_CREDENTIALS_FILE=tmp/k8s-prototype/hcloud.env; set -a; eval "$(ops/k8s-box.sh argo env)" >/dev/null; set +a; site=tmp/k8s-prototype/site-argo; siteup="test/k8s/gate-site.sh argo"; fi
R=$site-repo
job=calf-gates-$fl-$$
release() { STATBUS_CREDENTIALS_FILE=tmp/k8s-prototype/hcloud.env ops/k8s-box.sh $fl release $job >/dev/null 2>&1 || true; }
hold() { STATBUS_CREDENTIALS_FILE=tmp/k8s-prototype/hcloud.env ops/k8s-box.sh $fl hold $job >/dev/null 2>&1 || echo "  hold $job on $fl failed" >> $sum; }
trap release EXIT
appdb=$(grep -E '^POSTGRES_APP_DB=' $site/.env | cut -d= -f2)
sum=tmp/k8s-gate/summary-$fl.txt; : > $sum
psqlc() { kubectl -n statbus exec db-0 -- psql -U postgres -d "$appdb" -Atc "$1"; }
# endstate: why the site is not in the clean, serving state a gate must leave ("" when it is).
endstate() {
  local why=""
  m=$(kubectl -n statbus exec deploy/statbus-upgrader -- cat /home/statbus/statbus/tmp/upgrade-in-progress.json 2>/dev/null | tr -d '\n' | cut -c1-200)
  [ -n "$m" ] && why="$why marker left: $m;"
  q=$(psqlc "select left(commit_sha, 8) from public.upgrade where state = 'scheduled'")
  [ -n "$q" ] && why="$why row scheduled: $q;"
  [ -n "$(psqlc "select 1 from public.upgrade where state = 'in_progress'")" ] && why="$why row in_progress: $(psqlc "select id||' '||left(commit_sha,8) from public.upgrade where state = 'in_progress'");"
  [ -n "$(psqlc "select 1 from pg_db_role_setting s join pg_database d on d.oid=s.setdatabase where d.datname=current_database() and s.setrole=0 and 'default_transaction_read_only=on'=any(s.setconfig)")" ] && why="$why database read-only;"
  kubectl -n statbus get cm statbus-maintenance -o go-template='{{range $k, $v := .data}}{{if eq $k "active"}}x{{end}}{{end}}' 2>/dev/null | grep -q x && why="$why maintenance on;"
  for s in app worker rest; do [ "$(kubectl -n statbus get deploy $s -o jsonpath='{.status.readyReplicas}')" = 1 ] || why="$why $s not serving;"; done
  [ -n "${K8S_GATE_AIRGAP:-}" ] && why="$why$(airgap)"
  echo "$why"
}
# K8S_GATE_AIRGAP=1 runs the gates at air-gap level 1 (wmjjy4): the node's
# own outbound HTTP(S) is blocked (ops/k8s/zot-up.sh firewall on) and every
# pod runs an image pulled through the site's registry mirror.
# airgap: why the site is not at level 1 ("" when it is).
airgap() {
  local why="" reg=${STATBUS_REGISTRY%%/*}
  [ "$(ssh -o BatchMode=yes root@$K8S_BOX_IP 'iptables -S OUTPUT' 2>/dev/null | grep -c 'dports 80,443.*REJECT')" -ge 1 ] || why=" node firewall off;"
  off=$(kubectl -n statbus get pods -o jsonpath='{range .items[*]}{.metadata.name}={.status.containerStatuses[0].imageID}{"\n"}{end}' | grep -v "=$reg/" | tr '\n' ' ')
  [ -n "$off" ] && why="$why images not from the mirror $reg: $off;"
  echo "$why"
}
if [ -n "${K8S_GATE_AIRGAP:-}" ]; then
  # The mirror first (Zot's own image still comes from the internet), then
  # the block; every re-site (gate-site.sh) keeps both, and the first install
  # of a fresh box happens behind them.
  if [ -z "${STATBUS_REGISTRY:-}" ]; then
    ops/k8s/zot-up.sh $fl >/dev/null 2>&1
    set -a; . tmp/statbus-k8s-$fl/env; set +a
  fi
  [ -n "${STATBUS_REGISTRY:-}" ] || { echo "air-gap level 1: REFUSED, no registry mirror on $fl (ops/k8s/zot-up.sh)" >> $sum; exit 1; }
  ops/k8s/zot-up.sh $fl firewall on >/dev/null 2>&1
  echo "air-gap level 1: node outbound 80/443 blocked, images only through ${STATBUS_REGISTRY%%/*}" >> $sum
fi
# clean <label>: put the site back to the clean state; every action is logged under <label>.
clean() {
  m=$(kubectl -n statbus exec deploy/statbus-upgrader -- cat /home/statbus/statbus/tmp/upgrade-in-progress.json 2>/dev/null | tr -d '\n' | cut -c1-200)
  [ -n "$m" ] && echo "  $1: cleared marker: $m" >> $sum
  kubectl -n statbus exec deploy/statbus-upgrader -- rm -f /home/statbus/statbus/tmp/upgrade-in-progress.json
  [ -n "$(psqlc "select 1 from public.upgrade where state = 'scheduled'")" ] && echo "  $1: unscheduled $(psqlc "select left(commit_sha, 8) from public.upgrade where state = 'scheduled'")" >> $sum
  psqlc "update public.upgrade set state = 'available', scheduled_at = null where state = 'scheduled'" >/dev/null
  kubectl -n statbus get cm statbus-maintenance -o go-template='{{range $k, $v := .data}}{{if eq $k "active"}}x{{end}}{{end}}' 2>/dev/null | grep -q x && { echo "  $1: removed the maintenance key" >> $sum; kubectl -n statbus patch cm statbus-maintenance --type merge -p '{"data":{"active":null}}' >/dev/null; }
  export GIT_SSH_COMMAND="ssh -i $STATBUS_SITE_DEPLOY_KEY -o IdentitiesOnly=yes -o UserKnownHostsFile=$STATBUS_SITE_KNOWN_HOSTS -o StrictHostKeyChecking=yes -o ControlMaster=no -o ControlPath=none"
  git -C $R fetch -q origin && git -C $R reset -q --hard origin/main
  if grep -qE '^  (app|worker|rest|db|proxy): false' $R/values-site.yaml; then
    echo "  $1: switched services on: $(grep -E '^  [a-z]+: false' $R/values-site.yaml | tr -d ' \n')" >> $sum
    sed -i.bak -E 's/^  (app|worker|rest|db|proxy): false/  \1: true/' $R/values-site.yaml && rm -f $R/values-site.yaml.bak
    git -C $R -c user.name=operator -c user.email=operator@statbus commit -qam "test box reset: all services on" && git -C $R push -q origin HEAD:main
  fi
  unset GIT_SSH_COMMAND
}
resite() {
  timeout 900 bash $siteup $FROM > tmp/k8s-gate/siteup-$fl-$1.log 2>&1 || { echo "  $1: site-up did not finish in 15m: $(tail -1 tmp/k8s-gate/siteup-$fl-$1.log)" >> $sum; return 1; }
  for i in $(seq 45); do v=$(kubectl -n statbus get sts db -o jsonpath='{.spec.template.spec.containers[0].image}')
    r=$(kubectl -n statbus get pods --no-headers | grep -v Completed | awk '$2!~/^1\/1/' | wc -l)
    a=$(for s in app worker rest; do kubectl -n statbus get deploy $s -o jsonpath='{.status.readyReplicas}'; echo; done | grep -c '^1$')
    case "$v" in *${FROM:0:8}) [ $r -eq 0 ] && [ $a -eq 3 ] && return 0;; esac; sleep 20; done
  echo "  $1: site-up not settled in 15m: db $v; not ready: $(kubectl -n statbus get pods --no-headers | grep -v Completed | awk '$2!~/^1\/1/{print $1" "$3" "$4}' | tr '\n' ';')" >> $sum; return 1; }
gate() { # scenario to
  case " ${GATES:-$1} " in *" $1 "*) ;; *) return;; esac
  hold
  resite $1 || { echo "$1: SITE NOT READY at ${FROM:0:8}" >> $sum; return; }
  bash $run $fl $site $1 ${FROM:0:8} ${2:0:8} > /dev/null 2>&1
  r=$(tail -1 tmp/k8s-gate/$fl-$1-${2:0:8}.log); e=$(endstate)
  [ -n "$e" ] && r="FAIL (end state:$e) [run.sh: $r]"
  echo "$1 ${FROM:0:8}->${2:0:8}: $r (log tmp/k8s-gate/$fl-$1-${2:0:8}.log)" >> $sum
  [ -n "$e" ] && clean "cleanup after failed $1"
}
# A run starts from the clean state; a reset needed here is logged as such.
hold
e=$(endstate)
if [ -n "$e" ]; then
  echo "initial state not clean:$e" >> $sum
  # An upgrade in flight is the service's to recover (marker or not): run the
  # upgrader of $FROM, wait for its recovery, then judge.
  # site-up's own wait for the site has no bound; a held upgrade never lets it settle.
  timeout 900 bash $siteup $FROM > tmp/k8s-gate/siteup-$fl-initial.log 2>&1 || echo "  initial reset: site-up did not finish in 15m (exit $?): $(tail -1 tmp/k8s-gate/siteup-$fl-initial.log)" >> $sum
  for i in $(seq 45); do [ -z "$(psqlc "select 1 from public.upgrade where state = 'in_progress'")" ] && break; sleep 20; done
  echo "  initial reset: service recovery outcome: $(psqlc "select string_agg(id||' '||left(commit_sha,8)||' '||state||coalesce(' '||left(error,120),''), '; ') from public.upgrade where id >= (select coalesce(max(id),0)-1 from public.upgrade)")" >> $sum
  e=$(endstate); [ -n "$e" ] && { echo "  initial reset: still not clean after service recovery:$e" >> $sum; clean "initial reset"; }
fi
# missing-images asserts the 'images still building' hold. The upgrader marks an
# imageless row 'failed' 20 min (manifestTimeout) after discovery, so the gate
# needs a no-images commit at most 15 min old that this site has no row for.
noimg_fresh() {
  age=$(( $(date +%s) - $(git log -1 --format=%ct $NOIMG) ))
  [ $age -le 900 ] || { echo "missing-images: REFUSED, fixture ${NOIMG:0:8} is $((age/60)) min old (make a fresh one, test/k8s/gate-fixtures.sh)" >> $sum; return 1; }
  seen=$(psqlc "select id||' discovered '||discovered_at from public.upgrade where commit_sha = '$NOIMG'")
  [ -z "$seen" ] || { echo "missing-images: REFUSED, the site already has a row for ${NOIMG:0:8} ($seen)" >> $sum; return 1; }
}
case " ${GATES:-missing-images} " in *" missing-images "*) noimg_fresh && gate missing-images $NOIMG;; esac
gate unsigned-target $UNSIGNED
gate happy-upgrade $HAPPY
gate killed-after-commit $HAPPY
gate failed-migration $FAILING
gate killed-during-rollback $FAILING
cat $sum
exit
}
