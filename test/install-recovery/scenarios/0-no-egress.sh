#!/bin/bash
# Scenario: 0-no-egress
# LXD_START=installed-candidate
#
# Plain goal: a server that loses all internet access reports so on Check for
# upgrades and on a scheduled upgrade, never wedges, lets one ./sb install run
# clear a scheduled upgrade, and upgrades normally once the internet returns.
# Task ck1crs (owner report 2026-12-02: after cutting internet, Check crashed
# the upgrader, ./sb install refused, an upgrade later started by itself and the
# next upgrade showed an old log).
#
# Shape, on the installed candidate (its upgrader is the one judged):
#   for each cut in REJECT (fast refusal) and DROP (silent, connect hangs):
#     cut all public egress (loopback and private destinations stay open, so
#       Docker keeps working; on Hetzner DNS uses public resolvers and is cut
#       too, as on a server whose administrator cut all internet access);
#     Check -> system_info upgrade_last_discover_error starts 'cannot reach
#       github.com', the upgrader stays active with NRestarts unchanged;
#     schedule the candidate --recreate -> the row fails within ~30 s with an
#       error starting 'Not started: cannot reach';
#     ./sb install with the upgrader running -> exit 0 in one run, upgrader
#       active (the owner's refused install);
#     stop the upgrader, schedule it again (it stays scheduled), run
#       ./sb install -> exit 0 in one run; the row (the installed version's
#       own) ends completed with recreate cleared, and upgrade_state_log
#       shows scheduled -> completed by ./sb install;
#     restore egress; Check -> a new discovery time and the error key gone.
#   Online: schedule the candidate --recreate -> completed, with a new log file
#   of its own that exists on disk.
# Throughout: no row reaches in_progress except the final online schedule.
#
# The upgrader is stopped before the second schedule so the row is still
# scheduled when ./sb install looks (a running upgrader fails it at once,
# which the first schedule already proves).
#
# Usage:
#   ./test/install-recovery/scenarios/0-no-egress.sh <vm_name>
# Optional env:
#   NO_EGRESS_MODES="reject drop"   cut variants, in order
#   KEEP_VM=1                       leave the VM running on failure

set -euo pipefail

VM_NAME="${1:-statbus-recovery-0-no-egress}"
HARNESS_DEPLOYMENT_MODE=standalone
HARNESS_UPGRADE_CHANNEL=stable
NO_EGRESS_MODES="${NO_EGRESS_MODES:-reject drop}"
UNIT="statbus-upgrader@statbus.service"

LIB_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/lib"
REPO_ROOT="$(cd "$LIB_DIR/../../.." && pwd)"
source "$LIB_DIR/release-baseline.sh"
source "$LIB_DIR/candidate-ref.sh"
if [ -n "${INSTALL_TARGET_COMMIT:-}" ]; then
    resolve_commit_install_target "$REPO_ROOT" 0-no-egress || exit 1
else
    TARGET_TAGS=$(git -C "$REPO_ROOT" tag --points-at HEAD | grep -E '^v[0-9]+\.[0-9]+\.[0-9]+(-rc\.[0-9]+)?$' || true)
    INSTALL_TARGET_TAG="${INSTALL_TARGET_TAG:-$(printf '%s\n' "$TARGET_TAGS" | select_release_baseline_from_tags v9999.99.999999)}"
    _release_tag_parts "$INSTALL_TARGET_TAG" >/dev/null || {
        echo "ERROR: 0-no-egress needs a release-shaped INSTALL_TARGET_TAG at HEAD (or INSTALL_TARGET_COMMIT)" >&2
        exit 1
    }
    TARGET_SHA=$(git -C "$REPO_ROOT" rev-parse "${INSTALL_TARGET_TAG}^{commit}")
    [ "$TARGET_SHA" = "$(git -C "$REPO_ROOT" rev-parse HEAD)" ] || { echo 'ERROR: candidate tag must point at HEAD' >&2; exit 1; }
fi
source "$LIB_DIR/vm-bootstrap.sh"
source "$LIB_DIR/assertions.sh"

trap 'rc=$?; VM_ROOT_EXEC nft delete table inet statbus_no_egress >/dev/null 2>&1 || true; cleanup_vm "$VM_NAME"; exit $rc' EXIT

