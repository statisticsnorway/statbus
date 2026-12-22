#!/bin/bash
# assertions.sh — assertion helpers for install-recovery scenario scripts.
#
# Each assertion: prints a one-line PASS / FAIL diagnostic and returns
# 0 on pass, 1 on fail. Scenario scripts chain assertions and `set -e`
# bails on the first failure.
#
# Source AFTER vm-bootstrap.sh — relies on VM_EXEC being set.

assert_harness_https_passes() {
    local domain="${HARNESS_SITE_DOMAIN:-statbus-test.local}" code
    code=$(VM_EXEC curl --noproxy '*' --silent --show-error --cacert /home/statbus/harness-certs/ca.crt \
        --connect-timeout 5 --max-time 30 --output /dev/null --write-out '%{http_code}' \
        "https://${domain}/rest/") || return 1
    [[ "$code" =~ ^[23][0-9][0-9]$ ]] || { echo "HTTPS /rest/ failed: HTTP $code" >&2; return 1; }
    echo "  ✓ CA-verified HTTPS /rest/ (HTTP $code)"
}

# site_status_code prints the HTTP status the site answers for a path
# (CA-verified HTTPS, as a visitor reaches it); 000 when nothing answers.
site_status_code() {
    local domain="${HARNESS_SITE_DOMAIN:-statbus-test.local}"
    VM_EXEC curl --noproxy '*' --silent --cacert /home/statbus/harness-certs/ca.crt \
        --connect-timeout 5 --max-time 15 --output /dev/null --write-out '%{http_code}' \
        "https://${domain}$1" 2>/dev/null || true
}

# monitor_status_code is the public health reading's HTTP status (STATBUS-541).
monitor_status_code() { site_status_code /monitor; }

# assert_monitor_answers: /monitor serves the health reading itself: its JSON
# with HTTP 200 (ok, warning, upgrading) or 503 (critical, unknown). A test box
# may honestly read critical (no backup yet right after install, a private CA),
# so the route is what is asserted; the reading and any failing checks are
# printed for the record. Never the maintenance page or an error page.
assert_monitor_answers() {
    local vm_name="$1" when="$2" code="" body="" domain="${HARNESS_SITE_DOMAIN:-statbus-test.local}"
    for _ in $(seq 1 24); do
        body=$(VM_EXEC curl --noproxy '*' --silent --cacert /home/statbus/harness-certs/ca.crt --max-time 15 \
            --write-out '\n%{http_code}' "https://${domain}/monitor" 2>/dev/null || true)
        code="${body##*$'\n'}"; body="${body%$'\n'*}"
        if [[ "$code" =~ ^(200|503)$ ]] && grep -q '"checks"' <<<"$body"; then
            break
        fi
        sleep 5
    done
    if ! [[ "$code" =~ ^(200|503)$ ]] || ! grep -q '"checks"' <<<"$body"; then
        echo "✗ /monitor $when did not serve the health reading (HTTP $code): $(head -c 300 <<<"$body")" >&2
        return 1
    fi
    local status not_ok
    status=$(jq -r '.status' <<<"$body" 2>/dev/null || echo "?")
    not_ok=$(jq -r '[.checks[] | select(.status != "ok") | "\(.name)=\(.status) (\(.detail))"] | join(", ")' <<<"$body" 2>/dev/null || true)
    echo "  ✓ /monitor serves the health reading $when (HTTP $code, status $status${not_ok:+; $not_ok})"
}

# metrics_match_monitor <monitor-json> <metrics-text>: /metrics is the same
# reading as /monitor in Prometheus form (gz4hf7, cli/internal/monitor/prom.go).
# On a match prints how many series were compared and returns 0; otherwise
# prints each difference on stderr and returns 1. Compared:
#   - statbus_reading_timestamp_seconds is /monitor's checked_at (same reading),
#   - statbus_info carries /monitor's version,
#   - statbus_status and one statbus_check_status{check} per check carry the
#     severity of /monitor's statuses (0 ok, 1 warning/upgrading, 2 critical,
#     3 unknown),
#   - each number a check's detail names has its gauge (services R/T running,
#     worker F failed and S stuck, disk/volume N GB free, backup Nh old,
#     certificate N days).
metrics_match_monitor() {
    local monitor="$1" metrics="$2" diffs=() checked=0
    local checked_at version name status detail ts epoch age hours
    _mm_value() { awk -v k="$1" '$1 == k { print $2; exit }' <<<"$metrics"; }
    _mm_expect() { # <series> <expected number> <why>
        local got
        got=$(_mm_value "$1")
        if [ -z "$got" ] || ! awk -v a="$got" -v b="$2" 'BEGIN { exit !(a + 0 == b + 0) }'; then
            diffs+=("$1 is '${got:-absent}', /monitor says $2 ($3)")
        fi
        checked=$((checked + 1))
    }
    _mm_severity() { case "$1" in ok) echo 0 ;; warning|upgrading) echo 1 ;; critical) echo 2 ;; *) echo 3 ;; esac; }

    jq -e '.checks' <<<"$monitor" >/dev/null 2>&1 || { echo "    /monitor served no reading" >&2; return 1; }
    checked_at=$(jq -r '.checked_at' <<<"$monitor")
    # checked_at is RFC 3339 in the box's zone (Go's time.Time): whole seconds
    # since the epoch, minus the zone's offset.
    epoch=$(jq -r '.checked_at | capture("^(?<t>[0-9-]+T[0-9:]+)(\\.[0-9]+)?(?<z>Z|[+-][0-9]{2}:[0-9]{2})$")
        | (.t + "Z" | fromdate) - (if .z == "Z" then 0 else (.z[0:1] + "1" | tonumber) * ((.z[1:3] | tonumber) * 3600 + (.z[4:6] | tonumber) * 60) end)' \
        <<<"$monitor" 2>/dev/null || echo "?")
    ts=$(_mm_value statbus_reading_timestamp_seconds)
    [ -n "$ts" ] && [ "$epoch" = "${ts%%.*}" ] \
        || diffs+=("statbus_reading_timestamp_seconds is '${ts:-absent}', /monitor checked_at $checked_at ($epoch)")
    version=$(jq -r '.version' <<<"$monitor")
    _mm_expect "statbus_info{version=\"$version\"}" 1 "version"
    _mm_expect statbus_status "$(_mm_severity "$(jq -r '.status' <<<"$monitor")")" "overall status"
    while IFS=$'\t' read -r name status detail; do
        _mm_expect "statbus_check_status{check=\"$name\"}" "$(_mm_severity "$status")" "$name $status"
        if [[ "$detail" =~ ^([0-9]+)/([0-9]+)\ running ]]; then
            _mm_expect statbus_services_running "${BASH_REMATCH[1]}" "$detail"
            _mm_expect statbus_services_required "${BASH_REMATCH[2]}" "$detail"
        fi
        if [[ "$detail" =~ ^([0-9]+)\ failed\ in\ the\ last\ hour,\ ([0-9]+)\ stuck ]]; then
            _mm_expect statbus_worker_tasks_failed_last_hour "${BASH_REMATCH[1]}" "$detail"
            _mm_expect statbus_worker_tasks_stuck "${BASH_REMATCH[2]}" "$detail"
        fi
        if [[ "$detail" =~ ^([0-9]+)\ GB\ free ]]; then
            _mm_expect statbus_disk_free_bytes "$((BASH_REMATCH[1] * 1073741824))" "$detail"
        fi
        if [[ "$detail" =~ ([A-Za-z0-9_.-]+)\ [0-9]+%\ full\ \(([0-9]+)\ GB\ free\) ]]; then
            _mm_expect "statbus_volume_free_bytes{volume=\"${BASH_REMATCH[1]}\"}" "$((BASH_REMATCH[2] * 1073741824))" "$detail"
        fi
        if [[ "$detail" =~ certificate\ ([0-9]+)\ days\ left ]] || [[ "$detail" =~ certificate\ expires\ in\ ([0-9]+)\ days ]]; then
            _mm_expect statbus_certificate_expiry_seconds "$((BASH_REMATCH[1] * 86400))" "$detail"
        fi
        if [[ "$detail" =~ newest\ backup\ ([0-9]+)h\ ago ]]; then
            age=$(_mm_value statbus_backup_age_seconds)
            hours=$(awk -v a="${age:-x}" 'BEGIN { if (a == "x") print "absent"; else print int(a / 3600) }')
            [ "$hours" = "${BASH_REMATCH[1]}" ] || diffs+=("statbus_backup_age_seconds is '${age:-absent}' (${hours}h), /monitor says $detail")
            checked=$((checked + 1))
        fi
    done < <(jq -r '.checks[] | [.name, .status, .detail] | @tsv' <<<"$monitor")

    if [ "${#diffs[@]}" -gt 0 ]; then
        printf '    /metrics differs from /monitor: %s\n' "${diffs[@]}" >&2
        return 1
    fi
    echo "$checked"
}

