#!/usr/bin/env bash
# Runs ON the fleet host (ssh root@host bash -s -- SAFE_TAG [FINISHED_RUN_ID...]
# < fleet-busy.sh).
# Exit 0 = nothing belonging to a DIFFERENT candidate is live; exit 1 = busy.
# This is drain-to-zero narrowed to "do not start behind another candidate":
# the same candidate's smoke/faults/arcs are siblings, not something to wait for.
# Live = a marker younger than STALE_S whose writing run is not among the
# FINISHED_RUN_IDs, or a RUNNING guest whose name is not this candidate's
# fork/base. Markers are <safe-tag>.<run-id>-<job>-<pid>; the waiter, which has
# gh, passes the run ids it found completed (a cancelled job skips its marker
# removal, whejy4). Age is the fallback for a run gh could not answer about.
set -euo pipefail
safe=${1:?safe tag}
shift
finished=" $* "
act=${FLEET_ACTIVE_DIR:-/root/fleet-active}
stale=${LXD_STALE_S:-14400}
now=${FLEET_NOW:-$(date +%s)}
busy=0
if [ -d "$act" ]; then
    for f in "$act"/*; do
        [ -e "$f" ] || continue
        id=${f##*/}
        mt=$(stat -c %Y "$f" 2>/dev/null || stat -f %m "$f")
        [ $((now - mt)) -lt "$stale" ] || continue
        run=${id#*.}; run=${run%%-*}
        [[ "$finished" != *" $run "* ]] || continue
        # manual.* markers belong to hand-driven guests (guest.sh): each holds
        # an admission slot, so capacity bounds them, not this drain.
        # e2e.* markers belong to browser-spec guests (test/install-recovery/lxd/run-e2e.sh),
        # which also hold a slot and run beside every other job (w3ypj2).
        case "$id" in "$safe".*|manual.*|e2e.*) ;; *) echo "foreign marker: $id (run $run)"; busy=1 ;; esac
    done
fi
[ ! -e "${FLEET_HARDENING:-/root/fleet-hardening.active}" ] || { echo "hardening active"; busy=1; }
guests=$(eval "${LXC_LIST_CMD:-lxc list -c ns --format csv}")
while IFS=, read -r name state; do
    [ "$state" = RUNNING ] || continue
    [[ "$name" =~ ^(manual|e2e)- ]] && continue
    if [[ ! "$name" =~ ^(s2|s2-base|fleet-base)-${safe}(-|$) ]]; then echo "foreign guest: $name"; busy=1; fi
done <<< "$guests"
[ "$busy" -eq 0 ]
