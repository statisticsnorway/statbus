# shellcheck shell=bash
# Shared by 0-recreate-same-sha and 0-recreate-upgrade (task mwrsva).
# run_recreate_upgrade VM SHA: schedules SHA with --recreate on the installed
# server and asserts the outcome a recreate upgrade is defined to reach: the
# row completed within RECREATE_BUDGET_S (default 900 s, the pulled images
# make it minutes; the row survives because the upgrade history is carried
# across the recreate), the upgrader active with its in-progress flag gone,
# no image build in the upgrade log, rest serving
# rpc/auth_status with 200, and a passing health check.
run_recreate_upgrade() {
    local vm=$1 sha=$2 budget=${RECREATE_BUDGET_S:-900} t0 state code builds
    VM_EXEC bash -c "cd ~/statbus && ./sb upgrade schedule $sha --recreate --operator mwrsva 2>&1 | tail -5"
    t0=$(date +%s)
    while :; do
        state=$(VM_EXEC bash -c "cd ~/statbus && ./sb psql -X -t -A -c \"SELECT state FROM public.upgrade WHERE commit_sha = '$sha'\"" 2>/dev/null | tr -d '\r') || state='?'
        [ "$state" = completed ] && break
        case "$state" in failed|rolled_back) echo "✗ recreate ended '$state'" >&2; return 1 ;; esac
        if [ $(( $(date +%s) - t0 )) -ge "$budget" ]; then echo "✗ row for $sha is '$state' after ${budget}s" >&2; return 1; fi
        sleep 5
    done
    echo "  recreate upgrade completed in $(( $(date +%s) - t0 ))s"
    local unit_state flag
    for _ in $(seq 1 12); do
        unit_state=$(VM_EXEC systemctl --user is-active statbus-upgrader@statbus.service 2>/dev/null | tr -d ' \r\n') || true
        flag=$(VM_EXEC bash -c 'test -e ~/statbus/tmp/upgrade-in-progress.json && echo present || echo gone' | tr -d '\r')
        [ "$unit_state" = active ] && [ "$flag" = gone ] && break
        sleep 5
    done
    [ "$unit_state" = active ] || { echo "✗ upgrader is '$unit_state' after the recreate, expected active" >&2; return 1; }
    [ "$flag" = gone ] || { echo "✗ tmp/upgrade-in-progress.json still present after the recreate" >&2; return 1; }
    echo "  upgrader active, in-progress flag gone"
    local logf
    logf=$(VM_EXEC bash -c 'ls -t ~/statbus/maintenance/logs/*.log ~/statbus/tmp/upgrade-logs/*.log 2>/dev/null | head -1' | tr -d '\r')
    echo "  upgrade log: $logf"
    VM_EXEC grep -E 'Copying out|Recreating database|Restoring the upgrade|Starting services|Health check' "$logf" || true
    builds=$(VM_EXEC grep -cE 'Compiling|exporting layers|\[\+\] Building' "$logf" | tr -d '\r ') || true
    [ "$builds" = 0 ] || { echo "✗ upgrade log has $builds image build lines" >&2; return 1; }
    code=$(VM_EXEC curl -ks -o /dev/null -w '%{http_code}' --resolve statbus-test.local:443:127.0.0.1 https://statbus-test.local/rest/rpc/auth_status | tr -d '\r') || true
    [ "$code" = 200 ] || { echo "✗ rest/rpc/auth_status answered HTTP $code" >&2; return 1; }
    echo "  auth_status HTTP 200"
    assert_health_passes "$vm"
}
