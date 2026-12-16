# shellcheck shell=bash
# Sourced by the k8s gate scripts (run.sh, gates.sh, gate-site.sh): kubectl
# that waits out a dropped laptop-to-box tunnel. The scripts reach the
# cluster through ops/k8s-box.sh's ssh tunnel, which reconnects by itself
# after a network drop; a call made while it is down never reached the API
# server, so it is repeated, every 10 s for up to 10 min. Any other failure
# is the call's own answer and is returned as it is.
#
# Only kubectl's own "cannot reach the API server" lines are repeated, at
# the start of a line: the stderr of a command run by exec passes through
# too, and an exec that started may have run.
kubectl() {
    local err rc i
    err=$(mktemp "${TMPDIR:-/tmp}/kubectl-retry.XXXXXX")
    for i in $(seq 60); do
        rc=0
        command kubectl "$@" 2>"$err" || rc=$?
        if [ "$rc" -ne 0 ] && grep -qE '^Unable to connect to the server|^The connection to the server .* was refused' "$err"; then
            printf '%s kubectl: API server unreachable (try %s), again in 10 s: %s\n' "$(date -u +%T)" "$i" "$(head -1 "$err")" >&2
            sleep 10
            continue
        fi
        break
    done
    cat "$err" >&2
    rm -f "$err"
    return "$rc"
}
