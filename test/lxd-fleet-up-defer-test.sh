#!/usr/bin/env bash
# When the test server's security setup changed but a test run is active,
# up.sh defers the setup to a later start. That is the expected case, so the
# person reading it sees exactly one plain line, and the GitHub "::warning::"
# prefix appears only inside GitHub Actions, where it marks the run.
set -euo pipefail

REPO_ROOT=$(cd "$(dirname "$0")/.." && pwd)
SCRATCH_ROOT=${JCODE_SCRATCH_DIR:-$REPO_ROOT/tmp}
mkdir -p "$SCRATCH_ROOT"
work=$(mktemp -d "$SCRATCH_ROOT/lxd-fleet-defer.XXXXXX")
trap 'rm -rf "$work"' EXIT
fail=0

mkdir "$work/bin"
echo 'HCLOUD_TOKEN=test' > "$work/credentials"
cat > "$work/bin/hcloud" <<'EOF'
#!/usr/bin/env bash
case "$1 $2" in
  "server-type describe") echo '{"architecture": "x86"}' ;;
  "image describe") echo '{"id": 42}' ;;
  "server describe") echo '{"id":7,"labels":{"statbus-purpose":"lxd-fleet"},"server_type":{"name":"ccx33"},"image":{"id":42},"public_net":{"ipv4":{"ip":"192.0.2.7"}}}' ;;
  *) echo "hcloud stub: unexpected $*" >&2; exit 1 ;;
esac
EOF
# ssh: no marker for this setup.sh version, an earlier version's marker
# exists, root's key works, and the host lock finds a test run active.
cat > "$work/bin/ssh" <<'EOF'
#!/usr/bin/env bash
case "$*" in
  *"test -e /root/fleet-secured-"*) exit 1 ;;
  *"ls /root/fleet-secured-"*) exit 0 ;;
  *"flock -n /root/fleet-run.lock bash -c"*) exit 1 ;;
  *authorized_keys*) exit 0 ;;
esac
cat >/dev/null 2>&1 || true
EOF
chmod +x "$work/bin/hcloud" "$work/bin/ssh"

run_up() { # <GITHUB_ACTIONS value>
    HOME="$work" PATH="$work/bin:$PATH" STATBUS_CREDENTIALS_FILE="$work/credentials" GITHUB_ACTIONS="$1" \
        "$REPO_ROOT/ops/lxd-fleet/up.sh" 2>"$work/stderr" >"$work/stdout"
}

run_up false || { echo "FAIL up.sh exited non-zero when deferring"; cat "$work/stderr"; exit 1; }
if [ "$(wc -l < "$work/stderr" | tr -d ' ')" = 1 ] && grep -q '^The test server.s security setup changed' "$work/stderr"; then
    echo "PASS outside GitHub Actions the deferral is one plain line"
else
    echo "FAIL outside GitHub Actions stderr should be one plain line, got:"; sed 's/^/    /' "$work/stderr"; fail=1
fi
run_up true || { echo "FAIL up.sh exited non-zero when deferring"; exit 1; }
if [ "$(wc -l < "$work/stderr" | tr -d ' ')" = 1 ] && grep -q '^::warning::The test server.s security setup changed' "$work/stderr"; then
    echo "PASS inside GitHub Actions the deferral is one ::warning:: line"
else
    echo "FAIL inside GitHub Actions stderr should be one ::warning:: line, got:"; sed 's/^/    /' "$work/stderr"; fail=1
fi
[ "$(cat "$work/stdout")" = 192.0.2.7 ] && echo "PASS stdout is the host address" || { echo "FAIL stdout: $(cat "$work/stdout")"; fail=1; }
exit $fail
