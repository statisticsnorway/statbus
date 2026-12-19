#!/usr/bin/env bash
# ops/lxd-fleet/up.sh prints the fleet host's address and nothing else on
# stdout: guest.sh and manual-box.sh capture it as LXD_HOST=root@$(up.sh).
# Its progress and the remote setup's output ('Storage pool ... created',
# apt, hardening) go to stderr, so a first ramp yields a usable address.
set -euo pipefail

REPO_ROOT=$(cd "$(dirname "$0")/.." && pwd)
SCRATCH_ROOT=${JCODE_SCRATCH_DIR:-$REPO_ROOT/tmp}
mkdir -p "$SCRATCH_ROOT"
work=$(mktemp -d "$SCRATCH_ROOT/lxd-fleet-up.XXXXXX")
trap 'rm -rf "$work"' EXIT

mkdir "$work/bin"
echo 'HCLOUD_TOKEN=test' > "$work/credentials"
# hcloud: the fleet box exists, labelled, on the current image.
cat > "$work/bin/hcloud" <<'EOF'
#!/usr/bin/env bash
case "$1 $2" in
  "server-type describe") echo '{"architecture": "x86"}' ;;
  "image describe") echo '{"id": 42}' ;;
  "server describe") echo '{"id":7,"labels":{"statbus-purpose":"lxd-fleet"},"server_type":{"name":"ccx33"},"image":{"id":42},"public_net":{"ipv4":{"ip":"192.0.2.7"}}}' ;;
  *) echo "hcloud stub: unexpected $*" >&2; exit 1 ;;
esac
EOF
# ssh: the remote setup speaks on stdout as LXD does on a first ramp; the
# security marker exists, so the security setup is not run.
cat > "$work/bin/ssh" <<'EOF'
#!/usr/bin/env bash
cat >/dev/null 2>&1 || true
echo "Storage pool statbus-test created"
echo "Network lxdbr0 created"
EOF
chmod +x "$work/bin/hcloud" "$work/bin/ssh"

# HOME: up.sh records the server it trusts under ~/.ssh; keep that in the
# scratch directory, not the operator's own.
out=$(HOME="$work" PATH="$work/bin:$PATH" STATBUS_CREDENTIALS_FILE="$work/credentials" \
    "$REPO_ROOT/ops/lxd-fleet/up.sh" 2>"$work/stderr")
printf 'stdout of up.sh:\n%s\n' "$out"
test "$out" = "192.0.2.7"
grep -q 'Storage pool statbus-test created' "$work/stderr"
echo "PASS: up.sh prints only the host address on stdout; the remote setup's output is on stderr"