fail() { echo "✗ $*" >&2; rows >&2 || true; exit 1; }
q() { VM_EXEC bash -c "cd ~/statbus && ./sb psql -X -v ON_ERROR_STOP=1 -t -A -c \"$1\"" | tr -d '\r'; }
rows() { VM_EXEC bash -c "cd ~/statbus && ./sb psql -X -c 'SELECT id, state, recreate, left(error, 90) AS error, log_relative_file_path FROM public.upgrade ORDER BY id DESC LIMIT 5;'"; }
nrestarts() { VM_EXEC systemctl --user show "$UNIT" --property=NRestarts --value | tr -d ' \r\n'; }
active() { VM_EXEC systemctl --user is-active "$UNIT" 2>/dev/null | tr -d ' \r\n' || true; }
# ./sb install returns while the restarted unit is still activating (its
# READY=1 follows startup checks by a few seconds). Wait for it, bounded.
wait_active() {
    local i
    for i in $(seq 1 30); do [ "$(active)" = active ] && return 0; sleep 2; done
    return 1
}
row_field() { q "SELECT $1 FROM public.upgrade WHERE commit_sha = '$TARGET_SHA'"; }
in_progress_count() { q "SELECT count(*) FROM public.upgrade_state_log WHERE new_state = 'in_progress' AND id > $LOG_T0"; }
discover_at() { q "SELECT coalesce((SELECT value FROM public.system_info WHERE key = 'upgrade_last_discover_at'), '')"; }
discover_error() { q "SELECT coalesce((SELECT value FROM public.system_info WHERE key = 'upgrade_last_discover_error'), '<absent>')"; }
# The operator's repair on a server without internet: the installed ./sb,
# not install.sh, which downloads the release first.
install_rerun() {
    VM_EXEC bash -c 'cd ~/statbus && ./sb install --non-interactive'
}

cut_egress() {
    local verdict=$1 probe_rc expect
    echo "── cutting all public egress ($verdict) ──"
    VM_ROOT_EXEC nft delete table inet statbus_no_egress >/dev/null 2>&1 || true
    VM_ROOT_EXEC nft add table inet statbus_no_egress
    local chain
    for chain in output forward; do
        VM_ROOT_EXEC nft "add chain inet statbus_no_egress $chain { type filter hook $chain priority 0; policy accept; }"
        # Replies on connections the harness already holds (SSH on Hetzner).
        VM_ROOT_EXEC nft add rule inet statbus_no_egress "$chain" ct state established,related accept
        VM_ROOT_EXEC nft add rule inet statbus_no_egress "$chain" ip daddr '{ 10.0.0.0/8, 127.0.0.0/8, 172.16.0.0/12, 192.168.0.0/16 }' accept
        VM_ROOT_EXEC nft add rule inet statbus_no_egress "$chain" ip6 daddr '{ ::1, fc00::/7, fe80::/10 }' accept
        if [ "$verdict" = reject ]; then
            # A TCP reset reaches the local socket as a refused connection;
            # other protocols get the ICMP refusal.
            VM_ROOT_EXEC nft add rule inet statbus_no_egress "$chain" meta l4proto tcp reject with tcp reset
        fi
        VM_ROOT_EXEC nft add rule inet statbus_no_egress "$chain" "$verdict"
    done
    VM_EXEC curl -sS --connect-timeout 5 --max-time 8 -o /dev/null https://github.com >/dev/null 2>&1 && probe_rc=0 || probe_rc=$?
    # DNS goes to public resolvers on Hetzner, so the cut takes name
    # resolution too: curl fails resolving (6, or 28 while the resolver
    # retries) or connecting (7, 28). Any of these proves github.com is cut off.
    expect="6 7 28"
    if ! [[ " $expect " == *" $probe_rc "* ]]; then
        VM_ROOT_EXEC nft list ruleset >&2 || true
        VM_EXEC curl -v --connect-timeout 5 --max-time 8 -o /dev/null https://github.com >&2 || true
        fail "egress cut ($verdict): curl https://github.com rc=$probe_rc, expected one of $expect"
    fi
    echo "  ✓ https://github.com unreachable (curl rc=$probe_rc)"
}

