#!/usr/bin/env bash
# The ladder's FROM -> TO refs (lib/candidate-ref.sh, lxd/ladder-candidate.sh,
# the FROM pin in lib/release-baseline.sh, the runners' argument preflight):
# a tag keeps the release ladder's run, a commit pair runs with FROM pinned,
# and a FROM that is not TO's ancestor or a ref without images is refused
# before any paid work, with the reason named.
set -euo pipefail
TEST_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$TEST_DIR/../../.." && pwd)"
source "$ROOT/test/install-recovery/lib/candidate-ref.sh"
source "$ROOT/test/install-recovery/lib/release-baseline.sh"

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
fail() { echo "FAIL: $*" >&2; exit 1; }
pass() { echo "PASS: $*"; }

# Fixture history: A - B(v2026.01.0-rc.01, adds a migration) - C, and D off A.
R="$WORK/repo"
git init -q "$R"
g() { git -C "$R" -c user.email=t@t -c user.name=t -c commit.gpgsign=false -c tag.gpgsign=false "$@"; }
mkdir -p "$R/migrations"
echo a > "$R/f"; g add f; g commit -qm A; A=$(g rev-parse HEAD)
echo x > "$R/migrations/1_x.up.sql"; g add migrations; g commit -qm B; B=$(g rev-parse HEAD)
g tag v2026.01.0-rc.01
echo c > "$R/f"; g commit -qam C; C=$(g rev-parse HEAD)
g checkout -q -b side "$A"; echo d > "$R/f"; g commit -qam D; D=$(g rev-parse HEAD)
g checkout -q "$C"

# Registry stand-in: present images are listed as "image short" lines.
IMAGES="$WORK/images"
for sha in "$A" "$B" "$C" "$D"; do for i in sb app worker db proxy; do echo "$i ${sha:0:8}"; done; done > "$IMAGES"
probe() { grep -qx "$1 $2" "$IMAGES"; }
export -f probe; export IMAGES
export CANDIDATE_IMAGE_PROBE=probe

[ "$(candidate_ref_kind v2026.01.0-rc.01)" = tag ] && [ "$(candidate_ref_kind v2026.01.0)" = tag ] || fail "tag kind"
[ "$(candidate_ref_kind "$C")" = commit ] && [ "$(candidate_ref_kind "${C:0:7}")" = commit ] || fail "commit kind"
! candidate_ref_kind master >/dev/null 2>&1 || fail "branch names are not refs"
pass "ref kinds: rc/stable tag, 7-40 hex commit; a branch name is neither"

candidate_ref_resolve "$R" "${C:0:12}"
[ "$CANDIDATE_REF_SHA" = "$C" ] && [ "$CANDIDATE_REF_LABEL" = "${C:0:8}" ] || fail "commit label"
candidate_ref_resolve "$R" v2026.01.0-rc.01
[ "$CANDIDATE_REF_SHA" = "$B" ] && [ "$CANDIDATE_REF_LABEL" = v2026.01.0-rc.01 ] || fail "tag label"
pass "labels: a commit is its 8-hex image tag, a tag is itself"

candidate_ref_preflight "$R" "$A" "$C" > "$WORK/out"
out=$(cat "$WORK/out")
[ "$CANDIDATE_FROM_LABEL" = "${A:0:8}" ] && [ "$CANDIDATE_TO_LABEL" = "${C:0:8}" ] && [ "$CANDIDATE_TO_KIND" = commit ] || fail "commit pair identities"
[ "$out" = "preflight: FROM=${A:0:8} TO=${C:0:8} (commit ${C:0:12})" ] || fail "preflight line: $out"
candidate_ref_preflight "$R" v2026.01.0-rc.01 "$C" >/dev/null || fail "tag FROM to commit TO"
candidate_ref_preflight "$R" "" v2026.01.0-rc.01 >/dev/null || fail "tag TO without FROM"
[ -z "$CANDIDATE_FROM_LABEL" ] || fail "tag TO without FROM keeps the release baseline"
pass "preflight admits a forward commit pair, a tag FROM, and a bare rc tag"

