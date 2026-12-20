#!/bin/bash
# Static guard: every detached/background VM launcher must log to a file and
# register that file with the shared harness manifest. No VM, Docker or DB.
set -euo pipefail

TEST_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
HARNESS_DIR="$(cd "$TEST_DIR/.." && pwd)"

python3 - "$HARNESS_DIR" <<'PY'
from pathlib import Path
import re
import sys

root = Path(sys.argv[1])
files = sorted((root / "lib").glob("*.sh"))
files += sorted((root / "scenarios").glob("*.sh"))
files += sorted((root / "arcs").glob("*.sh"))
launch_re = re.compile(r"\b(?:tmux\s+new-session|nohup)\b")
background_re = re.compile(r"(?<!&)&\s*$")
log_write_re = re.compile(r">\s*(?:[\"']?)([^\s\"']*\.log)\b")
launch_output_re = re.compile(r">\s*(?:[\"']?)(?:[^\s\"']*\.log|\$[A-Za-z_][A-Za-z0-9_]*)")
failures = []
launches = []

# Reuse heredoc body scope for background operators. cat-built scripts are
# conservatively checked too, including the WEDGE scripts sent over SSH stdin.
# tmux/nohup remain checked even when their remote quoting spans several lines.
background_script_re = re.compile(
    r"^[ \t]*(?:VM_SCRIPT_INLINE|cat)\b[^\n]*<<[ \t]*['\"]?(\w+)['\"]?\n(.*?)^\1[ \t]*$",
    re.MULTILINE | re.DOTALL,
)

for path in files:
    text = path.read_text()
    lines = text.splitlines()
    script_lines = set()
    for script in background_script_re.finditer(text):
        start = text.count("\n", 0, script.start(2))
        script_lines.update(range(start, start + script.group(2).count("\n")))
    for index, line in enumerate(lines):
        if (not launch_re.search(line) and not background_re.search(line)) or line.lstrip().startswith("#"):
            continue
        if (background_re.search(line) and not launch_re.search(line)
                and index not in script_lines
                and not re.match(r"\s*VM_(?:ROOT_)?EXEC\s+bash\s+-c\s", line)
                and "arc_install_dispatch_with_inject" not in line):
            # Host stdout is retained by the caller, not the guest manifest.
            continue
        launches.append(f"{path.relative_to(root)}:{index + 1}")
        if "arc_install_dispatch_with_inject" in line:
            helper = (root / "lib/arc-helpers.sh").read_text()
            if "harness_register_log arc-install-dispatch" not in helper:
                failures.append(f"{path.relative_to(root)}:{index + 1}: shared dispatch helper does not register its log")
            continue
        nearby = "\n".join(lines[max(0, index - 40):min(len(lines), index + 12)])
        if not launch_output_re.search(nearby):
            failures.append(f"{path.relative_to(root)}:{index + 1}: process launch has no .log redirection")
            continue
        if "harness_register_log" not in nearby:
            failures.append(f"{path.relative_to(root)}:{index + 1}: .log is not registered near its process launch")

# Foreground guest payloads also write logs. Outer-shell redirects are host
# artifacts, collected locally, and must not enter the guest manifest.
inline_script_re = re.compile(
    r"^[ \t]*VM_SCRIPT_INLINE[^\n]*<<['\"]?(\w+)['\"]?\n(.*?)^\1[ \t]*$",
    re.MULTILINE | re.DOTALL,
)
for directory in (root / "scenarios", root / "arcs"):
    for path in sorted(directory.glob("*.sh")):
        text = path.read_text()
        lines = text.splitlines()
        guest_lines = set()
        for script in inline_script_re.finditer(text):
            start = text.count("\n", 0, script.start(2))
            guest_lines.update(range(start, start + script.group(2).count("\n")))
        for index, line in enumerate(lines):
            if index not in guest_lines and not re.match(r"\s*VM_(?:ROOT_)?EXEC\s+bash\s+-c\s", line):
                continue
            if line.lstrip().startswith("#") or not log_write_re.search(line):
                continue
            nearby = "\n".join(lines[max(0, index - 8):min(len(lines), index + 9)])
            if "harness_register_log" not in nearby:
                failures.append(f"{path.relative_to(root)}:{index + 1}: log redirection is not registered")