restore_egress() {
    echo "── restoring egress ──"
    VM_ROOT_EXEC nft delete table inet statbus_no_egress
    VM_EXEC curl -sS --connect-timeout 10 --max-time 20 -o /dev/null https://github.com || fail "github.com unreachable after restoring egress"
    echo "  ✓ https://github.com reachable"
}

# Check for upgrades, exactly as the page does (upgrade_request_check), then
# wait for the upgrader to stamp a new discovery time.
check_for_upgrades() {
    local before=$1 budget=$2 start now
    q "SELECT public.upgrade_request_check()" >/dev/null
    start=$(date +%s)
    while :; do
        now=$(discover_at)
        [ -n "$now" ] && [ "$now" != "$before" ] && return 0
        [ $(( $(date +%s) - start )) -ge "$budget" ] && fail "Check for upgrades: upgrade_last_discover_at did not advance within ${budget}s (was '$before', now '$now')"
        sleep 3
    done
}

wait_row_state() {
    local want=$1 budget=$2 start state
    start=$(date +%s)
    while :; do
        # The database restarts during a recreate; an unanswered poll is not a state.
        state=$(row_field "state::text" 2>/dev/null) || state='?'
        [ "$state" = "$want" ] && return 0
        [ $(( $(date +%s) - start )) -ge "$budget" ] && fail "row for $TARGET_SHA is '$state', expected '$want' within ${budget}s"
        sleep 2
    done
}

echo "════════════════════════════════════════════════════════════════"
echo "  Scenario: 0-no-egress (candidate $INSTALL_TARGET_TAG, cuts: $NO_EGRESS_MODES)"
echo "════════════════════════════════════════════════════════════════"

bootstrap_install_test_vm "$VM_NAME" "$INSTALL_TARGET_TAG"
install_statbus_at_sha "$VM_NAME" "$TARGET_SHA" "$INSTALL_TARGET_TAG"
assert_health_passes "$VM_NAME"
[ "$(active)" = active ] || fail "upgrader not active after install"

INSTALL_LOG=$(row_field "coalesce(log_relative_file_path, '')")
LOG_T0=$(q "SELECT coalesce(max(id), 0) FROM public.upgrade_state_log")
echo "  install row log: '$INSTALL_LOG'; state log high-water mark $LOG_T0"