refuse() {  # refuse NAME EXPECTED-SUBSTRING FROM TO
    local err rc=0
    err=$(candidate_ref_preflight "$R" "$3" "$4" 2>&1 >/dev/null) || rc=$?
    [ "$rc" = 2 ] || fail "$1: exit $rc, want 2"
    [[ "$err" == *"$2"* ]] || fail "$1: message '$err' lacks '$2'"
    pass "refused: $1 -> $err"
}
refuse "FROM on another branch" "is not an ancestor of TO" "$D" "$C"
refuse "FROM after TO" "is not an ancestor of TO" "$C" "$A"
refuse "same commit" "are the same commit" "$C" "${C:0:9}"
refuse "commit TO without FROM" "name FROM" "" "$C"
refuse "unknown ref" "does not resolve" "$A" deadbeefdead
refuse "branch name" "neither a release tag" "$A" side
grep -v "^app ${C:0:8}$" "$IMAGES" > "$IMAGES.new" && mv "$IMAGES.new" "$IMAGES"
refuse "TO without images" "TO $C (${C:0:12}) has no per-commit images: statbus-app:${C:0:8}" "$A" "$C"
grep -v " ${A:0:8}$" "$IMAGES" > "$IMAGES.new" && mv "$IMAGES.new" "$IMAGES"
refuse "FROM without images" "FROM $A (${A:0:12}) has no per-commit images" "$A" "$B"
echo "app ${C:0:8}" >> "$IMAGES"; for i in sb app worker db proxy; do echo "$i ${A:0:8}"; done >> "$IMAGES"
unanswered() { return 2; }
err=$(CANDIDATE_IMAGE_PROBE=unanswered candidate_ref_preflight "$R" "$A" "$C" 2>&1 >/dev/null) && fail "unanswered registry admitted"
[[ "$err" == *"registry did not answer"* ]] || fail "unanswered registry message: $err"
pass "refused: registry unanswered -> $err"

# The workflow resolver: an rc tag dispatch is unchanged, a commit dispatch
# carries --from, a TO other than the dispatched commit is refused.
LC="$ROOT/test/install-recovery/lxd/ladder-candidate.sh"
o=$(LADDER_CANDIDATE_REPO=$R GITHUB_OUTPUT= bash "$LC" v2026.01.0-rc.01 "$B" "" "" 2>/dev/null)
[ "$o" = $'candidate=v2026.01.0-rc.01\ncandidate_sha='"$B"$'\nkind=tag\nrunner_args=v2026.01.0-rc.01' ] || fail "rc dispatch: $o"
o=$(LADDER_CANDIDATE_REPO=$R GITHUB_OUTPUT= bash "$LC" master "$C" "${A:0:9}" "" 2>/dev/null)
[ "$o" = $'candidate='"${C:0:8}"$'\ncandidate_sha='"$C"$'\nkind=commit\nrunner_args=--from '"${A:0:9} $C" ] || fail "commit dispatch: $o"
o=$(LADDER_CANDIDATE_REPO=$R GITHUB_OUTPUT= bash "$LC" v2026.01.0-rc.01 "$B" "$A" "" 2>/dev/null)
[ "$o" = $'candidate=v2026.01.0-rc.01\ncandidate_sha='"$B"$'\nkind=tag\nrunner_args=--from '"$A v2026.01.0-rc.01" ] || fail "rc dispatch with FROM: $o"
rc=0; err=$(LADDER_CANDIDATE_REPO=$R GITHUB_OUTPUT= bash "$LC" master "$C" "$A" "$B" 2>&1 >/dev/null) || rc=$?
[ "$rc" = 2 ] && [[ "$err" == *"is not the dispatched commit"* ]] || fail "TO != dispatched: $rc $err"
rc=0; err=$(LADDER_CANDIDATE_REPO=$R GITHUB_OUTPUT= bash "$LC" side "$D" "$C" "" 2>&1 >/dev/null) || rc=$?
[ "$rc" = 2 ] && [[ "$err" == *"is not an ancestor of TO"* ]] || fail "dispatch non-ancestor: $rc $err"
pass "ladder-candidate: rc tag unchanged, commit pair -> --from, foreign TO and backward FROM refused"