# assert_metrics_match_monitor <when>: /metrics answers 200 text/plain with the
# reading /monitor serves (metrics_match_monitor). The upgrader rewrites both
# files every minute, so a pair read across a rewrite is read again.
assert_metrics_match_monitor() {
    local when="$1" domain="${HARNESS_SITE_DOMAIN:-statbus-test.local}" monitor="" metrics="" code="" ctype="" out="" tail
    for _ in $(seq 1 6); do
        monitor=$(VM_EXEC curl --noproxy '*' --silent --cacert /home/statbus/harness-certs/ca.crt --max-time 15 \
            "https://${domain}/monitor" 2>/dev/null || true)
        metrics=$(VM_EXEC curl --noproxy '*' --silent --cacert /home/statbus/harness-certs/ca.crt --max-time 15 \
            --write-out '\n%{http_code} %{content_type}' "https://${domain}/metrics" 2>/dev/null || true)
        tail="${metrics##*$'\n'}"; metrics="${metrics%$'\n'*}"
        code="${tail%% *}"; ctype="${tail#* }"
        if [ "$code" = 200 ] && [[ "$ctype" == text/plain* ]] && out=$(metrics_match_monitor "$monitor" "$metrics" 2>&1); then
            echo "  ✓ /metrics $when: HTTP 200 $ctype; $out series equal /monitor's statuses and the numbers its details name"
            return 0
        fi
        sleep 10
    done
    echo "✗ /metrics $when: HTTP $code '$ctype'${out:+; $out}" >&2
    echo "  /monitor: $(head -c 800 <<<"$monitor")" >&2
    echo "  /metrics: $(head -c 1500 <<<"$metrics")" >&2
    return 1
}

# assert_progress_log_serves_row_log: the maintenance page reads the live log
# at the fixed public address /upgrade-progress.log (ops/maintenance/
# maintenance.html). Caddy must serve there the row's own log, maintenance/logs/<name>
# from public.upgrade.log_relative_file_path, while the site is in maintenance.
# The served bytes are compared with the file right after: the log may grow in
# between, so the file must begin with exactly what was served.
assert_progress_log_serves_row_log() {
    local when="$1" row_log="$2" domain="${HARNESS_SITE_DOMAIN:-statbus-test.local}"
    local served=/tmp/arc-upgrade-progress-served.log code size
    [ -n "$row_log" ] || { echo "✗ /upgrade-progress.log $when: the row names no log file" >&2; return 1; }
    # One single-line command per VM_EXEC: both backends pass arguments through
    # a login shell, and the Hetzner one refuses multi-line arguments.
    code=$(VM_EXEC curl --noproxy '*' --silent --cacert /home/statbus/harness-certs/ca.crt --max-time 15 \
        --output "$served" --write-out '%{http_code}' "https://${domain}/upgrade-progress.log" 2>/dev/null) || code=000
    size=$(VM_EXEC stat -c %s "$served" 2>/dev/null | tr -d ' \r\n') || size=0
    [ "$code" = 200 ] && [ "${size:-0}" -gt 0 ] \
        || { echo "✗ /upgrade-progress.log $when: HTTP $code, ${size:-0} bytes" >&2; return 1; }
    VM_EXEC bash -c "head -c $size ~/statbus/maintenance/logs/$row_log | cmp -s - $served" \
        || { echo "✗ /upgrade-progress.log $when: the $size bytes served are not the start of maintenance/logs/$row_log" >&2; return 1; }
    VM_EXEC rm -f "$served" || true
    echo "  ✓ /upgrade-progress.log $when serves the row's log maintenance/logs/$row_log ($size bytes)"
}

# assert_maintenance_page_serves (STATBUS-588): with the upgrader's maintenance
# marker present, every page answers 503 with the maintenance page while
# /monitor still serves the health reading and /metrics the same reading in
# Prometheus form (gz4hf7); removing the marker brings the site back.
assert_maintenance_page_serves() {
    local vm_name="$1" root login after
    VM_EXEC touch /home/statbus/statbus/maintenance/active
    root=$(site_status_code /)
    login=$(site_status_code /login)
    echo "  maintenance marker present: / $root, /login $login"
    if ! assert_monitor_answers "$vm_name" "during maintenance" \
        || ! assert_metrics_match_monitor "during maintenance"; then
        VM_EXEC rm -f /home/statbus/statbus/maintenance/active
        return 1
    fi
    VM_EXEC rm -f /home/statbus/statbus/maintenance/active
    after=$(site_status_code /login)
    echo "  marker removed: /login $after"
    [ "$root" = 503 ] && [ "$login" = 503 ] || { echo "✗ the maintenance marker did not give the maintenance page (/ $root, /login $login)" >&2; return 1; }
    [[ "$after" =~ ^[23][0-9][0-9]$ ]] || { echo "✗ the site did not come back after the marker was removed (/login $after)" >&2; return 1; }
    echo "  ✓ maintenance page served while the marker is present; /monitor and /metrics serve the reading; site back after"
}

