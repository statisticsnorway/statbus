#!/usr/bin/env bash
# 8mpx7a: the LXD test server is secured by setup.sh's own ssh-hardening,
# auto-updates and security-tools stages, so setup.sh carries the few options
# such a server needs and an ordinary StatBus server does not:
#   --ssh-login-account NAME  prove key login for NAME (root on the test
#                             server) instead of the StatBus service account,
#                             so ssh-hardening runs without service-account;
#   --ssh-max-startups SPEC   sshd's limit on logins in progress, wider for the
#                             many CI jobs that poll the test server;
#   --no-automatic-reboot     security updates, but never a reboot under jobs;
#   --no-statbus-ports        the firewall opens SSH only, not 80/443/5432;
#   --lxd-bridge NAME         the firewall lets LXD guests use the bridge for
#                             DHCP and DNS and reach the internet through it.
# Each option's default leaves an ordinary server exactly as before.
#
# Drives the script's real functions and main() with a recording ufw and a
# fake ip, so it proves behaviour, not wording.
# Point STATBUS_SETUP_SCRIPT at an older copy to see the red half.
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/../../.." && pwd)"
SCRIPT="${STATBUS_SETUP_SCRIPT:-$ROOT/ops/setup-ubuntu-lts.sh}"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
fail=0
pass() { echo "PASS $1"; }
nope() { echo "FAIL $1"; fail=1; }

mkdir -p "$WORK/bin"
cat > "$WORK/bin/ufw" <<'FAKE'
#!/usr/bin/env bash
[ "${1:-}" = status ] && exit 0
printf '%s\n' "$*" >> "$UFW_LOG"
FAKE
# ip route get: the default route leaves through eth0.
cat > "$WORK/bin/ip" <<'FAKE'
#!/usr/bin/env bash
case "$*" in
    "-4 route get"*) echo "1.1.1.1 via 172.31.1.1 dev eth0 src 192.0.2.7 uid 0" ;;
    "link show"*) exit 0 ;;
esac
FAKE
chmod +x "$WORK/bin/ufw" "$WORK/bin/ip"
export UFW_LOG="$WORK/ufw.log"

# in_setup <env assignments...> -- <shell code>: runs code with the script
# sourced and the given variables set, in a subshell.
in_setup() {
    local assigns=()
    while [[ $1 != -- ]]; do assigns+=("$1"); shift; done
    shift
    (
        unset SSH_LOGIN_ACCOUNT SSH_MAX_STARTUPS AUTOMATIC_REBOOT FIREWALL_STATBUS_PORTS FIREWALL_LXD_BRIDGE
        PATH="$WORK/bin:$PATH"
        # shellcheck source=/dev/null
        source "$SCRIPT"
        log() { :; }; log_success() { :; }
        for a in "${assigns[@]}"; do export "${a?}"; done
        eval "$1"
    )
}

# 1. sshd's MaxStartups is set only when asked for.
conf="$(in_setup -- 'sshd_hardening_config' 2>&1)"
if grep -q '^PermitRootLogin prohibit-password' <<<"$conf" && ! grep -q MaxStartups <<<"$conf"; then
    pass "default SSH hardening is key-only and leaves MaxStartups at sshd's default"
else
    nope "default SSH hardening config is wrong: $conf"
fi
conf="$(in_setup SSH_MAX_STARTUPS=30:30:100 -- 'sshd_hardening_config' 2>&1)"
if grep -qx 'MaxStartups 30:30:100' <<<"$conf" && grep -q '^PasswordAuthentication no' <<<"$conf"; then
    pass "--ssh-max-startups writes MaxStartups 30:30:100 beside the key-only settings"
else
    nope "SSH_MAX_STARTUPS=30:30:100 did not reach the config: $conf"
fi

# 2. Automatic reboot is on by default and off when asked.
conf="$(in_setup -- 'unattended_upgrades_config' 2>&1)"
if grep -q '^Unattended-Upgrade::Automatic-Reboot "true";' <<<"$conf"; then
    pass "automatic reboot stays on by default"
else
    nope "default unattended-upgrades config does not reboot: $conf"
