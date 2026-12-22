#!/bin/bash
# Scenario: 0-happy-upgrade  (baseline — no failure injection)
# judge = <baseline release binary>, judged = <tagged candidate>
# Shape: standalone mode with supplied TLS certificate + prerelease channel.
# Class:                 N/A (baseline regression net for the happy path)
# Class kind:            N/A — no inject site fires
# Source forensics:      tmp/install-state-machine-forensics.md
#                        (the implicit complement to every failure scenario)
#
# Expected principled behavior:
#   The supervised, unattended upgrade path — install at an older
#   release → populate data → schedule upgrade to a tagged candidate → wait for
#   the upgrader unit's poll tick to dispatch + run
#   executeUpgrade → applyPostSwap to completion — must converge
#   to a healthy state with data intact. This is the BASELINE
#   regression net that catches any change that makes the normal
#   upgrade path break, independent of any failure-injection
#   scenario.
#
#   The unattended path differs from the inline `./sb install` path
#   used by scenarios 12+/15+/16+/17+/21+/22+/23+/24 in one
#   important way: the upgrader systemd unit dispatches the
#   upgrade against the supervised WatchdogSec + TimeoutStopSec
#   budgets. A regression in the unit's notify-protocol wiring
#   (e.g., a missed WATCHDOG=1 or READY=1) would show up here
#   first, even if the inline tests are all green.
#
# Trigger logic:
#   1. Require INSTALL_TARGET_TAG or select a release-shaped tag at HEAD.
#      An untagged HEAD refuses because this cross-version proof needs a tag.
#   2. Install the newest release baseline below that target via the legacy helper.
#      STATBUS-369 temporary exception: v2026.09.0 install.sh has no explicit
#      unattended config seam. Switch this baseline leg to install.sh FRESH
#      starting with the first stable release carrying STATBUS_ENV_CONFIG /
#      STATBUS_USERS_FILE support (its release tag is not assigned yet).
#      This cell does NOT yet prove autonomous /releases/latest selection.
#   3. Populate demo data and snapshot counts. The installed release binary stays
#      in place: it is the judge, and the tagged candidate is the judged target.
#   4. Register and schedule INSTALL_TARGET_TAG through the released binary.
#   5. Wait for the supervised service to complete the real upgrade hop.
#   6. Assert data, health, completion, and bounded restarts.
#
# Hetzner-runnability:
#   READY. No injection site needed. This is the baseline that all
#   other scenarios assume holds — if it fails, the upgrader's
#   notify protocol or the inline-vs-supervised dispatch path has
#   diverged.
#
# Usage:
#   INSTALL_VERSION=v2026.08.0 HCLOUD_LOCATION=fsn1 \
#     ./test/install-recovery/scenarios/0-happy-upgrade.sh \
#     statbus-recovery-0-happy-upgrade

set -euo pipefail

VM_NAME="${1:-statbus-recovery-0-happy-upgrade}"
# A released binary judges a prerelease candidate on an NSO standalone box.
# Its pre-provisioned certificate avoids public ACME and exercises real TLS.
HARNESS_DEPLOYMENT_MODE="${HARNESS_DEPLOYMENT_MODE:-standalone}"
HARNESS_UPGRADE_CHANNEL="${HARNESS_UPGRADE_CHANNEL:-prerelease}"
# HARNESS_VM_IMAGE only selects a Hetzner image (vm-bootstrap.sh); it has no
# effect under the LXD backend (STATBUS-425's run-smoke.sh), which always
# forks Ubuntu 26.04 guests regardless of this setting. Historically this
# scenario ran on a fleet that still had a 24.04 image in circulation; kept
# here only for a direct (non-LXD) Hetzner invocation. Callers that
# deliberately reuse this flow (currently HTTPS-only egress) retain the
# harness's Ubuntu 26.04 default even on Hetzner.
if [ "${HARNESS_HTTPS_ONLY_EGRESS:-0}" != "1" ]; then
    HARNESS_VM_IMAGE="ubuntu-24.04"