for mode in $NO_EGRESS_MODES; do
    echo ""
    echo "════ offline, $mode ════"
    cut_egress "$mode"
    R0=$(nrestarts)

    echo "── Check for upgrades while offline ──"
    check_for_upgrades "$(discover_at)" 150
    ERR=$(discover_error)
    case "$ERR" in 'cannot reach github.com:'*) ;; *) fail "upgrade_last_discover_error is '$ERR', expected 'cannot reach github.com...'" ;; esac
    echo "  ✓ upgrade_last_discover_error: $ERR"
    [ "$(active)" = active ] || fail "upgrader not active after offline Check"
    [ "$(nrestarts)" = "$R0" ] || fail "upgrader restarted during offline Check (NRestarts $R0 -> $(nrestarts))"
    echo "  ✓ upgrader active, NRestarts $R0 unchanged"

    echo "── schedule the candidate while offline ──"
    VM_EXEC bash -c "cd ~/statbus && ./sb upgrade schedule $TARGET_SHA --recreate --operator 0-no-egress 2>&1 | tail -5"
    wait_row_state failed 45
    ERR=$(row_field "coalesce(error, '')")
    case "$ERR" in 'Not started: cannot reach '*) ;; *) fail "failed row error is '$ERR', expected 'Not started: cannot reach...'" ;; esac
    echo "  ✓ row failed fast: $ERR"
    [ "$(active)" = active ] || fail "upgrader not active after the offline schedule"
    [ "$(nrestarts)" = "$R0" ] || fail "upgrader restarted after the offline schedule"

    # The owner's step 6: ./sb install with the upgrader running, right after
    # a schedule while offline. One run, exit 0, upgrader active afterwards.
    echo "── ./sb install with the upgrader running, offline ──"
    INSTALL_OUT=$(mktemp)
    install_rerun >"$INSTALL_OUT" 2>&1 || { cat "$INSTALL_OUT" >&2; fail "./sb install offline with the upgrader running did not exit 0 in one run"; }
    rm -f "$INSTALL_OUT"
    wait_active || fail "upgrader not active within 60s after ./sb install with the upgrader running (is-active: $(active))"
    echo "  ✓ ./sb install exit 0 with the upgrader running; upgrader active"

    echo "── schedule again with the upgrader stopped, then one ./sb install ──"
    VM_EXEC systemctl --user stop "$UNIT"
    VM_EXEC bash -c "cd ~/statbus && ./sb upgrade schedule $TARGET_SHA --recreate --operator 0-no-egress 2>&1 | tail -5"
    [ "$(row_field "state::text")" = scheduled ] || fail "second offline schedule did not leave the row scheduled"
    INSTALL_OUT=$(mktemp)
    install_rerun >"$INSTALL_OUT" 2>&1 || { cat "$INSTALL_OUT" >&2; fail "./sb install offline did not exit 0 in one run"; }
    rm -f "$INSTALL_OUT"
    # The scheduled row is the installed version's own row (one row per
    # commit): the install did not run the recreate, so the row ends
    # completed with recreate cleared, and the state log shows
    # scheduled -> completed by ./sb install.
    [ "$(row_field "state::text")" = completed ] || fail "./sb install left the scheduled row '$(row_field "state::text")', expected completed"
    [ "$(row_field "recreate::text")" = false ] || fail "the unrun scheduled recreate kept recreate=true"
    BY=$(q "SELECT coalesce(actor, '<none>') FROM public.upgrade_state_log l JOIN public.upgrade u ON u.id = l.upgrade_id WHERE u.commit_sha = '$TARGET_SHA' AND l.id > $LOG_T0 AND l.old_state = 'scheduled' AND l.new_state = 'completed' ORDER BY l.id DESC LIMIT 1")
    [ "$BY" = './sb install (repair)' ] || fail "state log scheduled -> completed actor is '$BY', expected './sb install (repair)'"
    echo "  ✓ ./sb install exit 0; the unrun recreate ended completed, recreate=false, logged scheduled -> completed by ./sb install"
    wait_active || fail "upgrader not active within 60s after ./sb install (is-active: $(active))"
    [ "$(in_progress_count)" = 0 ] || fail "a row reached in_progress while offline"

    restore_egress
    echo "── Check for upgrades online ──"
    check_for_upgrades "$(discover_at)" 150
    ERR=$(discover_error)
    [ "$ERR" = '<absent>' ] || fail "upgrade_last_discover_error still present online: '$ERR'"
    # A discovery that stamped a new time and left no error reached GitHub.
    # The candidate is the newest release, so there is nothing newer to list.
    echo "  ✓ discovery ran online and its error key is gone"
    sleep 20
    [ "$(in_progress_count)" = 0 ] || fail "an upgrade started by itself after the network returned"
    echo "  ✓ nothing started by itself"
done

echo ""
echo "════ online upgrade (recreate of the candidate) ════"
VM_EXEC bash -c "cd ~/statbus && ./sb upgrade schedule $TARGET_SHA --recreate --operator 0-no-egress 2>&1 | tail -5"
wait_row_state completed 1200
FINAL_LOG=$(row_field "coalesce(log_relative_file_path, '')")
[ -n "$FINAL_LOG" ] && [ "$FINAL_LOG" != "$INSTALL_LOG" ] || fail "upgrade log '$FINAL_LOG' is not its own (install log '$INSTALL_LOG')"
VM_EXEC bash -c "cd ~/statbus && test -s 'tmp/upgrade-logs/$FINAL_LOG'" || fail "upgrade log tmp/upgrade-logs/$FINAL_LOG is missing or empty"
echo "  ✓ completed with its own log: $FINAL_LOG"
[ "$(in_progress_count)" = 1 ] || fail "expected exactly one in_progress transition (the online schedule), saw $(in_progress_count)"
echo "  ✓ only the scheduled upgrade ran"

assert_health_passes "$VM_NAME"
assert_systemd_active "$VM_NAME"
rows

echo ""
echo "PASS: 0-no-egress"