# The FROM pin: both baseline selectors return FROM; the migration-delta one
# refuses a FROM with nothing to migrate.
got=$(HARNESS_FROM_REF="${A:0:8}" select_release_baseline_from_repo "$R" v2026.01.0-rc.01 2>/dev/null)
[ "$got" = "${A:0:8}" ] || fail "pinned baseline: $got"
got=$(HARNESS_FROM_REF="${A:0:8}" select_release_baseline_with_migration_delta_from_repo "$R" "${C:0:8}" 2>/dev/null)
[ "$got" = "${A:0:8}" ] || fail "pinned delta baseline: $got"
rc=0; err=$(HARNESS_FROM_REF="${B:0:8}" select_release_baseline_with_migration_delta_from_repo "$R" "${C:0:8}" 2>&1 >/dev/null) || rc=$?
[ "$rc" = 1 ] && [[ "$err" == *"has no migration delta"* ]] || fail "delta refusal: $rc $err"
got=$(select_release_baseline_from_repo "$R" v2026.01.0-rc.02 2>/dev/null)
[ "$got" = v2026.01.0-rc.01 ] || fail "unpinned release selection changed: $got"
pass "baseline: FROM pins both selectors; unpinned release selection unchanged"

# The runners refuse before touching the fleet host: their preflight runs
# before lxd-backend.sh is sourced, so LXD_HOST is never contacted.
# The checkout's own HEAD and its parent stand in for a real backward pair;
# a shallow checkout without the parent proves the FROM-less refusal only.
export LXD_HOST=root@192.0.2.1
HEAD_SHA=$(git -C "$ROOT" rev-parse HEAD)
PARENT_SHA=$(git -C "$ROOT" rev-parse --verify --quiet HEAD~1 || true)
for runner in run-smoke run-forks run-arcs; do
    extra=()
    [ "$runner" != run-smoke ] || extra=(0-happy-install)
    if [ -n "$PARENT_SHA" ]; then
        rc=0; err=$(JCODE_SCRATCH_DIR=$WORK timeout 30 bash "$ROOT/test/install-recovery/lxd/$runner.sh" --from "$HEAD_SHA" "$PARENT_SHA" ${extra[@]+"${extra[@]}"} 2>&1) || rc=$?
        [ "$rc" = 2 ] && [[ "$err" == *"is not an ancestor of TO"* ]] || fail "$runner backward pair: rc=$rc $err"
    fi
    rc=0; err=$(JCODE_SCRATCH_DIR=$WORK timeout 30 bash "$ROOT/test/install-recovery/lxd/$runner.sh" "$HEAD_SHA" ${extra[@]+"${extra[@]}"} 2>&1) || rc=$?
    [ "$rc" = 2 ] && [[ "$err" == *"name FROM"* ]] || fail "$runner commit without FROM: rc=$rc $err"
done
pass "run-smoke, run-forks, run-arcs refuse a backward pair and a FROM-less commit before the host"

# A scenario's own install.sh call names a commit by --commit and a tag by
# STATBUS_INSTALL_VERSION.
(
    source "$ROOT/test/install-recovery/lib/candidate-ref.sh"
    INSTALL_TARGET_KIND=commit TARGET_SHA=$HEAD_SHA INSTALL_TARGET_TAG=${HEAD_SHA:0:8}
    set_install_select
    [ "$INSTALL_SELECT_ARGS" = "--commit $HEAD_SHA" ] || exit 1
    INSTALL_TARGET_KIND=tag INSTALL_TARGET_TAG=v2026.12.0-rc.2
    set_install_select
    [ "$INSTALL_SELECT_ENV" = STATBUS_INSTALL_VERSION=v2026.12.0-rc.2 ] && [ -z "$INSTALL_SELECT_ARGS" ]
) || fail "set_install_select: commit -> --commit SHA, tag -> STATBUS_INSTALL_VERSION"
pass "set_install_select: commit -> --commit SHA, tag -> STATBUS_INSTALL_VERSION"
echo "candidate-ref-test: all passed"