fi
UPGRADE_BUDGET_S="${UPGRADE_BUDGET_S:-900}"
# > tick interval (60s) + slack, times enough ticks to ride out a registry
# transient: verifyArtifacts retries every discovery cycle, so a ghcr 401/500
# storm costs WAITING lines here, not a red run (rc.05 died at 90s with
# last='building' while the storm was still active and all four images existed).
# Cold-start sized: rc.08's forensics proved the mechanism sound (all four
# images inspect OK from the VM) while the row stayed 'building' — a fresh
# box's FIRST verify pass grinds the entire discovered tag backlog (a pass
# that starts before our register cannot see our row; only a later pass
# flips it). 600s expired inside that first pass. 1500s covers the observed
# cold-start cost; liveness lines every 30s keep the wait visibly alive.
TICK_WAIT_S="${TICK_WAIT_S:-1500}"

LIB_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/lib"
REPO_ROOT="$(cd "$LIB_DIR/../../.." && pwd)"
source "$LIB_DIR/release-baseline.sh"
source "$LIB_DIR/candidate-ref.sh"
# A commit run of the ladder (INSTALL_TARGET_COMMIT) judges that commit at
# HEAD, upgraded from the runner's FROM (HARNESS_FROM_REF), registered and
# scheduled by SHA. Otherwise: an explicit environment pin wins. The default
# is computed at run time so this smoke never fossilises around an
# archaeological release.
UPGRADE_TARGET_REF=""
if [ -n "${INSTALL_TARGET_COMMIT:-}" ]; then
    resolve_commit_install_target "$REPO_ROOT" 0-happy-upgrade || exit 1
    [ -n "${INSTALL_VERSION:-}${HARNESS_FROM_REF:-}" ] || {
        echo "ERROR: 0-happy-upgrade on commit $INSTALL_TARGET_TAG needs FROM (HARNESS_FROM_REF or INSTALL_VERSION)" >&2
        exit 1
    }
    UPGRADE_TARGET_REF=$TARGET_SHA
else
TARGET_TAGS=$(git -C "$REPO_ROOT" tag --points-at HEAD | grep -E '^v[0-9]+\.[0-9]+\.[0-9]+(-rc\.[0-9]+)?$' || true)
if [ -z "${INSTALL_TARGET_TAG:-}" ]; then
    if [ -z "$TARGET_TAGS" ]; then
        echo "ERROR: 0-happy-upgrade cross-version proof needs a release-shaped tag at HEAD; local runs may pass INSTALL_TARGET_TAG explicitly" >&2
        exit 1
    fi
    INSTALL_TARGET_TAG=$(printf '%s\n' "$TARGET_TAGS" | select_release_baseline_from_tags v9999.99.999999)
fi
_release_tag_parts "$INSTALL_TARGET_TAG" >/dev/null || {
    echo "ERROR: INSTALL_TARGET_TAG '$INSTALL_TARGET_TAG' is not a release-shaped stable/RC tag" >&2
    exit 1
}
TARGET_SHA=$(git -C "$REPO_ROOT" rev-list -1 "$INSTALL_TARGET_TAG" 2>/dev/null) || {
    echo "ERROR: INSTALL_TARGET_TAG '$INSTALL_TARGET_TAG' is not present in the repository" >&2
    exit 1
}
HEAD_LOCAL=$(git -C "$REPO_ROOT" rev-parse HEAD)
if [ "$TARGET_SHA" != "$HEAD_LOCAL" ]; then
    echo "ERROR: INSTALL_TARGET_TAG '$INSTALL_TARGET_TAG' does not point at HEAD; cross-version proof must judge the candidate at HEAD" >&2
    exit 1
fi
UPGRADE_TARGET_REF=$INSTALL_TARGET_TAG
fi
INSTALL_VERSION="${INSTALL_VERSION:-$(select_release_baseline_from_repo "$REPO_ROOT" "$INSTALL_TARGET_TAG")}"
source "$LIB_DIR/vm-bootstrap.sh"
source "$LIB_DIR/data-helpers.sh"
source "$LIB_DIR/wedge-helpers.sh"
source "$LIB_DIR/assertions.sh"

trap 'rc=$?; cleanup_vm "$VM_NAME"; exit $rc' EXIT