if failures:
    print("FAIL: unregistered harness process logs:", file=sys.stderr)
    for failure in failures:
        print(f"  {failure}", file=sys.stderr)
    sys.exit(1)

print("PASS: every tmux/nohup VM launch writes a registered log")
for launch in launches:
    print(f"  {launch}")
print("process log registration tests: PASS")
PY

# Exercise cleanup_vm's failure gate without sourcing credential/bootstrap code.
TMP_ROOT=$(mktemp -d "${TMPDIR:-/tmp}/statbus-log-cleanup.XXXXXX")
trap 'rm -rf "$TMP_ROOT"' EXIT
sed -n '/^cleanup_vm() {$/,/^}$/p' "$HARNESS_DIR/lib/vm-bootstrap.sh" > "$TMP_ROOT/cleanup.sh"
# shellcheck disable=SC1090,SC1091 # extracted production helper
source "$TMP_ROOT/cleanup.sh"
_check_name_safety() { :; }
dump_stage_tmux_logs() { :; }
dump_latest_upgrade_progress_tail() { printf 'progress:%s\n' "$1" >> "$TMP_ROOT/trace"; }
capture_failure_artifacts() { printf 'capture:%s\n' "$1" >> "$TMP_ROOT/trace"; }
hcloud() { [ "${2:-}" != delete ] || printf 'delete:%s\n' "$3" >> "$TMP_ROOT/trace"; }
# shellcheck disable=SC2034 # consumed dynamically by extracted cleanup_vm
VM_OWNED_BY_THIS_RUN=1 KEEP_VM=0 KEEP_VM_ON_FAILURE=0

# shellcheck disable=SC2034 # consumed dynamically by extracted cleanup_vm
rc=23
cleanup_vm statbus-recovery-test
cat > "$TMP_ROOT/expected" <<'EOF'
progress:statbus-recovery-test
capture:statbus-recovery-test
delete:statbus-recovery-test
EOF
cmp "$TMP_ROOT/expected" "$TMP_ROOT/trace"
: > "$TMP_ROOT/trace"
# shellcheck disable=SC2034 # consumed dynamically by extracted cleanup_vm
rc=0
cleanup_vm statbus-recovery-test
grep -Fxq 'delete:statbus-recovery-test' "$TMP_ROOT/trace"
! grep -qE '^(progress|capture):' "$TMP_ROOT/trace"
echo "PASS: failed cleanup prints progress before capture and deletion; success skips diagnostics"

# Exercise the production visibility helper separately. VM_EXEC is mocked, but
# the exact remote command must request the newest log and a 200-line tail, and
# the captured inner cause must be forwarded to stderr.
sed -n '/^dump_latest_upgrade_progress_tail() {$/,/^}$/p' "$HARNESS_DIR/lib/vm-bootstrap.sh" > "$TMP_ROOT/progress-tail.sh"
# shellcheck disable=SC1090,SC1091 # extracted production helper
source "$TMP_ROOT/progress-tail.sh"
VM_EXEC() {
    printf '%s\n' "$*" > "$TMP_ROOT/progress-command"
    echo 'Starting services for the previous version ... failed: inner cause'
}
dump_latest_upgrade_progress_tail statbus-recovery-test 2> "$TMP_ROOT/progress.stderr"
grep -Fq 'ls -1t ~/statbus/maintenance/logs/*.log ~/statbus/tmp/upgrade-logs/*.log ~/statbus/maintenance/upgrade-progress.log' "$TMP_ROOT/progress-command"
grep -Fq 'tail -n 200' "$TMP_ROOT/progress-command"
grep -Fq 'Starting services for the previous version ... failed: inner cause' "$TMP_ROOT/progress.stderr"
echo 'PASS: shared failure visibility prints the newest 200-line progress tail'

bash "$TEST_DIR/process-log-host-guest-test.sh" "$HARNESS_DIR/../.." "$TMP_ROOT/host-guest"
