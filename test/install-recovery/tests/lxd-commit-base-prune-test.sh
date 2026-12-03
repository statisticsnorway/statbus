#!/usr/bin/env bash
# Offline contract for task 4qk13k: a release-candidate (rc tag) fleet run
# frees the pool space held by superseded rc bases and other commits' stopped
# s2-base-<sha>-* checkpoints before forking, and the driver refuses to fork
# when the pool still lacks the install's 20 GB floor. nbkp2s: a commit-TO run
# has no release order, so it prunes no other candidate's base; the reaper
# removes commit bases with the box.
# Never contacts the LXD host.
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/../../.." && pwd)
# shellcheck disable=SC1091
source "$ROOT/test/install-recovery/lib/lxd-backend.sh"
fail() { printf 'FAIL: %s\n' "$*" >&2; exit 1; }

# 1. Selector, on `lxc list -c ns --format csv` lines.
names=$(cat <<'NAMES'
s2-base-a1876753-installed-v2026-09-2-standalone,STOPPED
s2-base-b6db22bc-hardened-nothing-installed,STOPPED
s2-base-bbfbfb11-installed-v2026-09-2-standalone,RUNNING
s2-base-c0ffee00-hardened-nothing-installed,STOPPED
s2-base-v2026-12-2-rc-02-hardened-nothing-installed,STOPPED
s2-base-v2026-12-1-rc-01-hardened-nothing-installed,STOPPED
s2-v2026-12-2-rc-02-some-scenario,RUNNING
s2-a1876753-some-scenario,STOPPED
other-instance,STOPPED
NAMES
)
expected=$(printf '%s\n' \
    s2-base-a1876753-installed-v2026-09-2-standalone \
    s2-base-b6db22bc-hardened-nothing-installed \
    s2-base-c0ffee00-hardened-nothing-installed \
    s2-base-v2026-12-1-rc-01-hardened-nothing-installed)
actual=$(_lxd_bases_to_prune v2026.12.2-rc.02 <<< "$names")
[ "$actual" = "$expected" ] || fail "release candidate selection"$'\nexpected:\n'"$expected"$'\nactual:\n'"$actual"
actual=$(_lxd_bases_to_prune c0ffee00 <<< "$names")
[ -z "$actual" ] || fail "commit-TO run selected other candidates' bases: $actual"
echo 'PASS: an rc run selects superseded rc and stopped commit bases; a commit-TO run selects none'

# A manual run (run.sh) keeps its own namespace: the fleet never prunes its bases.
manual_names="$names"$'\nmr-base-a1876753-hardened-nothing-installed,STOPPED\nmr-base-c0ffee00-hardened-nothing-installed,STOPPED'
actual=$(_lxd_bases_to_prune c0ffee00 mr-base <<< "$manual_names")
[ -z "$actual" ] || fail "manual commit run selected other bases: $actual"
actual=$(_lxd_bases_to_prune v2026.12.2-rc.02 <<< "$manual_names")
[ "$actual" = "$expected" ] || fail "fleet selection reached into the manual namespace: $actual"
echo 'PASS: a manual run and the release fleet prune only their own namespace'

# 2. The real prune script, run locally with a fake lxc and marker root.
FAKE=$(mktemp -d "${TMPDIR:-/tmp}/statbus-commit-prune.XXXXXX")
trap 'rm -rf "$FAKE"' EXIT
printf '%s\n' "$names" > "$FAKE/list"
cat > "$FAKE/lxc" <<SH
#!/usr/bin/env bash
case "\$1" in
  list) cat "$FAKE/list" ;;
  delete) echo "\$2" >> "$FAKE/deleted" ;;
  *) exit 1 ;;
esac
SH
chmod +x "$FAKE/lxc"
mkdir -p "$FAKE/root/fleet-active"; touch "$FAKE/root/fleet-active/run"
_lxd_host() {
    [ "$1" = flock ] || return 1
    shift 2
    local script=$3; shift 3
    script=${script//\/root\//$FAKE/root/}
    PATH="$FAKE:$PATH" bash -c "$script" "$@"
}
log=$(_lxd_prune_other_bases c0ffee00 2>&1) || fail "prune failed: $log"
[ ! -e "$FAKE/deleted" ] || fail "commit-TO run deleted: $(cat "$FAKE/deleted")"
log=$(_lxd_prune_other_bases v2026.12.2-rc.02 2>&1) || fail "prune failed: $log"
grep -Fxq 'prune other candidate base s2-base-v2026-12-1-rc-01-hardened-nothing-installed' <<< "$log" || fail "prune log does not name the superseded rc base: $log"
[ "$(sort "$FAKE/deleted")" = "$(printf '%s\n' "$expected" | sort)" ] \
    || fail "deleted: $(cat "$FAKE/deleted")"
echo 'PASS: a commit-TO run deletes no base; an rc run deletes superseded and stopped other bases, naming them'

# 3. Pool floor.
storage_info() { printf 'info:\n  description: ""\n  driver: btrfs\n  name: statbus-test\n  space used: "%s"\n  total space: "%s"\n' "$1" "$2"; }
gib=$((1024 * 1024 * 1024))
_lxd_host() { [ "$*" = "lxc storage info statbus-test --bytes" ] || return 1; storage_info "$USED" "$((60 * gib))"; }
USED=$((44 * gib))
if msg=$(_lxd_require_pool_floor 2>&1); then fail "16 GiB free passed the 20 GiB floor"; fi
grep -q 'statbus-test has 16 GiB' <<< "$msg" || fail "floor message does not name free space: $msg"
USED=$((16 * gib))
_lxd_require_pool_floor 2>/dev/null || fail "44 GiB free failed the floor"
[ "$(_lxd_pool_free_gib)" = 44 ] || fail "pool free GiB: $(_lxd_pool_free_gib)"
_lxd_host() { return 1; }
[ "$(_lxd_pool_free_gib)" = unknown ] || fail "unreadable pool not reported unknown"
_lxd_host() { printf '  space used: ""\n  total space: "64424509440"\n'; }
if msg=$(_lxd_require_pool_floor 2>&1); then fail "non-numeric space used passed the floor"; fi
grep -q 'could not read free space of LXD pool statbus-test' <<< "$msg" || fail "non-numeric pool value not reported unreadable: $msg"
echo 'PASS: pool floor refuses below 20 GiB, naming the pool free space'

# 4. Driver order: pool floor fails before any base build or fork.
grep -n '_lxd_prune_other_bases "\$TAG"\|_lxd_require_pool_floor\|lxd_base_for_candidate "\$TAG"\|lxd_fork ' "$ROOT/test/install-recovery/lxd/run-forks.sh" > "$FAKE/order"
first=$(cut -d: -f1 "$FAKE/order" | head -1); floor=$(grep -m1 _lxd_require_pool_floor "$FAKE/order" | cut -d: -f1)
build=$(grep -m1 lxd_base_for_candidate "$FAKE/order" | cut -d: -f1)
[ -n "$floor" ] && [ "$first" -lt "$floor" ] && [ "$floor" -lt "$build" ] || fail "run-forks.sh does not check the pool floor between prune and base build: $(cat "$FAKE/order")"
echo 'PASS: driver checks the pool floor after pruning and before any base build or fork'