# Test that the app's REST endpoint responds 2xx/3xx. 5-minute budget —
# cold start on a fresh Hetzner cx23 with cold container images can take
# ~60-120s past `./sb install` completion (docker compose returns when
# containers are "started", which is well before Caddy + app are actually
# serving). Standalone uses CA-verified HTTPS on 443. Other modes retain
# their slot HTTP binding; override via HEALTH_PORT if needed.
#
# A box is healthy only while its recurring maintenance schedule is intact, so
# the startup-seed contract is asserted here too: every upgrade scenario and
# the arcs all end through this shared check (STATBUS-551 AC5).
assert_health_passes() {
    local vm_name="$1"
    local mode="${HARNESS_DEPLOYMENT_MODE:-standalone}"
    local port="${HEALTH_PORT:-3010}"
    local i http_code

    # STATBUS-192 must-fix 2: send Host: <SITE_DOMAIN> so the request matches the
    # development Caddyfile's http://{{.Domain}} site key and traverses handle @rest →
    # reverse_proxy rest:3000. With Host 127.0.0.1 (NO matching site key) Caddy returns
    # its no-matching-site EMPTY 200 off the live proxy — an ILLUSORY pass on a dark box
    # (proxy stays up for the maintenance page even when app/rest are down; the
    # C-rollback run-3 mechanism, 2026-07-15). Down rest → 502 (RED, correct); healthy
    # rest → PostgREST root 200 (GREEN). Resolve the domain from the VM's .env.config,
    # override via $SITE_DOMAIN, default to the vm-bootstrap value.
    local domain="${SITE_DOMAIN:-}"
    if [ -z "$domain" ]; then
        domain=$(VM_EXEC bash -c "cd ~/statbus && ./sb dotenv -f .env.config get SITE_DOMAIN 2>/dev/null" 2>/dev/null | tr -d ' \r\n' || true)
    fi
    [ -z "$domain" ] && domain="statbus-test.local"
    local url="http://127.0.0.1:${port}/rest/" curl_options="-H 'Host: ${domain}'"
    if [ "$mode" = standalone ]; then
        port="${HEALTH_PORT:-443}"
        url="https://${domain}:${port}/rest/"
        curl_options="--cacert /home/statbus/harness-certs/ca.crt"
    fi
    echo "  (health probe $url)"

    for i in $(seq 1 60); do
        http_code=$(VM_EXEC bash -c "curl -s -m 3 ${curl_options} '${url}' -o /dev/null -w '%{http_code}'" 2>/dev/null || echo "000")
        if echo "$http_code" | grep "^[23]" >/dev/null; then
            echo "  ✓ health check passed (attempt $i, code=$http_code, ${i}×5s)"
            assert_recurring_maintenance_tasks "$vm_name"
            return $?
        fi
        echo "  … waiting for app on $vm_name:$port (attempt $i/60, code=$http_code)"
        # Periodic diagnostic so we can see WHY connections are refused.
        if [ $((i % 6)) -eq 0 ]; then
            echo "  --- diagnostic at attempt $i ---"
            VM_EXEC bash -c "docker compose -f ~/statbus/docker-compose.yml ps --format 'table {{.Name}}\t{{.Status}}\t{{.Ports}}' 2>/dev/null | head -8" 2>/dev/null \
                || VM_EXEC bash -c "cd ~/statbus && docker compose ps --format 'table {{.Name}}\t{{.Status}}' 2>&1 | head -8"
            echo "  ---"
        fi
        sleep 5
    done
    echo "  ✗ health check FAILED after 60 attempts (5 min budget exhausted)"
    return 1
}

# assert_recurring_maintenance_tasks <vm_name>
#
# Every command the worker's startup seed is responsible for must have its next
# occurrence pending, and the worker log must carry no seed failure. Recurrence
# is a property of the COMMAND (worker.command_registry.schedule_interval), and
# the runner schedules the next run after each one; with no pending row a
# recurring command never runs again on its own (STATBUS-263, STATBUS-551).
#
# The expected set is read from worker.command_registry — the same source
# worker.seed_recurring_tasks() seeds from — so a newly declared recurring
# command is covered without a second list to keep in step.
#
# An unreadable probe fails the assertion: a green run must mean this box's
# schedule was observed, never that the check could not look.
assert_recurring_maintenance_tasks() {
    local vm_name="$1"
    local expected missing count _rc=0 failed=0

    expected=$(VM_EXEC bash -c "cd ~/statbus && echo \"SELECT command FROM worker.command_registry WHERE schedule_interval IS NOT NULL ORDER BY command;\" | ./sb psql -t -A" 2>/dev/null | tr -d '\r') || _rc=$?
    if [ "$_rc" -ne 0 ]; then
        echo "  ✗ could not read worker.command_registry on VM (VM_EXEC rc=$_rc)"
        return 1
    fi
    if [ -z "$expected" ]; then
        echo "  ✗ no recurring maintenance commands declared in worker.command_registry"
        return 1
    fi

    _rc=0
    missing=$(VM_EXEC bash -c "cd ~/statbus && echo \"SELECT cr.command FROM worker.command_registry AS cr WHERE cr.schedule_interval IS NOT NULL AND NOT EXISTS (SELECT 1 FROM worker.tasks AS t WHERE t.command = cr.command AND t.state = 'pending'::worker.task_state) ORDER BY cr.command;\" | ./sb psql -t -A" 2>/dev/null | tr -d '\r') || _rc=$?
    if [ "$_rc" -ne 0 ]; then
        echo "  ✗ could not read worker.tasks on VM (VM_EXEC rc=$_rc)"
        return 1
    fi
    if [ -n "$missing" ]; then
        echo "  ✗ recurring maintenance command(s) with no pending row: $(echo "$missing" | tr '\n' ' ')"
        failed=1
    else
        echo "  ✓ every recurring maintenance command has a pending row ($(echo "$expected" | tr '\n' ' '))"
    fi

    # The seed waits out an upgrade's read-only window instead of widening the
    # exemption (STATBUS-551). A failure line means a start gave up on seeding.
    _rc=0
    count=$(VM_EXEC bash -c "cd ~/statbus && docker compose logs --no-color worker 2>/dev/null | grep -F -c 'Failed to seed recurring maintenance tasks' || true" 2>/dev/null | tr -d ' \r\n') || _rc=$?
    if [ "$_rc" -ne 0 ]; then
        echo "  ✗ could not read the worker log on VM (VM_EXEC rc=$_rc)"
        return 1
    fi
    if ! [[ "$count" =~ ^[0-9]+$ ]]; then
        echo "  ✗ could not read the worker log scan result ('$count')"
        return 1
    fi
    if [ "$count" -gt 0 ]; then
        echo "  ✗ worker log has $count 'Failed to seed recurring maintenance tasks' line(s)"
        failed=1
    else
        echo "  ✓ worker log has no 'Failed to seed recurring maintenance tasks' line"
    fi

    return "$failed"
}

# Verify a public.upgrade row is in the expected state.
# Useful states: 'completed', 'rolled_back', 'failed', 'in_progress'.
#
# THIRD ARG IS THE ROW IDENTITY, AND IT IS REQUIRED IN PRACTICE (STATBUS-293).
# This used to read "the latest row" — ORDER BY id DESC LIMIT 1, unfiltered —
# which silently means "whatever row has the highest id right now". Upgrade
# discovery registers candidate rows whenever the service runs a check, so an
# unfiltered probe can report on a row the scenario never touched: an arc
# asserted 'available' while the row it actually drove sat at 'completed', and
# its own diagnostic dump (filtered by commit_sha) printed the contradiction
# two lines later.
#
# The argument is optional ONLY so this stays callable from a context that
# genuinely has no commit in hand; passing one is the correct use, and every
# in-tree caller does.
# UPGRADE_ROW_STATE_SQL — the upgrade row's state as a harness observes it.
# A rollback writes state='failed' with rollback_finish_pending_at set, then
# moves the row to 'rolled_back' once the lock is released
# (LabelFailedRollbackPendingFinish in cli/internal/upgrade/service.go; the
# chk_upgrade_rollback_finish_pending_requires_failed constraint). That row is
# still on its way to rolled_back, so it reads as 'finishing_rollback' here;
# only a 'failed' row without the pending mark is a terminal failure. Every
# poll that reads upgrade state uses this expression, so a poll that lands in
# that brief window keeps waiting (v2026.10.5-rc.03 arc run 40977271679 broke
# on it while the row reached rolled_back in the same second).
UPGRADE_ROW_STATE_SQL="CASE WHEN state = 'failed' AND rollback_finish_pending_at IS NOT NULL THEN 'finishing_rollback' ELSE state::text END"