echo "════════════════════════════════════════════════════════════════"
echo "  Scenario: 0-happy-upgrade  (baseline — supervised unattended path)"
echo "  Initial release: $INSTALL_VERSION → upgrade target: $INSTALL_TARGET_TAG"
echo "════════════════════════════════════════════════════════════════"

HEAD_SHA="$TARGET_SHA"
echo "  Tagged target: $INSTALL_TARGET_TAG ($HEAD_SHA)"

bootstrap_install_test_vm "$VM_NAME" "$INSTALL_VERSION"

if [ "${HARNESS_HTTPS_ONLY_EGRESS:-0}" = "1" ]; then
    apply_https_only_egress
fi

echo ""
echo "── initial install at $INSTALL_VERSION ──"
install_statbus_in_vm "$VM_NAME" "$INSTALL_VERSION"
if [ "${HARNESS_ASSERT_DISK_POLICY:-0}" = 1 ]; then
    # Fleet baseline predates the installer policy. An operator who saved the
    # chosen threshold before upgrade must retain it through the new binary's
    # automatic fixup and subsequent rerun.
    VM_EXEC bash -c 'cd ~/statbus && ./sb dotenv -f .env.config set STATBUS_DISK_MIN_GB 20 && ./sb dotenv -f .env.config set STATBUS_DISK_RECOMMENDED_GB 40'
    VM_EXEC bash -c 'mkdir -p "$HOME/statbus-backups"; docker info --format "Docker data: {{.DockerRootDir}}"; df -h "$(docker info --format "{{.DockerRootDir}}")" "$HOME/statbus-backups"'
