#!/bin/bash
# ops/k8s/tunnel-ports.sh without a box: a leftover tunnel ssh of this box
# on its port is killed; another box's tunnel ssh on it is left alive and
# the port refused naming it (h1dzn7).
#
#   test/k8s/tunnel-ports-test.sh
set -u
here=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=../../ops/k8s/tunnel-ports.sh
. "$here/../../ops/k8s/tunnel-ports.sh"
work=$(mktemp -d); pids=()
trap 'kill "${pids[@]}" 2>/dev/null; rm -rf "$work"' EXIT
# A stand-in tunnel: a process named ssh listening on PORT, its command line
# naming a box's known_hosts as the real tunnel's does.
cp "$(command -v perl)" "$work/ssh"
listen() { # port known_hosts
    PATH=$work:$PATH ssh -MIO::Socket::INET -e 'my $s = IO::Socket::INET->new(LocalAddr=>"127.0.0.1",LocalPort=>$ARGV[0],Listen=>1,ReuseAddr=>1) or die; sleep 60' \
        "$1" -o "UserKnownHostsFile=$2" -o ControlMaster=no &
    pids+=($!)
    for _ in $(seq 50); do lsof -nP -t -iTCP:"$1" -sTCP:LISTEN >/dev/null 2>&1 && return; sleep 0.1; done
}
port=$((40000 + RANDOM % 20000))
fails=0
ok() { echo "ok   $1"; }
bad() { echo "FAIL $1"; fails=$((fails + 1)); }

listen $port /x/tmp/statbus-k8s-argo/known_hosts; other=$!
msg=$(free_box_ports /x/tmp/statbus-k8s-check6/known_hosts $port 2>&1); rc=$?
sleep 0.3
kill -0 $other 2>/dev/null && [ $rc = 1 ] && [[ "$msg" == *statbus-k8s-argo* ]] \
    && ok "another box's tunnel is left alive and the port refused naming it" || bad "another box's tunnel: exit $rc, alive $(kill -0 $other 2>/dev/null && echo yes || echo no), '$msg'"
kill $other 2>/dev/null; wait $other 2>/dev/null

listen $port /x/tmp/statbus-k8s-argo/known_hosts; own=$!
free_box_ports /x/tmp/statbus-k8s-argo/known_hosts $port; rc=$?
sleep 0.3
! kill -0 $own 2>/dev/null && [ $rc = 0 ] && ok "this box's leftover tunnel is freed" || bad "own leftover: exit $rc, still alive"

[ $fails = 0 ] && echo "tunnel-ports: all passed" || { echo "tunnel-ports: $fails failed"; exit 1; }