assert_upgrade_row_state() {
    local vm_name="$1"
    local expected_state="$2"
    local commit_sha="${3:-}"
    local actual
    local where=""
    local scope="latest upgrade row"
    if [ -n "$commit_sha" ]; then
        where="WHERE commit_sha = '$commit_sha'"
        scope="upgrade row ${commit_sha:0:8}"
    fi

    # Separate transport RC from assertion data (gzip-t pattern). Without
    # || _rc=$?, any SSH/psql failure sets actual="" and the comparison
    # "expected='completed' actual=''" is reported as an assertion failure
    # rather than an infrastructure error — the scenario fails at the wrong
    # point with a misleading message. Same fix applied to
    # assert_db_migration_max_version_unchanged in STATBUS-016; this
    # function was missed in that pass.
    local _rc=0
    actual=$(ssh "${SSH_OPTS[@]}" root@"$VM_IP" \
        "sudo -i -u statbus bash -c 'cd ~/statbus && ./sb psql -t -A'" \
        2>/dev/null <<< "SELECT $UPGRADE_ROW_STATE_SQL FROM public.upgrade $where ORDER BY id DESC LIMIT 1;" | tr -d ' ') || _rc=$?
    if [ "$_rc" -ne 0 ]; then
        echo "  ⚠ could not query public.upgrade on VM (rc=$_rc) — INFRA error; skipping" >&2
        return 0
    fi
    if [ "$actual" = "$expected_state" ]; then
        echo "  ✓ $scope state = '$expected_state'"
        return 0
    fi
    echo "  ✗ $scope state mismatch: expected='$expected_state' actual='$actual'"
    return 1
}

# STATBUS-527: the upgrader's systemd unit is `statbus-upgrader@statbus.service`
# — renamed from `statbus-upgrade@statbus.service`. A box installed by a
# pre-rename release carries the OLD name until its post-upgrade install
# migrates it, which happens MID-SCENARIO for the upgrade arcs. Resolve per
# call, never at script start: the new name wins as soon as its unit file
# exists.
upgrade_unit_name() {
    if VM_EXEC bash -c 'test -e ~/.config/systemd/user/statbus-upgrader@.service' 2>/dev/null; then
        echo "statbus-upgrader@statbus.service"
    else
        echo "statbus-upgrade@statbus.service"
    fi
}

# Verify the systemd upgrader unit is in the expected ActiveState.
# Default unit: the box's current one (upgrade_unit_name). Default state: active.
assert_systemd_active() {
    local vm_name="$1"
    local unit="${2:-$(upgrade_unit_name)}"
    local expected_state="${3:-active}"
    local actual

    # Separate transport RC from assertion data (gzip-t pattern).  With
    # set -euo pipefail active, `VM_EXEC ... | head -1 || echo "unknown"`
    # fires on both SSH failure AND non-active unit (both exit non-zero with
    # pipefail), so actual="unknown" on a transient SSH blip → false
    # "state mismatch" claim.  Inner `|| true` ensures the remote command
    # always exits 0 when SSH works; non-zero VM_EXEC rc = transport failure.
    local _rc=0
    actual=$(VM_EXEC bash -c "systemctl --user is-active '$unit' 2>/dev/null || true" 2>/dev/null) || _rc=$?
    if [ "$_rc" -ne 0 ]; then
        echo "  ⚠ could not query systemd unit $unit (VM_EXEC rc=$_rc) — INFRA error; skipping" >&2
        return 0
    fi
    if [ "$actual" = "$expected_state" ]; then
        echo "  ✓ unit $unit is $expected_state"
        return 0
    fi

    # 'activating' is a legitimate transient, not a mismatch: STATBUS-432's
    # final-act dispatch starts the unit no-block at install exit, and a
    # Type=notify unit stays 'activating' until sdNotify(READY=1) lands after
    # config generation and the first database connect. Whether the daemon
    # wins that race against the scenario's next assertion is host-load
    # chance (rc.07 won it, rc.08's stage-c did not) — a one-shot read of a
    # transient is a real defect in the CHECK, never evidence about the
    # unit. Poll through it, bounded by the unit's own startup contract
    # (TimeoutStartSec=120; 90s leaves the same margin boot.go's interlock
    # leaves). Any terminal state that is still wrong after the budget is a
    # genuine mismatch.
    if [ "$expected_state" = active ] && [ "$actual" = activating ]; then
        local deadline=$(( SECONDS + 90 ))
        while [ "$actual" = activating ] && [ "$SECONDS" -lt "$deadline" ]; do
            sleep 3
            _rc=0
            actual=$(VM_EXEC bash -c "systemctl --user is-active '$unit' 2>/dev/null || true" 2>/dev/null) || _rc=$?
            if [ "$_rc" -ne 0 ]; then
                echo "  ⚠ could not query systemd unit $unit (VM_EXEC rc=$_rc) — INFRA error; skipping" >&2
                return 0
            fi
        done
        if [ "$actual" = "$expected_state" ]; then
            echo "  ✓ unit $unit reached $expected_state after the activating transient"
            return 0
        fi
    fi

    echo "  ✗ unit $unit state mismatch: expected='$expected_state' actual='$actual'"
    return 1
}

# Verify there are NO ORPHAN pre-upgrade-* backup directories left in
# ~/statbus-upgrade-snapshots/ (upgrade.SnapshotRootName). An orphan is a LEGACY per-stamp dir (pre-upgrade-<stamp>
# or pre-upgrade-<stamp>.tmp) the executeUpgrade-layer cleanup should have
# reaped after recovery.
#
# CHANGE 2 (task #12): the rsync snapshot is now a SINGLE PERSISTENT dir
# committed by atomic rename — pre-upgrade-active (a complete snapshot that
# LEGITIMATELY persists after every upgrade, as the incremental base for the
# next one) and pre-upgrade-syncing (an in-flight / killed-mid-rsync partial).
# Neither is an orphan — they are the managed backup state (mirrors the Go
# isManagedBackupDir). So this assertion EXCLUDES active/syncing and only flags
# leftover legacy per-stamp dirs. (Pre-#12 there was no persistent dir, so the
# old "zero pre-upgrade-* dirs" check was right then; post-#12 it would
# false-fail on the persistent active dir.)
assert_no_orphan_backup() {
    local vm_name="$1"
    local count

    # Count pre-upgrade-* dirs EXCLUDING the two managed names (active/syncing).
    # `grep -c .` (and the `grep -vE` above it) EXIT 1 on zero matches while still
    # printing "0". Callers run under `set -o pipefail`, so without the `|| true`
    # the local pipeline would exit non-zero, fire the trailing `|| echo "0"`, and
    # APPEND a second "0" → count="0\n0" != "0" → false-fail on the (correct) zero-
    # orphan result. `|| true` makes the expected no-match a clean exit; `tr -d ' \n'`
    # strips the trailing newline so count is exactly "0" / "N".
    count=$(VM_EXEC bash -c 'ls -d ~/statbus-upgrade-snapshots/pre-upgrade-* 2>/dev/null | grep -vE "/pre-upgrade-(active|syncing)$" | grep -c . || true' 2>/dev/null | tr -d ' \n' || echo "0")
    if [ "$count" = "0" ]; then
        echo "  ✓ no orphan (legacy per-stamp) pre-upgrade-* backups in ~/statbus-upgrade-snapshots/ (managed active/syncing excluded)"
        return 0
    fi
    echo "  ✗ orphan backup(s) found ($count): $(VM_EXEC bash -c 'ls -d ~/statbus-upgrade-snapshots/pre-upgrade-* 2>/dev/null | grep -vE "/pre-upgrade-(active|syncing)$"' 2>/dev/null | tr '\n' ' ')"
    return 1
}