fi
if [ "${HARNESS_HTTPS_ONLY_EGRESS:-0}" = "1" ]; then
    # Fail in seconds if the host OUTPUT rule refuses docker-proxy's new,
    # non-NATed host -> container-IP:80 connection.
    install_http_code=$(VM_EXEC curl --noproxy '*' --silent --output /dev/null --write-out '%{http_code}' \
        --connect-timeout 5 --max-time 30 http://127.0.0.1:80/rest/ || true)
    if [ "$install_http_code" = "000" ] || [ -z "$install_http_code" ]; then
        echo "✗ HTTPS-only policy refused the at-install docker-proxy health path (HTTP $install_http_code)" >&2
        exit 1
    fi
    echo "  ✓ at-install docker-proxy health path allowed (HTTP $install_http_code)"
fi
assert_health_passes "$VM_NAME"
assert_harness_https_passes "$VM_NAME"
assert_monitor_answers "$VM_NAME" "before the upgrade"

echo ""
echo "── populating demo data ──"
populate_with_demo_data "$VM_NAME"
DATA_SNAPSHOT=$(snapshot_demo_data_counts "$VM_NAME")
echo "  pre-upgrade data snapshot: $DATA_SNAPSHOT"
assert_demo_data_present "$VM_NAME"

# Verify upgrader unit is active before we start.
UNIT_STATE_BEFORE=$(VM_EXEC systemctl --user is-active "$(upgrade_unit_name)" 2>/dev/null | tr -d ' \r\n' || echo "?")
if [ "$UNIT_STATE_BEFORE" != "active" ]; then
    echo "✗ upgrader unit not active before upgrade trigger (state=$UNIT_STATE_BEFORE)" >&2
    exit 1
fi
echo "  ✓ upgrader unit active before trigger"

NRESTARTS_BASELINE=$(VM_EXEC systemctl --user show "$(upgrade_unit_name)" --property=NRestarts --value 2>/dev/null | tr -d ' \r\n' || echo "0")
echo "  baseline NRestarts: $NRESTARTS_BASELINE"

# ─────────────────────────────────────────────────────────────────────────
# Phase 3 — keep the installed release binary in place
#
# judge = the baseline release binary installed by the temporary legacy helper.
# judged = the tagged candidate at HEAD. No upload_sb_to_vm or checkout occurs:
# the released daemon performs the genuine preswap fetch, verification, and swap.
# ─────────────────────────────────────────────────────────────────────────
echo ""
echo "── keeping $INSTALL_VERSION binary as judge of $INSTALL_TARGET_TAG ──"

# ─────────────────────────────────────────────────────────────────────────
# Phase 4 — REGISTER the tagged candidate (the real post-086 path)
#
# The installed release binary drives register → ready → schedule. The target is
# a release-shaped tag, matching the operator and Norway prerelease hop.
# INTENTIONALLY NOT quiesced: the supervised upgrader claims the row.
# ─────────────────────────────────────────────────────────────────────────
echo ""
echo "── registering $INSTALL_TARGET_TAG as an upgrade candidate ──"
VM_EXEC bash -c "cd ~/statbus && ./sb upgrade register $UPGRADE_TARGET_REF 2>&1 | tail -20"

echo ""
echo "── waiting for the candidate to reach 'ready' (register → ready) ──"
wait_for_upgrade_candidate_ready "$VM_NAME" "$HEAD_SHA" "$TICK_WAIT_S"

# STATBUS-579: seed stale operational metadata before the real supervised
# upgrade. Its completed row and retention plan come from the product's genuine
# register/schedule/dispatch path. Same-family completed-RC retirement requires
# a real prior RC installation, as exercised by the Norway candidate hop.
VM_EXEC bash -c "cd ~/statbus && ./sb psql -v ON_ERROR_STOP=1 -c \"INSERT INTO public.system_info(key,value) VALUES ('install_last_error','579 stale failure'),('install_last_error_at','579 stale timestamp'),('install_last_bundle_path','579 stale bundle') ON CONFLICT(key) DO UPDATE SET value=EXCLUDED.value;\""

# ─────────────────────────────────────────────────────────────────────────
# Phase 5 — SCHEDULE the ready candidate (./sb upgrade schedule)
#
# Promotes the row to 'scheduled'; upgrade_notify_daemon_trigger fires NOTIFY
# upgrade_apply; the running (unquiesced) upgrader unit claims it and runs
# executeUpgrade → applyPostSwap. This is the genuine
# register→ready→schedule→service-runs→completed real path (criterion-8).
# ─────────────────────────────────────────────────────────────────────────
echo ""
start_maintenance_sampler
echo "── scheduling the upgrade (./sb upgrade schedule) ──"
VM_EXEC bash -c "cd ~/statbus && ./sb upgrade schedule $UPGRADE_TARGET_REF 2>&1 | tail -20"

# Wait for the row to transition to in_progress, then to a terminal state.
echo ""
echo "── waiting for upgrade to reach in_progress, then terminal state ──"
START_TS=$(date +%s)
SAW_IN_PROGRESS=0
FINAL_STATE=""

while true; do
    elapsed=$(( $(date +%s) - START_TS ))
    if [ "$elapsed" -ge "$UPGRADE_BUDGET_S" ]; then
        echo "✗ upgrade did not reach terminal state within ${UPGRADE_BUDGET_S}s" >&2
        VM_EXEC bash -c "cd ~/statbus && echo 'SELECT id, state, commit_sha, error FROM public.upgrade ORDER BY id DESC LIMIT 5;' | ./sb psql" >&2 || true
        exit 1
    fi
    STATE=$(VM_EXEC bash -c "cd ~/statbus && echo \"SELECT $UPGRADE_ROW_STATE_SQL FROM public.upgrade WHERE commit_sha = '$HEAD_SHA' ORDER BY id DESC LIMIT 1;\" | ./sb psql -t -A" 2>/dev/null | tr -d ' \r\n' || echo "?")
    case "$STATE" in
        in_progress)
            if [ "$SAW_IN_PROGRESS" = "0" ]; then
                echo "  ✓ upgrade in_progress (t+${elapsed}s)"
                SAW_IN_PROGRESS=1
            fi
            # STATBUS-588/541: the health reading stays public while the upgrade
            # runs; any answer but 200 or 503 (000 while Caddy restarts) means
            # the route was lost.
            MONITOR_DURING=$(monitor_status_code)
            case "$MONITOR_DURING" in
                200|503|000) ;;
                *) echo "✗ /monitor answered HTTP $MONITOR_DURING during the upgrade" >&2; exit 1 ;;
            esac
            ;;
        completed|failed|rolled_back)
            FINAL_STATE="$STATE"
            echo "  ✓ upgrade reached state='$STATE' (t+${elapsed}s)"
            break
            ;;
    esac
    if [ $((elapsed % 30)) -eq 0 ] && [ "$elapsed" -gt 0 ]; then
        echo "    [t+${elapsed}s] state=$STATE"
    fi
    sleep 5
