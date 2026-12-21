#!/usr/bin/env bash
# A tunnel refresh never cuts the Kubernetes API under a kubectl in flight
# (h1dzn7). On an Argo box the tunnel has two parts, the API and the Argo UI
# port-forward, each its own ssh in its own tmux window (ops/k8s-box.sh
# tunnel_up). The UI port-forward drops on its own; the next ops/k8s-box.sh
# command restarts that part alone. Before the split, that refresh killed the
# whole tunnel and kubectl got "connection refused" (tmp/h1dzn7-tunnel-red.log).
#
# Needs a running box of the Argo stack you hold:
#   test/k8s/tunnel-refresh-test.sh manual
set -uo pipefail
cd "$(dirname "$0")/../.."
flavour=${1:?flavour: argo or manual (stack argo)}
box=ops/k8s-box.sh
set -a; eval "$($box "$flavour" env)" >/dev/null; set +a
known_hosts=tmp/statbus-k8s-$flavour/known_hosts
ip=$($box "$flavour" status | sed -n 's/^Box: .*, \([0-9.]*\) (.*/\1/p')
[ -n "$ip" ] || { echo "no $flavour box address"; exit 1; }
api_pid() { tmux list-panes -t "=statbus-k8s-$flavour-tunnel:api" -F '#{pane_pid}' | xargs -I{} pgrep -P {} -x ssh; }
before=$(api_pid)
errs=$(mktemp)
( end=$((SECONDS + 20)) n=0 f=0
  while [ $SECONDS -lt $end ]; do
      n=$((n + 1)); kubectl get --raw /readyz >/dev/null 2>>"$errs" || f=$((f + 1)); sleep 0.2
  done
  echo "$n $f" ) > "$errs.count" &
loop=$!
sleep 3
ssh -o UserKnownHostsFile="$known_hosts" -o BatchMode=yes "root@$ip" 'kill $(cat /run/statbus-argocd-port-forward.pid)'
sleep 2
$box "$flavour" env >/dev/null
wait $loop
read -r n f < "$errs.count"
after=$(api_pid)
fail=0
if [ "$f" = 0 ]; then echo "ok   $n kubectl calls through the refresh, none failed"
else echo "FAIL $f of $n kubectl calls failed: $(sort -u "$errs" | head -2)"; fail=1; fi
if [ -n "$before" ] && [ "$before" = "$after" ]; then echo "ok   the API part kept its ssh ($before)"
else echo "FAIL the API part's ssh changed: '$before' -> '$after'"; fail=1; fi
if $box "$flavour" tunnel status >/dev/null; then echo "ok   both parts answer after the refresh"
else echo "FAIL the tunnel does not answer after the refresh"; fail=1; fi
rm -f "$errs" "$errs.count"
[ $fail = 0 ] && echo "tunnel-refresh: all passed"
exit $fail