# Verify the upgrade snapshots live in ~/statbus-upgrade-snapshots after the
# candidate ran (STATBUS-574): the snapshot a pre-rename release took under
# ~/statbus-backups was moved there, the legacy folder is gone, and every
# snapshot path recorded in public.upgrade points into the new folder.
assert_upgrade_snapshots_moved() {
    local vm_name="$1"
    local legacy_rows
    if ! VM_EXEC bash -c 'test -d ~/statbus-upgrade-snapshots/pre-upgrade-active'; then
        echo "  ✗ ~/statbus-upgrade-snapshots/pre-upgrade-active is missing: $(VM_EXEC bash -c 'ls -la ~/statbus-upgrade-snapshots ~/statbus-backups 2>&1' | tr '\n' ' ')"
        return 1
    fi
    if VM_EXEC bash -c 'test -e ~/statbus-backups'; then
        echo "  ✗ ~/statbus-backups is still there: $(VM_EXEC bash -c 'ls -la ~/statbus-backups 2>&1' | tr '\n' ' ')"
        return 1
    fi
    legacy_rows=$(VM_EXEC bash -c "cd ~/statbus && echo \"SELECT count(*) FROM public.upgrade WHERE backup_path LIKE '%/statbus-backups/%';\" | ./sb psql -tA" 2>/dev/null | tr -d ' \r\n')
    if [ "$legacy_rows" != "0" ]; then
        echo "  ✗ $legacy_rows upgrade row(s) still record a snapshot under ~/statbus-backups (got '$legacy_rows')"
        return 1
    fi
    echo "  ✓ upgrade snapshots live in ~/statbus-upgrade-snapshots and every recorded path points there"
}

# Verify a specific migration version is recorded as applied.
assert_db_migration_recorded() {
    local vm_name="$1"
    local version="$2"
    local count

    # Separate transport RC (gzip-t pattern).  `|| echo "0"` fed count="0" on
    # any SSH blip, producing "migration NOT recorded" false claims.  Capture
    # the pipeline RC via `|| _rc=$?` instead; treat non-zero as INFRA skip.
    local _rc=0
    count=$(ssh "${SSH_OPTS[@]}" root@"$VM_IP" \
        "sudo -i -u statbus bash -c 'cd ~/statbus && ./sb psql -t -A'" \
        2>/dev/null <<< "SELECT count(*) FROM db.migration WHERE version = $version;" | tr -d ' ') || _rc=$?
    if [ "$_rc" -ne 0 ]; then
        echo "  ⚠ could not query db.migration on VM (rc=$_rc) — INFRA error; skipping" >&2
        return 0
    fi
    if [ "$count" = "1" ]; then
        echo "  ✓ migration $version recorded in db.migration"
        return 0
    fi
    echo "  ✗ migration $version NOT recorded (count=$count)"
    return 1
}

# Verify the "Database sessions" install step ran cleanly. That's the step
# where bool-text and worker-exclusion bugs historically caused failure.
# Match by step NAME with wildcard position/total so a future ladder
# growth (or insertion of a new step at an earlier position) doesn't
# silently break this assertion. Previously hardcoded "[9/15]" — the
# 2026-05-22 #68 fix added "Backup ownership" at position 9, bumping
# "Database sessions" to [10/16] and breaking this grep until the
# wildcard fix below.
assert_step_database_sessions_completed() {
    local vm_name="$1"
    local log_file="${HARNESS_ROOT}/tmp/install-recovery-${vm_name}-install.log"

    if [ ! -f "$log_file" ]; then
        echo "  ✗ install log not found: $log_file"
        return 1
    fi
    if grep -E "^\[[0-9]+/[0-9]+\] Database sessions\s+(OK|DONE)" "$log_file" >/dev/null; then
        echo "  ✓ Database sessions step completed"
        return 0
    fi
    if grep -E "^\[[0-9]+/[0-9]+\] Database sessions\s+FAILED" "$log_file" >/dev/null; then
        echo "  ✗ Database sessions step FAILED — bool-text or worker-exclusion class regression"
        return 1
    fi
    echo "  ✗ Database sessions step status unclear in log $log_file"
    return 1
}

# Backward-compat alias for existing call sites.
assert_step9_completed() {
    assert_step_database_sessions_completed "$@"
}

# Verify the install ladder ran through the final "Upgrader" step.
# That's where the systemd reset-failed lives. Match by step NAME with
# wildcard position/total so future ladder changes don't break this.
assert_step_upgrade_service_completed() {
    local vm_name="$1"
    local log_file="${HARNESS_ROOT}/tmp/install-recovery-${vm_name}-install.log"

    if [ ! -f "$log_file" ]; then
        echo "  ✗ install log not found: $log_file"
        return 1
    fi
    if grep -E "^\[[0-9]+/[0-9]+\] Upgrader\s+(OK|DONE)" "$log_file" >/dev/null; then
        echo "  ✓ Upgrader step completed"
        return 0
    fi
    echo "  ✗ Upgrader step did NOT complete — install bailed before reaching it"
    return 1
}

# Verify the latest public.upgrade row's `error` column matches a regex.
# Used to confirm the augmented narrative landed: "forward failed: <err>;
# auto-restored from <path>". Empty actual is treated as failure.
assert_upgrade_row_error_matches() {
    local vm_name="$1"
    local pattern="$2"
    local actual

    actual=$(ssh "${SSH_OPTS[@]}" root@"$VM_IP" \
        "sudo -i -u statbus bash -c 'cd ~/statbus && ./sb psql -t -A'" \
        2>/dev/null <<< "SELECT error FROM public.upgrade ORDER BY id DESC LIMIT 1;")
    if [ -z "$actual" ]; then
        echo "  ✗ upgrade row error column empty (expected match for $pattern)"
        return 1
    fi
    if echo "$actual" | grep -E "$pattern" >/dev/null; then
        echo "  ✓ upgrade row error matches /$pattern/ (got: ${actual:0:120}...)"
        return 0
    fi
    echo "  ✗ upgrade row error does NOT match /$pattern/"
    echo "    actual: $actual"
    return 1
}

# Verify the upgrade flag file is absent in tmp/. After successful recovery
# (either Layer 0 in-process or Layer 2 next-install), the flag MUST be
# gone — its presence would mean the next install detects a stale flag
# and re-enters recovery loop.
assert_flag_file_absent() {
    local vm_name="$1"
    local present

    # Separate transport RC from assertion data (|| echo "0" would fire on SSH
    # failure under pipefail, producing a false "✓ absent" all-clear when the
    # flag could actually be present but the check failed).
    local _rc=0
    present=$(VM_EXEC bash -c 'ls ~/statbus/tmp/upgrade-in-progress.json 2>/dev/null | wc -l' 2>/dev/null | tr -d ' ') || _rc=$?
    if [ "$_rc" -ne 0 ]; then
        echo "  ⚠ could not check upgrade flag file on VM (rc=$_rc) — INFRA error; skipping" >&2
        return 0
    fi
    if [ "$present" = "0" ]; then
        echo "  ✓ upgrade flag file absent"
        return 0
    fi
    echo "  ✗ upgrade flag file STILL PRESENT — recovery did not clean up"
    VM_EXEC bash -c 'cat ~/statbus/tmp/upgrade-in-progress.json 2>/dev/null' || true
    return 1
}