done

# ─────────────────────────────────────────────────────────────────────────
# Phase 6 — assertions
#
# Happy path: state MUST be 'completed'. Anything else is a regression.
# ─────────────────────────────────────────────────────────────────────────
echo ""
echo "── convergence checks ──"

if [ "$FINAL_STATE" != "completed" ]; then
    echo "✗ happy-upgrade did NOT reach state='completed' (got '$FINAL_STATE')" >&2
    VM_EXEC bash -c "cd ~/statbus && echo \"SELECT id, state, error FROM public.upgrade WHERE commit_sha = '$HEAD_SHA' ORDER BY id DESC LIMIT 3;\" | ./sb psql" >&2 || true
    exit 1
fi
echo "  ✓ state='completed'"

# Bounded restarts. The normal upgrade should NOT have triggered any
# watchdog or start-timeout. STATBUS-527: the unit is still the OLD one here —
# state='completed' is written before the post-upgrade install and unit
# handover run — so this reads the same counter as the baseline. The exit-42
# handoff is the one designed restart inside the delta.
#
# Review F2: the handover may already have retired the old unit by the time we
# read this, and `systemctl show` on a not-found unit answers NRestarts=0 —
# a vacuous pass. Gate the bound on LoadState=loaded so it only runs while the
# old unit still exists; once it is gone, the new-unit bound below is the one
# that applies.
OLD_LOAD_NOW=$(VM_EXEC systemctl --user show "statbus-upgrade@statbus.service" --property=LoadState --value 2>/dev/null | tr -d ' \r\n' || echo "?")
if [ "$OLD_LOAD_NOW" = "loaded" ]; then
    NRESTARTS_OLD_FINAL=$(VM_EXEC systemctl --user show "statbus-upgrade@statbus.service" --property=NRestarts --value 2>/dev/null | tr -d ' \r\n' || echo "?")
    if [ "$NRESTARTS_OLD_FINAL" = "?" ]; then
        echo "  ⚠ could not read the old unit's NRestarts after the upgrade — INFRA error; skipping the old-unit bound" >&2
    else
        RESTART_DELTA=$((NRESTARTS_OLD_FINAL - NRESTARTS_BASELINE))
        echo "  NRestarts (old unit): baseline=$NRESTARTS_BASELINE final=$NRESTARTS_OLD_FINAL delta=$RESTART_DELTA"
        if [ "$RESTART_DELTA" -gt 2 ]; then
            echo "✗ NRestarts grew by $RESTART_DELTA during a happy upgrade — unit was unstable" >&2
            exit 1
        fi
        echo "  ✓ restart counter bounded"
    fi
elif [ "$OLD_LOAD_NOW" = "not-found" ]; then
    echo "  old unit already retired by the handover — the old-unit bound is covered by the new-unit bound below"
else
    echo "  ⚠ could not read the old unit's LoadState (got '$OLD_LOAD_NOW') — INFRA error; skipping the old-unit bound" >&2
fi


assert_demo_data_present "$VM_NAME"
assert_demo_data_counts_match_snapshot "$VM_NAME" "$DATA_SNAPSHOT"
assert_flag_file_absent "$VM_NAME"
assert_maintenance_samples
assert_no_orphan_backup "$VM_NAME"
assert_health_passes "$VM_NAME"
assert_harness_https_passes "$VM_NAME"
# STATBUS-392 AC5: the upgraded stack runs the published images (registry
# digests on every StatBus service image), never quietly built ones.
assert_service_images_pulled_from_registry "$VM_NAME"

