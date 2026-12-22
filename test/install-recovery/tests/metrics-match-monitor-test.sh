#!/bin/bash
# metrics-match-monitor-test.sh: assert_metrics_match_monitor (lib/assertions.sh,
# gz4hf7) passes on a /monitor and /metrics pair the upgrader wrote from one
# Reading, and fails when /metrics is not served (a proxy before 55e486e0f
# answers the maintenance page) or disagrees with /monitor.
# Offline: VM_EXEC answers curl from fixture files.
set -euo pipefail
TEST_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TMP_ROOT=$(mktemp -d "${TMPDIR:-/tmp}/metrics-match-monitor.XXXXXX")
trap 'rm -rf "$TMP_ROOT"' EXIT
# shellcheck source=../lib/assertions.sh
source "$TEST_DIR/../lib/assertions.sh"
sleep() { :; }

# The pair cli/internal/monitor WriteReading writes for one Reading
# (monitor.json and monitor.prom of prom_test.go's fixture reading).
cat > "$TMP_ROOT/monitor.json" <<'JSON'
{"status":"unknown","checked_at":"2026-12-21T12:00:00Z","version":"v2026.12.0","checks":[
 {"name":"services","status":"critical","detail":"4/5 running, down: worker"},
 {"name":"api","status":"ok","detail":"API ready"},
 {"name":"site","status":"ok","detail":"certificate 40 days left"},
 {"name":"disk","status":"warning","detail":"backups 85% full (3 GB free)"},
 {"name":"backups","status":"ok","detail":"newest backup 2h ago"},
 {"name":"upgrader","status":"unknown","detail":"not measured"},
 {"name":"worker","status":"critical","detail":"2 failed in the last hour, 1 stuck"}]}
JSON
cat > "$TMP_ROOT/monitor.prom" <<'PROM'
# HELP statbus_check_status Status of one health check: 0 ok, 1 warning, 2 critical, 3 unknown.
# TYPE statbus_check_status gauge
statbus_check_status{check="services"} 2
statbus_check_status{check="api"} 0
statbus_check_status{check="site"} 0
statbus_check_status{check="disk"} 1
statbus_check_status{check="backups"} 0
statbus_check_status{check="upgrader"} 3
statbus_check_status{check="worker"} 2
# TYPE statbus_status gauge
statbus_status 3
# TYPE statbus_upgrading gauge
statbus_upgrading 0
# TYPE statbus_reading_timestamp_seconds gauge
statbus_reading_timestamp_seconds 1797854400
# TYPE statbus_info gauge
statbus_info{version="v2026.12.0"} 1
# TYPE statbus_services_running gauge
statbus_services_running 4
# TYPE statbus_services_required gauge
statbus_services_required 5
# TYPE statbus_certificate_expiry_seconds gauge
statbus_certificate_expiry_seconds 3456000
# TYPE statbus_volume_used_ratio gauge
statbus_volume_used_ratio{volume="backups"} 0.85
statbus_volume_used_ratio{volume="db"} 0.5
# TYPE statbus_volume_free_bytes gauge
statbus_volume_free_bytes{volume="backups"} 3221225472
statbus_volume_free_bytes{volume="db"} 10737418240
# TYPE statbus_backup_age_seconds gauge
statbus_backup_age_seconds 7200
# TYPE statbus_worker_tasks_failed_last_hour gauge
statbus_worker_tasks_failed_last_hour 2
# TYPE statbus_worker_tasks_stuck gauge
statbus_worker_tasks_stuck 1
PROM

# VM_EXEC stands in for the box: /monitor from $MONITOR_FILE, /metrics from
# $METRICS_FILE answered with $METRICS_CODE and $METRICS_TYPE.
VM_EXEC() {
    local url="${*: -1}"
    case "$url" in
        */monitor) cat "$MONITOR_FILE" ;;
        */metrics) cat "$METRICS_FILE"; printf '\n%s %s' "$METRICS_CODE" "$METRICS_TYPE" ;;
        *) return 1 ;;
    esac
}

expect_pass() {
    local out
    out=$(assert_metrics_match_monitor "$1" 2>&1) || { echo "FAIL: $1 should pass: $out"; exit 1; }
    # 1 version + 1 overall + 7 checks + 2 services + 1 certificate + 1 volume
    # + 1 backup age + 2 worker = 16 series.
    grep -qF '; 16 series equal' <<<"$out" || { echo "FAIL: $1 compared another count: $out"; exit 1; }
    echo "ok: $1 passes ($out)"
}
expect_fail() { # <case> <difference the failure must name>
    local out
    if out=$(assert_metrics_match_monitor "$1" 2>&1); then echo "FAIL: $1 should fail: $out"; exit 1; fi
    grep -qF "$2" <<<"$out" || { echo "FAIL: $1 failed without naming '$2': $out"; exit 1; }
    echo "ok: $1 fails naming: $2"
}

MONITOR_FILE="$TMP_ROOT/monitor.json"
METRICS_FILE="$TMP_ROOT/monitor.prom" METRICS_CODE=200 METRICS_TYPE='text/plain; version=0.0.4; charset=utf-8'
expect_pass "the upgrader's pair"

# Before 55e486e0f the proxy had no /metrics route: in maintenance it answers
# the maintenance page.
echo '<html>StatBus is being upgraded</html>' > "$TMP_ROOT/page.html"
METRICS_FILE="$TMP_ROOT/page.html" METRICS_CODE=503 METRICS_TYPE='text/html; charset=utf-8'
expect_fail "no /metrics route" "HTTP 503 'text/html"

grep -v '^statbus_check_status{check="upgrader"}' "$TMP_ROOT/monitor.prom" \
    | awk '$1 == "statbus_volume_free_bytes{volume=\"backups\"}" { $2 = 4294967296 } { print }' > "$TMP_ROOT/wrong.prom"
METRICS_FILE="$TMP_ROOT/wrong.prom" METRICS_CODE=200 METRICS_TYPE='text/plain; charset=utf-8'
expect_fail "a missing check" "statbus_check_status{check=\"upgrader\"} is 'absent', /monitor says 3"
expect_fail "a wrong number" "statbus_volume_free_bytes{volume=\"backups\"} is '4294967296', /monitor says 3221225472"

# The box's own zone and milliseconds name the same instant.
jq '.checked_at = "2026-12-21T14:00:00.123+02:00"' "$TMP_ROOT/monitor.json" > "$TMP_ROOT/zoned.json"
awk '$1 == "statbus_reading_timestamp_seconds" { $2 = "1797854400.123" } { print }' "$TMP_ROOT/monitor.prom" > "$TMP_ROOT/zoned.prom"
MONITOR_FILE="$TMP_ROOT/zoned.json" METRICS_FILE="$TMP_ROOT/zoned.prom"
expect_pass "a reading in the box's zone, with milliseconds"

jq '.checked_at = "2026-12-21T12:01:00Z"' "$TMP_ROOT/monitor.json" > "$TMP_ROOT/later.json"
MONITOR_FILE="$TMP_ROOT/later.json" METRICS_FILE="$TMP_ROOT/monitor.prom"
expect_fail "a reading from another minute" "statbus_reading_timestamp_seconds is '1797854400', /monitor checked_at 2026-12-21T12:01:00Z"

echo "PASS: metrics-match-monitor-test"
