#!/bin/bash
# The box's exclusive claim, run on the box by ops/k8s-box.sh claim|unclaim
# (and locally by test/k8s/box-claim-test.sh with CLAIM_ROOT set).
#
#   box-claim.sh claim JOB     take the claim, or refuse naming its holder
#   box-claim.sh unclaim JOB   give it up (only JOB's own claim)
#
# Why: site-up, the gate scripts, and up/rebuild/down each change the box
# (its site, Argo CD's settings, the server itself). Two such jobs at once
# undo each other's work, so each one claims the box first and a second
# job is refused until the first gives it up. A claim is also a hold
# (/root/k8s-active/JOB), so reap leaves the box alone while it is claimed.
# The same job may claim again (a gate set's site-up runs under the set's
# claim). A claim older than 8 hours counts as left by a killed job and is
# taken over, as reap sweeps stale holds.
set -u
cmd=${1:?claim or unclaim}; job=${2:?job id}
root=${CLAIM_ROOT:-/root}
claim=$root/k8s-claim
mkdir -p "$root/k8s-active"
date +%s > "$root/last-k8s-activity"
case "$cmd" in
claim)
    if [ -d "$claim" ] && [ -n "$(find "$claim" -maxdepth 0 -mmin +480)" ]; then
        echo "box-claim: taking over the stale claim of $(cat "$claim/holder" 2>/dev/null)" >&2
        rm -f "$root/k8s-active/$(cat "$claim/holder" 2>/dev/null)"
        rm -rf "$claim"
    fi
    # mkdir is atomic: of two jobs claiming at once, one makes it.
    if mkdir "$claim" 2>/dev/null; then
        echo "$job" > "$claim/holder"
    else
        holder=$(cat "$claim/holder" 2>/dev/null)
        if [ "$holder" != "$job" ]; then
            echo "REFUSE: the box is claimed by job '$holder' since $(date -u -r "$claim" +%FT%TZ 2>/dev/null || stat -c %y "$claim"); wait for it to end, or after 8 hours it counts as stale" >&2
            exit 43
        fi
        touch "$claim"
    fi
    touch "$root/k8s-active/$job"
    ;;
unclaim)
    if [ "$(cat "$claim/holder" 2>/dev/null)" = "$job" ]; then
        rm -rf "$claim"
    fi
    rm -f "$root/k8s-active/$job"
    ;;
*) echo "box-claim: claim or unclaim, not '$cmd'" >&2; exit 2 ;;
esac
