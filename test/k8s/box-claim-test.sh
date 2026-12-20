#!/bin/bash
# ops/k8s/box-claim.sh, run locally (CLAIM_ROOT): one job at a time holds
# the box, the same job may claim again, another job is refused naming the
# holder until the claim is given up, and an 8-hour-old claim is taken over.
#
#   test/k8s/box-claim-test.sh
set -u
here=$(cd "$(dirname "$0")" && pwd)
claim=$here/../../ops/k8s/box-claim.sh
export CLAIM_ROOT; CLAIM_ROOT=$(mktemp -d)
trap 'rm -rf "$CLAIM_ROOT"' EXIT
fails=0
ok() { echo "ok   $1"; }
bad() { echo "FAIL $1"; fails=$((fails + 1)); }

# Two jobs claiming at once: exactly one holds the box.
for j in a b c d; do (bash "$claim" claim "job-$j" 2>/dev/null; echo $? > "$CLAIM_ROOT/rc-$j") & done; wait
won=$(grep -lx 0 "$CLAIM_ROOT"/rc-* | wc -l | tr -d ' ')
refused=$(grep -lx 43 "$CLAIM_ROOT"/rc-* | wc -l | tr -d ' ')
[ "$won" = 1 ] && [ "$refused" = 3 ] && ok "four jobs at once: one claims, three refused" || bad "four jobs at once: $won claimed, $refused refused"
holder=$(cat "$CLAIM_ROOT/k8s-claim/holder")
[ -f "$CLAIM_ROOT/k8s-active/$holder" ] && ok "the claim is a hold reap honours" || bad "no hold for $holder"

# The holder may claim again; another job is refused, naming the holder.
bash "$claim" claim "$holder" && ok "the holder claims again" || bad "the holder was refused"
msg=$(bash "$claim" claim other 2>&1); rc=$?
[ $rc = 43 ] && [[ "$msg" == *"'$holder'"* ]] && ok "another job refused naming $holder" || bad "another job: exit $rc, '$msg'"

# Only the holder's unclaim frees the box.
bash "$claim" unclaim other
[ "$(cat "$CLAIM_ROOT/k8s-claim/holder")" = "$holder" ] && ok "another job's unclaim leaves the claim" || bad "another job's unclaim freed the box"
bash "$claim" unclaim "$holder"
[ ! -e "$CLAIM_ROOT/k8s-claim" ] && [ ! -e "$CLAIM_ROOT/k8s-active/$holder" ] && ok "the holder's unclaim frees the box" || bad "the claim or hold remains"
bash "$claim" claim next && ok "the next job claims the freed box" || bad "the freed box refused"

# A claim older than 8 hours is taken over.
touch -t "$(date -v-9H +%Y%m%d%H%M 2>/dev/null || date -d '9 hours ago' +%Y%m%d%H%M)" "$CLAIM_ROOT/k8s-claim"
bash "$claim" claim later 2>/dev/null && [ "$(cat "$CLAIM_ROOT/k8s-claim/holder")" = later ] && [ ! -e "$CLAIM_ROOT/k8s-active/next" ] \
    && ok "a stale claim is taken over" || bad "a stale claim was not taken over"

[ $fails = 0 ] && echo "box-claim: all passed" || { echo "box-claim: $fails failed"; exit 1; }