# Poll the exact installed identity because the completed UPDATE precedes its
# finishing tail. Assert durable state, not the absence of a known log error.
echo ""
echo "── completed ledger finishing (STATBUS-579) ──"
LEDGER_READY=0
for _ in $(seq 1 30); do
    LEDGER_STATE=$(VM_EXEC bash -c "cd ~/statbus && ./sb psql -v ON_ERROR_STOP=1 -tA -c \"SELECT CASE WHEN (SELECT count(*) FROM public.upgrade WHERE commit_sha='$HEAD_SHA' AND state='completed')=1 AND (SELECT count(*) FROM public.system_info WHERE key IN ('install_last_error','install_last_error_at','install_last_bundle_path') AND value='')=3 AND (SELECT count(*) FROM public.upgrade_retention_plan('all',(SELECT id FROM public.upgrade WHERE commit_sha='$HEAD_SHA')))=0 THEN 'finished' ELSE 'pending' END;\"" | tr -d ' \r\n')
    if [ "$LEDGER_STATE" = "finished" ]; then
        LEDGER_READY=1
        break
    fi
    sleep 2
done
if [ "$LEDGER_READY" != 1 ]; then
    echo "✗ completed ledger finishing did not converge: $LEDGER_STATE" >&2
    VM_EXEC bash -c "cd ~/statbus && ./sb psql -c \"SELECT commit_sha,state,commit_version FROM public.upgrade ORDER BY id; SELECT key,value FROM public.system_info WHERE key IN ('install_last_error','install_last_error_at','install_last_bundle_path'); SELECT * FROM public.upgrade_retention_plan('all',(SELECT id FROM public.upgrade WHERE commit_sha='$HEAD_SHA'));\"" >&2 || true
    exit 1
fi
echo "  ✓ exact target completed, failure banner cleared and product retention plan settled"
if [ "${HARNESS_ASSERT_DISK_POLICY:-0}" = 1 ]; then
    POLICY=$(VM_EXEC bash -c 'cd ~/statbus && ./sb dotenv -f .env.config get STATBUS_DISK_MIN_GB && ./sb dotenv -f .env.config get STATBUS_DISK_RECOMMENDED_GB')
    [ "$POLICY" = $'20\n40' ] || { echo "disk policy changed across upgrade/fixup: $POLICY" >&2; exit 1; }
    VM_EXEC bash -c 'cd ~/statbus && ./sb install --non-interactive'
    POLICY=$(VM_EXEC bash -c 'cd ~/statbus && ./sb dotenv -f .env.config get STATBUS_DISK_MIN_GB && ./sb dotenv -f .env.config get STATBUS_DISK_RECOMMENDED_GB')
    [ "$POLICY" = $'20\n40' ] || { echo "disk policy changed on rerun: $POLICY" >&2; exit 1; }
    VM_EXEC bash -c 'mkdir -p "$HOME/statbus-upgrade-snapshots"; docker info --format "Docker data: {{.DockerRootDir}}"; df -h "$(docker info --format "{{.DockerRootDir}}")" "$HOME/statbus-upgrade-snapshots"'
fi

# ─────────────────────────────────────────────────────────────────────────
# STATBUS-527 AC9 — the unit rename landed: the box ends with exactly one
# upgrader unit, statbus-upgrader@, active and running the installed ./sb;
# statbus-upgrade@ is gone (no unit file, not loaded). The handover runs at
# the tail of the post-upgrade install, after state='completed', so poll for
# it rather than assuming it has already happened.
# ─────────────────────────────────────────────────────────────────────────
echo ""
echo "── upgrader unit rename (statbus-upgrade@ → statbus-upgrader@) ──"
MIGRATED=0
for _ in $(seq 1 24); do
    NEW_STATE=$(VM_EXEC systemctl --user is-active "statbus-upgrader@statbus.service" 2>/dev/null | tr -d ' \r\n' || echo "?")
    OLD_LOAD=$(VM_EXEC systemctl --user show "statbus-upgrade@statbus.service" --property=LoadState --value 2>/dev/null | tr -d ' \r\n' || echo "?")
    if [ "$NEW_STATE" = "active" ] && [ "$OLD_LOAD" = "not-found" ]; then
        MIGRATED=1
        break
    fi
    sleep 5