fi
conf="$(in_setup AUTOMATIC_REBOOT=false -- 'unattended_upgrades_config' 2>&1)"
if grep -q '^Unattended-Upgrade::Automatic-Reboot "false";' <<<"$conf" \
    && ! grep -q 'Automatic-Reboot-Time' <<<"$conf" \
    && grep -q -- '-security";' <<<"$conf"; then
    pass "--no-automatic-reboot keeps security updates and turns reboot off"
else
    nope "AUTOMATIC_REBOOT=false config is wrong: $conf"
fi

# 3. The StatBus service ports open by default, not with --no-statbus-ports.
: > "$UFW_LOG"; in_setup -- 'ufw_allow_service_ports' >/dev/null 2>&1
if [[ "$(grep -cE '^allow (80|443|5432)/tcp' "$UFW_LOG")" == 3 ]]; then
    pass "HTTP, HTTPS and PostgreSQL are opened by default"
else
    nope "default service ports: $(paste -sd ';' "$UFW_LOG")"
fi
: > "$UFW_LOG"; in_setup FIREWALL_STATBUS_PORTS=false -- 'ufw_allow_service_ports' >/dev/null 2>&1
if [[ ! -s "$UFW_LOG" ]]; then
    pass "--no-statbus-ports opens no service port"
else
    nope "FIREWALL_STATBUS_PORTS=false still opened: $(paste -sd ';' "$UFW_LOG")"
fi

# 4. The LXD bridge rules come only with --lxd-bridge.
: > "$UFW_LOG"; in_setup -- 'ufw_allow_lxd_bridge' >/dev/null 2>&1
if [[ ! -s "$UFW_LOG" ]]; then
    pass "no bridge rules without --lxd-bridge"
else
    nope "bridge rules without a bridge: $(paste -sd ';' "$UFW_LOG")"
fi
: > "$UFW_LOG"; in_setup FIREWALL_LXD_BRIDGE=lxdbr0 -- 'ufw_allow_lxd_bridge' >/dev/null 2>&1
if grep -q '^allow in on lxdbr0' "$UFW_LOG" && grep -q '^route allow in on lxdbr0 out on eth0' "$UFW_LOG"; then
    pass "--lxd-bridge lxdbr0 lets guests in on the bridge and out through eth0"
else
    nope "bridge rules: $(paste -sd ';' "$UFW_LOG")"
fi

# 5. main parses the options, and --ssh-login-account lets ssh-hardening run
# without service-account.
run_main() {
    in_setup -- '
        unset SUDO_USER SKIP_STAGES ONLY_STAGES
        REBOOT_REQUIRED_FILE='"$WORK"'/reboot-required
        show_banner() { :; }; check_prerequisites() { :; }; setup_env() { :; }
        configure_server_fqdn() { :; }; print_run_summary() { :; }
        for fn in $(declare -F | awk "/ stage_/ {print \$3}"); do
            [[ $fn == stage_header || $fn == stage_outcome || $fn == stage_done_line || $fn == stage_selected ]] && continue
            eval "$fn() { echo \"ran $fn login=\${SSH_LOGIN_ACCOUNT:-} startups=\${SSH_MAX_STARTUPS:-} reboot=\${AUTOMATIC_REBOOT:-} ports=\${FIREWALL_STATBUS_PORTS:-} bridge=\${FIREWALL_LXD_BRIDGE:-}\"; }"
        done
        main --non-interactive '"$*"'
    ' 2>&1
}
out="$(run_main '--only-stages "ssh-hardening auto-updates security-tools" --ssh-login-account root --ssh-max-startups 30:30:100 --no-automatic-reboot --no-statbus-ports --lxd-bridge lxdbr0')"
expect="login=root startups=30:30:100 reboot=false ports=false bridge=lxdbr0"
if [[ "$(grep -c "^ran stage_.* $expect\$" <<<"$out")" == 3 ]] && ! grep -q 'ran stage_service_account' <<<"$out"; then
    pass "the test server's command line runs the three security stages with every option set"
else
    nope "the test server's command line: $out"
fi
out="$(run_main '--only-stages "ssh-hardening"')"
if grep -q 'requires service-account' <<<"$out" && ! grep -q '^ran ' <<<"$out"; then
    pass "without --ssh-login-account, ssh-hardening still requires service-account"
else
    nope "ssh-hardening alone without a login account: $out"
fi

exit $fail