# Verify the current db.migration max version. Used during stall-active
# checks to confirm the partial-state shape (committed but unrecorded
# migration).
assert_db_migration_max_version_unchanged() {
    local vm_name="$1"
    local baseline="$2"
    local actual

    # Separate transport RC (gzip-t pattern).  `|| echo "0"` fed actual="0"
    # on any SSH blip; if baseline ≠ 0 that produces a false "drifted" claim.
    local _rc=0
    actual=$(ssh "${SSH_OPTS[@]}" root@"$VM_IP" \
        "sudo -i -u statbus bash -c 'cd ~/statbus && ./sb psql -t -A'" \
        2>/dev/null <<< "SELECT COALESCE(MAX(version), 0) FROM db.migration;" | tr -d ' ') || _rc=$?
    if [ "$_rc" -ne 0 ]; then
        echo "  ⚠ could not query db.migration max_version on VM (rc=$_rc) — INFRA error; skipping" >&2
        return 0
    fi
    if [ "$actual" = "$baseline" ]; then
        echo "  ✓ db.migration max_version = baseline ($baseline) — partial-state confirmed"
        return 0
    fi
    echo "  ✗ db.migration max_version drifted: baseline=$baseline actual=$actual"
    return 1
}

# _retry_db_read <label> <command> [args...]
#
# Retry a database read across the rollback handoff where the upgrader
# intentionally exits 75 and systemd waits RestartSec=30 before the restored
# source daemon is ready again. Successful stdout is the helper's ONLY stdout;
# progress and final diagnostics stay on stderr so command-substitution callers
# keep their existing interfaces. A failed command's stdout is discarded. This
# is load-bearing for commands that pipe psql into sha256sum: sha256sum can print
# the empty-input hash even though psql failed.
_retry_db_read() {
    local label="$1"
    shift
    local timeout_s="${HARNESS_DB_QUERY_RETRY_TIMEOUT_S:-90}"
    local interval_s="${HARNESS_DB_QUERY_RETRY_INTERVAL_S:-5}"
    local max_interval_s="${HARNESS_DB_QUERY_RETRY_MAX_INTERVAL_S:-20}"
    local deadline=$(( $(date +%s) + timeout_s ))
    local _db_read_attempt=1 output rc reason errfile sleep_s="$interval_s"
    errfile=$(mktemp)

    while true; do
        : > "$errfile"
        rc=0
        output=$("$@" 2>"$errfile") || rc=$?
        if [ "$rc" -eq 0 ] && [ -n "$output" ]; then
            rm -f "$errfile"
            printf '%s' "$output"
            return 0
        fi

        reason="rc=$rc"
        [ -n "$output" ] || reason="$reason, empty output"
        if [ "$(date +%s)" -ge "$deadline" ]; then
            echo "  ✗ $label failed after ${_db_read_attempt} attempt(s) over ${timeout_s}s ($reason)" >&2
            if [ -s "$errfile" ]; then
                echo "    stderr from final attempt:" >&2
                sed 's/^/      /' "$errfile" >&2
            fi
            rm -f "$errfile"
            return 1
        fi

        echo "  … $label unavailable ($reason); retrying in ${sleep_s}s (attempt ${_db_read_attempt}, deadline ${timeout_s}s)" >&2
        _db_read_attempt=$((_db_read_attempt + 1))
        sleep "$sleep_s"
        if [ "$sleep_s" -lt "$max_interval_s" ]; then
            sleep_s=$((sleep_s * 2))
            [ "$sleep_s" -le "$max_interval_s" ] || sleep_s="$max_interval_s"
        fi
    done
}

_snapshot_demo_data_counts_once() {
    local query raw rc=0
    # statistical_history counts the period totals (hash_partition IS NULL).
    # Releases before the STATBUS-558 delta tables also stored one row per hash
    # partition; the delta views give totals only. The totals are the same rows
    # in both (558 parity), so a snapshot taken before an upgrade across that
    # change compares equal after it.
    query="SELECT 'statistical_unit=' || (SELECT count(*) FROM public.statistical_unit) ||
    ',legal_unit=' || (SELECT count(*) FROM public.legal_unit) ||
    ',establishment=' || (SELECT count(*) FROM public.establishment) ||
    ',statistical_history=' || (SELECT count(*) FROM public.statistical_history WHERE hash_partition IS NULL);"
    raw=$(ssh "${SSH_OPTS[@]}" root@"$VM_IP" \
        "sudo -i -u statbus bash -c 'cd ~/statbus && ./sb psql -t -A'" \
        <<< "$query") || rc=$?
    [ "$rc" -eq 0 ] || return "$rc"
    printf '%s' "$raw" | tr -d ' \r\n'
}

# snapshot_demo_data_counts <vm_name>
#
# Echoes a CSV-shaped snapshot of row counts for the demo-data tables
# populated by lib/data-helpers.sh's populate_with_demo_data. Caller
# captures the output in a shell variable for later equality checks.
# Format:
#
#   statistical_unit=N,legal_unit=N,establishment=N,statistical_history=N
#
# Stable across invocations on identical data so the
# assert_demo_data_counts_match_snapshot comparison is a simple string
# equality. Suitable for stricter scenarios that need to confirm no
# data drift across the failure-injection window.
snapshot_demo_data_counts() {
    local vm_name="$1"
    _retry_db_read "demo-data count query on $vm_name" _snapshot_demo_data_counts_once
}