done
if [ "$MIGRATED" != 1 ]; then
    echo "✗ unit rename did not land: statbus-upgrader@ is '$NEW_STATE', statbus-upgrade@ LoadState='$OLD_LOAD'" >&2
    VM_EXEC bash -c "systemctl --user list-units 'statbus-*' --no-pager; journalctl --user -u 'statbus-upgrade@*' -u 'statbus-upgrader@*' --no-pager -n 60" >&2 || true
    exit 1
fi
echo "  ✓ statbus-upgrader@ is active; statbus-upgrade@ is not loaded"
VM_EXEC bash -c 'test ! -e ~/.config/systemd/user/statbus-upgrade@.service' \
    || { echo "✗ legacy unit file statbus-upgrade@.service still exists" >&2; exit 1; }
VM_EXEC bash -c 'test -e ~/.config/systemd/user/statbus-upgrader@.service' \
    || { echo "✗ unit file statbus-upgrader@.service missing" >&2; exit 1; }
echo "  ✓ exactly one unit file remains: statbus-upgrader@.service"
# The post-upgrade install, which ran by now (the unit rename is its tail),
# removed the paths earlier releases used for Caddy.
assert_only_maintenance_folder
assert_recreated_caddy_serves_live_log "$HEAD_SHA"
STATUS_OUT=$(VM_EXEC bash -c 'cd ~/statbus && ./sb upgrader status' 2>&1) \
    || { echo "✗ ./sb upgrader status failed: $STATUS_OUT" >&2; exit 1; }
echo "$STATUS_OUT" | sed 's/^/    /'
echo "$STATUS_OUT" | grep -q "runs the program on disk" \
    || { echo "✗ sb upgrader status does not confirm the upgrader runs the installed ./sb" >&2; exit 1; }
echo "  ✓ sb upgrader status reports the installed ./sb"

# The migrated unit starts at NRestarts=0; at most one restart is by design
# (the handover's first boot can lose the advisory lock to the exiting old
# daemon and is retried by Restart=always).
NRESTARTS_FINAL=$(VM_EXEC systemctl --user show "statbus-upgrader@statbus.service" --property=NRestarts --value 2>/dev/null | tr -d ' \r\n' || echo "?")
echo "  NRestarts (statbus-upgrader@): $NRESTARTS_FINAL"
if [ "$NRESTARTS_FINAL" = "?" ] || [ "$NRESTARTS_FINAL" -gt 2 ]; then
    echo "✗ NRestarts on the migrated unit is $NRESTARTS_FINAL — unit was unstable" >&2
    exit 1
fi
echo "  ✓ restart counter bounded on the migrated unit"

# STATBUS-574: the baseline release took its snapshot under ~/statbus-backups;
# the candidate moves the folder to ~/statbus-upgrade-snapshots once the
# upgrade marker is gone (post-upgrade install or the upgrader's next tick)
# and points the recorded snapshot paths there.
echo ""
echo "── upgrade snapshot folder (~/statbus-backups → ~/statbus-upgrade-snapshots) ──"
SNAPSHOTS_MOVED=0
for _ in $(seq 1 30); do
    if assert_upgrade_snapshots_moved "$VM_NAME" >/dev/null 2>&1; then
        SNAPSHOTS_MOVED=1
        break
    fi
    sleep 10
done
if [ "$SNAPSHOTS_MOVED" != 1 ]; then
    assert_upgrade_snapshots_moved "$VM_NAME" || true
    VM_EXEC bash -c "journalctl --user -u 'statbus-upgrader@*' --no-pager -n 40" >&2 || true
    exit 1
fi
assert_upgrade_snapshots_moved "$VM_NAME"

# STATBUS-588: on the upgraded box, the upgrader's maintenance marker makes every
# page answer with the maintenance page, /monitor keeps answering, and removing
# the marker brings the site back. This is the candidate's own proxy and config.
echo ""
echo "── maintenance page, /monitor and /metrics on the upgraded box ──"
assert_monitor_answers "$VM_NAME" "after the upgrade"
assert_metrics_match_monitor "after the upgrade"
assert_maintenance_page_serves "$VM_NAME"

echo ""
echo "PASS: 0-happy-upgrade (supervised unattended path completed cleanly; data intact; unit stable)"
