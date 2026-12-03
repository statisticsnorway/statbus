# shellcheck shell=bash
# Shared by 0-recreate-same-sha and 0-recreate-upgrade (task mwrsva).
# run_recreate_upgrade VM SHA: schedules SHA with --recreate on the installed
# server and asserts the outcome a recreate upgrade is defined to reach: the
# row completed within RECREATE_BUDGET_S (default 900 s, the pulled images make
# it minutes), no image build in the upgrade log, rest serving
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
    VM_EXEC bash -c 'cd ~/statbus && f=$(ls -t tmp/upgrade-logs/*.log | head -1); echo "log: $f"; grep -E "Recreating database|Starting services|Health check" "$f" | head -20'
    builds=$(VM_EXEC bash -c 'cd ~/statbus && f=$(ls -t tmp/upgrade-logs/*.log | head -1); grep -cE "Compiling|exporting layers|\[\+\] Building" "$f" || true' | tr -d '\r ')
    [ "$builds" = 0 ] || { echo "✗ upgrade log has $builds image build lines" >&2; return 1; }
    code=$(VM_EXEC bash -c "curl -ks -o /dev/null -w '%{http_code}' --resolve statbus-test.local:443:127.0.0.1 https://statbus-test.local/rest/rpc/auth_status" | tr -d '\r') || true
    [ "$code" = 200 ] || { echo "✗ rest/rpc/auth_status answered HTTP $code" >&2; return 1; }
    echo "  auth_status HTTP 200"
    assert_health_passes "$vm"
}
