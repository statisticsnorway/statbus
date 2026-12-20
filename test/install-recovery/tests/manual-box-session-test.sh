#!/usr/bin/env bash
# The manual box keeps its shell in a tmux session on the box, logged there to
# ~/manual-box-session.log, so a dropped connection loses neither the shell
# nor its output. The laptop copy tmp/<name>-session.log is refreshed from the
# box after every ssh exit and by 'status' and 'log'. Doubles: hcloud describes
# the labelled box; ssh plays the box: the interactive login appends output to
# the box's log and then drops (exit 255), 'cat' of the log prints it.
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/../../.." && pwd)"
work="$(mktemp -d "${TMPDIR:-/tmp}/manual-box-session.XXXXXX")"
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/ops" "$work/bin" "$work/box"
cp "$ROOT/ops/manual-box.sh" "$work/ops/"
echo 'HCLOUD_TOKEN=test-token-not-a-secret' > "$work/creds"

cat > "$work/bin/hcloud" <<'EOF'
#!/usr/bin/env bash
[ "$1 $2" = "server describe" ] || { echo "hcloud double: unexpected $*" >&2; exit 64; }
echo '{"labels":{"statbus-purpose":"manual-box"},"public_net":{"ipv4":{"ip":"192.0.2.1"}},"created":"2026-12-20"}'
EOF
cat > "$work/bin/ssh" <<EOF
#!/usr/bin/env bash
remote="\${!#}"
case "\$remote" in
*'tmux'*'attach'*)
    printf '%s\n' "\$*" > "$work/login-args"
    printf 'ubuntu@box:~\$ sudo ./install.sh\nstill running while the laptop was away\n' >> "$work/box/log"
    exit 255 ;;
*manual-box-session.log*) cat "$work/box/log" 2>/dev/null ;;
true) exit 0 ;;
*) echo "ssh double: unexpected \$*" >&2; exit 64 ;;
esac
EOF
chmod +x "$work/bin/hcloud" "$work/bin/ssh"

box() { env -u TMUX MANUAL_BOX_ON=hetzner MANUAL_BOX_NAME=trial PATH="$work/bin:$PATH" STATBUS_CREDENTIALS_FILE="$work/creds" bash "$work/ops/manual-box.sh" "$@" 2>&1; }
laptop_log="$work/tmp/trial-session.log"
fail=0
check() { local what=$1; shift; if "$@"; then echo "PASS $what"; else echo "FAIL $what"; fail=1; fi; }

box ssh > "$work/ssh.out"; rc=$?
check "ssh reports the dropped connection's exit status (got $rc)" [ "$rc" -eq 255 ]
check "the login asks the box for a terminal to attach its tmux session" grep -q -- ' -t ' "$work/login-args" 2>/dev/null
check "after ssh exits the laptop log is the box's log, with output from while disconnected" cmp -s "$work/box/log" "$laptop_log"

printf 'finished after the drop\n' >> "$work/box/log"
out="$(box log)"
check "'log' refreshes the laptop copy and prints it" [ "$out" = "$(cat "$work/box/log")" ]

printf 'one more line\n' >> "$work/box/log"
status="$(box status)"
check "'status' refreshes the laptop log" cmp -s "$work/box/log" "$laptop_log"
check "'status' names the session log and the log command" grep -qxF "Session log:  $laptop_log   (ops/manual-box.sh log prints it)" <<<"$status"

if [ "$fail" -ne 0 ]; then
    sed 's/^/    /' "$work/ssh.out"; printf '%s\n' "$status" | sed 's/^/    /'
    echo "manual-box session test: FAIL"; exit 1
fi
echo "manual-box session test: PASS"