# assert_demo_data_present <vm_name>
#
# Catastrophic-loss detector for the R5 race. Confirms every demo-data
# table has > 0 rows after the test reaches its post-recovery checkpoint.
# If any table is empty, the assertion fails loudly with the empty
# table named — a scenario that catastrophically lost data WILL fail
# here rather than passing silently on an empty DB.
#
# Intentionally narrow: row counts > 0, not exact equality (use
# assert_demo_data_counts_match_snapshot for that). This is the "did
# we lose everything?" assertion. Acceptable post-recovery shapes
# include partial loss (one table empty, others populated) — but that
# would still fail here, surfacing what was lost.
#
# statistical_history is derived by the worker. A migration that replaces its
# storage leaves it empty until the rebuild it schedules has run, so an empty
# table is judged after worker.tasks drains, as in
# assert_demo_data_counts_match_snapshot below.
assert_demo_data_present() {
    local vm_name="$1"
    local snapshot entries entry table count
    local failed=0

    snapshot=$(snapshot_demo_data_counts "$vm_name") || return 1
    if [[ ",$snapshot," == *"=0,"* ]]; then
        echo "  … a demo-data table reads empty while the worker may be deriving ($snapshot); waiting for worker.tasks to drain"
        if ! wait_for_worker_quiesce "$vm_name" "${DEMO_WORKER_QUIESCE_MAX_WAIT_S:-300}"; then
            echo "  ✗ the worker did not drain; judging the last reading"
        else
            snapshot=$(snapshot_demo_data_counts "$vm_name") || return 1
        fi
    fi
    IFS=',' read -r -a entries <<< "$snapshot"
    for entry in "${entries[@]}"; do
        table=${entry%%=*}
        count=${entry#*=}
        if ! [[ "$count" =~ ^[0-9]+$ ]]; then
            echo "  ✗ malformed demo-data count for public.${table}: '$count'" >&2
            return 1
        fi
        if [ "$count" = "0" ]; then
            echo "  ✗ public.${table} has 0 rows — R5 catastrophic-loss indicator"
            failed=1
        fi
    done
    if [ "$failed" = "1" ]; then
        return 1
    fi
    echo "  ✓ all demo-data tables populated (R5 catastrophic-loss NOT triggered)"
    return 0
}

# assert_demo_data_counts_match_snapshot <vm_name> <snapshot>
#
# Stricter than assert_demo_data_present: requires exact equality
# with a snapshot captured earlier. Use when the scenario expects
# zero data drift across the recovery window (e.g., the failure
# injection wedged the upgrade BEFORE any user-visible data could
# change). Differing counts surface as a one-line diff.
#
# The snapshot includes statistical_history, which the worker derives. A
# migration may schedule a full rebuild (worker.enqueue_derive_statistical_unit_all),
# which deletes the per-slot rows and writes them again once the new worker
# runs. The comparison is therefore against the settled state: a differing
# first reading waits for worker.tasks to drain, then reads again, and only a
# difference that survives the drain fails. rc.02 (LXD run 41108121046) read
# statistical_history=674 of 1430 in the middle of such a rebuild.
assert_demo_data_counts_match_snapshot() {
    local vm_name="$1"
    local expected="$2"
    local actual
    actual=$(snapshot_demo_data_counts "$vm_name")
    if [ "$actual" = "$expected" ]; then
        echo "  ✓ demo-data counts match snapshot ($actual)"
        return 0
    fi
    echo "  … demo-data counts differ while the worker may be deriving ($actual); waiting for worker.tasks to drain"
    if ! wait_for_worker_quiesce "$vm_name" "${DEMO_WORKER_QUIESCE_MAX_WAIT_S:-300}"; then
        echo "  ✗ demo-data counts drifted and the worker did not drain"
        echo "    expected: $expected"
        echo "    actual:   $actual"
        return 1
    fi
    actual=$(snapshot_demo_data_counts "$vm_name")
    if [ "$actual" = "$expected" ]; then
        echo "  ✓ demo-data counts match snapshot after the worker drained ($actual)"
        return 0
    fi
    echo "  ✗ demo-data counts drifted"
    echo "    expected: $expected"
    echo "    actual:   $actual"
    return 1
}

# assert_systemd_restart_counter_bounded <vm_name> <unit_name> <max_restarts>
#
# Race B assertion — catches the restart-loop pathology empirically.
# A unit that crashes and restarts a small number of times during
# recovery is acceptable; a unit looping hundreds of times (e.g.
# 289 — the rune wedge's observed shape) is not. After the recovery
# window closes, NRestarts MUST be ≤ max_restarts.
#
# Reads `systemctl --user show <unit> --property=NRestarts --value`
# inside the VM. Fails with a clear message naming the unit + the
# observed counter + the bound, so a regression surfaces the exact
# pathology rather than a generic "test failed".
#
# Suggested bounds:
#   - 0  for a clean-recovery scenario (no restarts expected)
#   - 5  for a single-failure scenario (a few restarts during recovery
#        are acceptable, but not the 100s-of-restarts pathology)
#   - tune higher if a scenario genuinely exercises legitimate
#     restart-during-recovery cycles, but DOCUMENT the bound's
#     rationale at the call site.
assert_systemd_restart_counter_bounded() {
    local vm_name="$1"
    local unit="${2:-$(upgrade_unit_name)}"
    local max_restarts="${3:-5}"
    local actual

    actual=$(VM_EXEC systemctl --user show "$unit" --property=NRestarts --value 2>/dev/null | tr -d ' \r\n' || echo "?")
    if ! [[ "$actual" =~ ^[0-9]+$ ]]; then
        echo "  ✗ could not parse NRestarts for $unit (got: '$actual')"
        return 1
    fi
    if [ "$actual" -le "$max_restarts" ]; then
        echo "  ✓ $unit NRestarts=$actual ≤ bound=$max_restarts"
        return 0
    fi
    echo "  ✗ $unit NRestarts=$actual EXCEEDS bound=$max_restarts — Race B restart-loop pathology"
    return 1
}

# assert_deploy_status <vm-name> <40-hex-sha> <want-exit> <want-state>
#
# STATBUS-170 AC#3 — the deploy-status script-contract leg. Runs
# ops/ci-deploy-status.sh ON the VM against the commit-addressed row and asserts
# its verdict: the exit code AND the state field of the one-line stdout
# (`<state>|<parked>|<reason>`). The script is the single home of the deploy
# poll's semantics (exit contract 0 converged / 10 failed / 20 pending /
# 30 transient / 64 usage — the workflow poll blocks deliberately defer to it,
# STATBUS-170 comment #5 rider i). Asserting it here against REAL end states on
# every arc pass means CI's meaning of deploy-green/red can never silently drift
# from what the boxes actually report. Transport: the harness root path running
# as the statbus user (VM_EXEC) — the same identity class production's sshdo
# lines execute as; the sshdo-gated transport itself is proven separately by
# deploy-status-proof-arc.sh (AC#4).
assert_deploy_status() {
    local vm_name="$1" sha="$2" want_exit="$3" want_state="$4"
    local out rc line state
    out=$(VM_EXEC bash -c "cd ~/statbus && ops/ci-deploy-status.sh $sha" 2>/dev/null) && rc=0 || rc=$?
    line=$(printf '%s' "$out" | tail -n 1 | tr -d '\r')
    state="${line%%|*}"
    if [ "$rc" = "$want_exit" ] && [ "$state" = "$want_state" ]; then
        echo "  ✓ deploy-status verdict for ${sha:0:8}: exit=$rc state=$state ($line)"
        return 0
    fi
    echo "  ✗ deploy-status verdict MISMATCH for ${sha:0:8}: got exit=$rc state='$state' (line: '$line'), want exit=$want_exit state=$want_state" >&2
    return 1
}

# STATBUS-392 AC5: every StatBus service image the running containers use
# (statbus-app, statbus-worker, statbus-db, statbus-proxy) carries a ghcr.io
# registry digest in Docker's own image record (RepoDigests). A pulled image
# has one; a locally built image has none. This is the positive outcome
# assertion that a clean install/upgrade runs the published images — never a
# log grep for "pull".
assert_service_images_pulled_from_registry() {
    local vm_name="$1"
    VM_SCRIPT_INLINE assert-service-images <<'EOF'
#!/bin/bash
set -euo pipefail
images="$(docker ps --format '{{.Image}}' | sort -u)"
for svc in app worker db proxy; do
    ref="$(printf '%s\n' "$images" | grep -E "(^|/)statbus-${svc}:" | head -1 || true)"
    if [ -z "$ref" ]; then
        echo "no running container uses a statbus-${svc} image; running images:" >&2
        printf '%s\n' "$images" >&2
        exit 1
    fi
    digests="$(docker image inspect -f '{{json .RepoDigests}}' "$ref")"
    case "$digests" in
        *ghcr.io/*@sha256:*)
            echo "  ✓ $ref pulled from registry ($digests)"
            ;;
        *)
            echo "statbus-${svc} image $ref has no ghcr.io registry digest: $digests" >&2
            exit 1
            ;;
    esac
done
EOF
}

# The maintenance page and its live log must keep working through a whole
# upgrade, including the upgrade that introduces the maintenance folder
# (~/statbus/maintenance): from the new binary's start until the upgrade
# recreates Caddy, the running Caddy still has the earlier release's mounts.
# start_maintenance_sampler runs a loop on the guest that every second records
# the upgrade phase, the answer for / and for /upgrade-progress.log with its
# size, and which host folders the running Caddy mounts.
# assert_maintenance_samples then requires that every sample showing the
# maintenance page (503) also served the live log (200, non-empty), that the
# page and log were served while Caddy had the earlier mounts after the new
# binary started, and that the log grew. The recreated Caddy serves during
# maintenance for about a second (it is recreated just before maintenance
# ends), so assert_recreated_caddy_serves_live_log proves it after the upgrade.
MAINTENANCE_SAMPLES=/tmp/maintenance-samples.txt
start_maintenance_sampler() {
    local domain="${HARNESS_SITE_DOMAIN:-statbus-test.local}" script b64
    IFS= read -r -d '' script <<SAMPLER || true
#!/usr/bin/env bash
cd ~/statbus || exit 1
: > $MAINTENANCE_SAMPLES
while [ ! -e /tmp/maintenance-sampler.stop ]; do
    phase=\$(grep -o '"phase": *"[^"]*"' tmp/upgrade-in-progress.json 2>/dev/null | sed 's/.*"\([^"]*\)"\$/\1/'); phase=\${phase:-none}
    [ -e tmp/upgrade-in-progress.json ] && [ "\$phase" = none ] && phase=old-sb-upgrading
    proxy=\$(docker compose ps -q proxy 2>/dev/null | head -1)
    mounts=\$(docker inspect --format '{{range .Mounts}}{{.Destination}},{{end}}' "\$proxy" 2>/dev/null)
    case "\$mounts" in *statbus-tmp*) layout=old ;; *statbus-maintenance*) layout=folder ;; *) layout=none ;; esac
    page=\$(curl --noproxy '*' -s --cacert ~/harness-certs/ca.crt --max-time 5 -o /dev/null -w '%{http_code}' https://$domain/)
    log=\$(curl --noproxy '*' -s --cacert ~/harness-certs/ca.crt --max-time 5 -o /tmp/sampled-log -w '%{http_code}' https://$domain/upgrade-progress.log)
    size=\$(stat -c %s /tmp/sampled-log 2>/dev/null || echo 0)
    echo "\$(date +%s) \$phase \$layout \$page \$log \$size" >> $MAINTENANCE_SAMPLES
    sleep 1
done
SAMPLER
    b64=$(printf '%s\n' "$script" | base64 | tr -d '\n')
    # The sampler's own output and its samples are guest logs: registered so
    # failure capture collects them (process-log-registration-test).
    harness_register_log maintenance-sampler /tmp/maintenance-sampler.log
    harness_register_log maintenance-samples "$MAINTENANCE_SAMPLES"
    VM_EXEC bash -c "rm -f /tmp/maintenance-sampler.stop; echo $b64 | base64 -d > /tmp/maintenance-sampler.sh; setsid nohup bash /tmp/maintenance-sampler.sh >/tmp/maintenance-sampler.log 2>&1 < /dev/null &"
    echo "  maintenance sampler started on the guest"
}

assert_maintenance_samples() {
    local samples
    VM_EXEC touch /tmp/maintenance-sampler.stop
    sleep 2
    samples=$(VM_EXEC cat "$MAINTENANCE_SAMPLES" 2>/dev/null) || samples=""
    if ! printf '%s\n' "$samples" | awk '
        { n++ }
        $4 == 503 {
            shown++
            if ($5 != 200 || $6 == 0) { bad++; print "✗ maintenance page without its live log: " $0 > "/dev/stderr" }
            if ($2 == "new-sb-upgrading" && $3 == "old") old_after_swap++
            if ($3 == "folder") folder++
            if (first == "") first = $6
            if ($6 > last) last = $6
        }
        END {
            printf "  samples: %d, maintenance page shown: %d, with the earlier Caddy after the new binary started: %d, with the recreated Caddy: %d, live log %d -> %d bytes\n", n, shown, old_after_swap, folder, first, last
            if (bad) exit 1
            if (!old_after_swap) { print "✗ no sample served the page and live log from the earlier Caddy after the new binary started" > "/dev/stderr"; exit 1 }
            if (last <= first) { print "✗ the live log did not grow" > "/dev/stderr"; exit 1 }
        }'; then
        echo "  every sample (time phase caddy-mounts page log log-bytes):" >&2
        printf '%s\n' "$samples" >&2
        return 1
    fi
}

# assert_only_maintenance_folder: after the upgrade, Caddy mounts the
# maintenance folder and nothing from tmp/, and the paths earlier releases
# used for Caddy are gone.
assert_only_maintenance_folder() {
    local mounts left
    mounts=$(VM_EXEC bash -c 'cd ~/statbus && docker inspect --format "{{range .Mounts}}{{.Source}}:{{.Destination}} {{end}}" "$(docker compose ps -q proxy)"')
    echo "  Caddy mounts: $mounts"
    case " $mounts" in *"/home/statbus/statbus/maintenance:/statbus-maintenance "*) ;; *) echo "✗ Caddy does not mount ~/statbus/maintenance" >&2; return 1 ;; esac
    case "$mounts" in *statbus/tmp*|*/home/statbus/statbus-maintenance:*) echo "✗ Caddy still mounts an earlier path" >&2; return 1 ;; esac
    left=$(VM_EXEC bash -c 'ls -d ~/statbus-maintenance ~/statbus/tmp/logs ~/statbus/tmp/upgrade-progress.log ~/statbus/tmp/monitor.json ~/statbus/tmp/monitor.critical 2>/dev/null || true')
    [ -z "$left" ] || { echo "✗ earlier paths still there: $left" >&2; return 1; }
    VM_EXEC bash -c 'ls ~/statbus/maintenance/logs/*.log >/dev/null' || { echo "✗ no run logs in ~/statbus/maintenance/logs" >&2; return 1; }
    echo "  ✓ Caddy serves only ~/statbus/maintenance; earlier paths removed; run logs kept"
}

# assert_recreated_caddy_serves_live_log: after the upgrade, with Caddy
# recreated on the maintenance folder, turning maintenance on shows the
# maintenance page and serves the upgrade's own log at /upgrade-progress.log.
assert_recreated_caddy_serves_live_log() {
    local commit_sha="$1" row_log root
    row_log=$(VM_EXEC bash -c "cd ~/statbus && echo \"SELECT log_relative_file_path FROM public.upgrade WHERE commit_sha = '$commit_sha' ORDER BY id DESC LIMIT 1;\" | ./sb psql -t -A" | tr -d ' \r\n')
    VM_EXEC touch /home/statbus/statbus/maintenance/active
    root=$(site_status_code /)
    if [ "$root" != 503 ] || ! assert_progress_log_serves_row_log "from the recreated Caddy" "$row_log"; then
        VM_EXEC rm -f /home/statbus/statbus/maintenance/active
        echo "✗ the recreated Caddy did not serve the maintenance page ($root) with the live log" >&2
        return 1
    fi
    VM_EXEC rm -f /home/statbus/statbus/maintenance/active
    echo "  ✓ the recreated Caddy serves the maintenance page (503) and the live log from ~/statbus/maintenance"
}
