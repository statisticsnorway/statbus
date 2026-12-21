#!/bin/bash
# Test suite for .githooks/commit-msg
#
#   bash .githooks/test-commit-msg.sh
#
# Exit 0: all tests pass. Exit 1: any failure.
#
# The hook receives a file path containing the commit message as $1.
# Tests write synthetic messages to temp files and pipe them to the hook.

set -u

HOOK="$(cd "$(dirname "$0")" && pwd)/commit-msg"
[ -f "$HOOK" ] || { echo "ERROR: hook not found at $HOOK"; exit 1; }
bash -n "$HOOK" || { echo "SYNTAX ERROR in $HOOK"; exit 1; }

TMPDIR=$(mktemp -d)
trap "rm -rf $TMPDIR" EXIT

PASS=0
FAIL=0

run_hook() {
  local msg="$1"
  local f="$TMPDIR/msg.txt"
  # This suite tests the ticket-number rule; hug's Model: gate (called first by the
  # hook) needs its trailer, so every message here carries one. The gate's own
  # cases are at the end.
  printf '%s\n\nModel: human\n' "$msg" > "$f"
  bash "$HOOK" "$f" 2>/tmp/commit-msg.err
}

# hug's gate alone: a message exactly as given, no trailer added.
run_hook_raw() {
  local f="$TMPDIR/msg-raw.txt"
  printf '%s' "$1" > "$f"
  bash "$HOOK" "$f" 2>/tmp/commit-msg.err
}

assert_pass() {
  local label="$1" msg="$2"
  local exit_code=0
  run_hook "$msg" || exit_code=$?
  if [[ $exit_code -eq 0 ]]; then
    PASS=$((PASS+1)); printf '[pass  OK ] %s\n' "$label"
  else
    FAIL=$((FAIL+1)); printf '[FAIL     ] %s  (expected exit 0, got %d)\n' "$label" "$exit_code"
    cat /tmp/commit-msg.err | head -5 | sed 's/^/    | /'
  fi
}

assert_reject() {
  local label="$1" msg="$2"
  local exit_code=0
  run_hook "$msg" || exit_code=$?
  if [[ $exit_code -ne 0 ]]; then
    PASS=$((PASS+1)); printf '[reject OK ] %s\n' "$label"
  else
    FAIL=$((FAIL+1)); printf '[FAIL     ] %s  (expected exit 1, got 0)\n' "$label"
  fi
}

echo "── REJECT: bare hash-digit references (task IDs, issue shorthand, etc) ──"

assert_reject "task-style hash with digits" \
  "fix: health check URL

Closes Task #94."

assert_reject "github-style bare issue ref" \
  "fix: workaround for claude-code#25135 silent drop bug"

assert_reject "fix prefix + hash-digit shorthand" \
  "fix #25135: SendMessage silent drop"

assert_reject "see issue + hash-digit" \
  "see issue #100 for context"

assert_reject "closes + hash-digit" \
  "closes #42"

assert_reject "two hash-digits in one line" \
  "fix: resolved issue #1 and issue #2"

assert_reject "hash-digit at line start (line boundary == space)" \
  "fix: tighten validation

#99 was the previous approach"

assert_reject "hash-digit at line end (line boundary == space)" \
  "fix: tighten validation
context for the change #99"

assert_reject "hash-digit inside parentheses" \
  "fix: tighten validation (refs #68 — observed on jo)"

echo "── PASS: URL-embedded references (URLs may contain # legitimately) ──"

assert_pass "github issue URL" \
  "fix: workaround for https://github.com/statisticsnorway/statbus/issues/100"

assert_pass "github PR URL with fragment" \
  "see https://github.com/anthropics/claude-code/pull/200#issuecomment-456 for the upstream discussion"

assert_pass "URL in parens" \
  "fix the auth flow (https://github.com/foo/bar/issues/12)"

echo "── PASS: clean commit messages ─────────────────────────────────────"

assert_pass "simple one-liner" \
  "fix: health check uses correct PostgREST URL"

assert_pass "multi-line with body" \
  "feat(install): detect crashed upgrade state

Previously the install command would silently skip a crashed upgrade.
Now it detects the stale flag and reconciles before re-dispatching."

assert_pass "commit with co-author trailer" \
  "fix(worker): eliminate timing race in collect_changes

Co-Authored-By: Claude Sonnet 4.6 <noreply@anthropic.com>"

assert_pass "message mentioning 'task' as a noun (not a number)" \
  "chore: improve task routing documentation"

assert_pass "message with 'tasks' but no number" \
  "docs: clarify how tasks are assigned to teammates"

echo "── PASS: comment lines are ignored ──────────────────────────────────"

assert_pass "git comment lines with # are not flagged" \
  "fix: normal message

# This is a git comment line — should be ignored
# task #94 here in a comment — should NOT trigger rejection
Real body line."

echo "── PASS: empty / whitespace-only messages ───────────────────────────"

assert_pass "empty message" ""

assert_pass "whitespace only" "   "

# ── Check 3: WARNING justification (staged expected file tests) ──────────
#
# These tests require a real git repo with staged changes, so they spin up
# a temp repo per case rather than relying on the test's own working tree.
#
# _with_staged <initial_content> <staged_content> <commit_msg>
#   Creates a temp git repo, makes an initial commit with <initial_content>
#   as test/expected/check2.out, stages <staged_content>, then runs the hook
#   with <commit_msg>.  Returns the hook exit code.
#
_with_staged() {
  local initial="$1" staged="$2" msg="$3"
  local _repo _msgfile _rc
  _repo=$(mktemp -d)
  _msgfile="$TMPDIR/staged-msg-$$.txt"
  printf '%s' "$msg" > "$_msgfile"

  git -C "$_repo" init -q 2>/dev/null
  git -C "$_repo" config user.email "test@test.com"
  git -C "$_repo" config user.name "Tester"
  git -C "$_repo" config commit.gpgsign false

  mkdir -p "$_repo/test/expected"
  printf '%s' "$initial" > "$_repo/test/expected/check2.out"
  git -C "$_repo" add test/expected/check2.out
  git -C "$_repo" commit -q -m "initial" 2>/dev/null

  printf '%s' "$staged" > "$_repo/test/expected/check2.out"
  git -C "$_repo" add test/expected/check2.out

  _rc=0
  (cd "$_repo" && bash "$HOOK" "$_msgfile") 2>/tmp/commit-msg.err || _rc=$?

  rm -rf "$_repo"
  return "$_rc"
}

assert_pass_staged() {
  local label="$1" initial="$2" staged="$3" msg="$4"
  local exit_code=0
  _with_staged "$initial" "$staged" "$msg" || exit_code=$?
  if [[ $exit_code -eq 0 ]]; then
    PASS=$((PASS+1)); printf '[pass  OK ] %s\n' "$label"
  else
    FAIL=$((FAIL+1)); printf '[FAIL     ] %s  (expected exit 0, got %d)\n' "$label" "$exit_code"
    cat /tmp/commit-msg.err | head -6 | sed 's/^/    | /'
  fi
}

assert_reject_staged() {
  local label="$1" initial="$2" staged="$3" msg="$4"
  local exit_code=0
  _with_staged "$initial" "$staged" "$msg" || exit_code=$?
  if [[ $exit_code -ne 0 ]]; then
    PASS=$((PASS+1)); printf '[reject OK ] %s\n' "$label"
  else
    FAIL=$((FAIL+1)); printf '[FAIL     ] %s  (expected exit 1, got 0)\n' "$label"
  fi
}

echo "── Check 3: WARNING justification in staged expected files ──────────"

# New WARNING, no justification → REJECT
assert_reject_staged "new WARNING, no justification → REJECT" \
  $'existing content\n' \
  $'existing content\nWARNING: value too long for type character varying(50)\n' \
  "fix: update test baseline"

# New WARNING + matching expected-warning: → PASS
assert_pass_staged "new WARNING + expected-warning: justification → PASS" \
  $'existing content\n' \
  $'existing content\nWARNING: value too long for type character varying(50)\n' \
  "fix: update test baseline

expected-warning: test/expected/check2.out:2 — deliberate truncation warning; test verifies the truncate+warn path."

# Pre-existing WARNING (not newly added in this commit) → PASS, no justification needed
assert_pass_staged "pre-existing WARNING not newly added → PASS (no justification)" \
  $'WARNING: pre-existing warning\nexisting content\n' \
  $'WARNING: pre-existing warning\nexisting content\nnew unrelated line\n' \
  "fix: add unrelated line"

# WARNING removed in this commit (diff shows -WARNING:, not +WARNING:) → PASS
assert_pass_staged "WARNING removed, not added → PASS (no justification)" \
  $'existing content\nWARNING: old stale warning\n' \
  $'existing content\n' \
  "fix: remove obsolete warning"

# Cascade WARNING ("current transaction is aborted") → PASS, suppressed
assert_pass_staged "cascade WARNING (current transaction is aborted) → PASS (suppressed)" \
  $'existing content\n' \
  $'existing content\nWARNING: current transaction is aborted, commands ignored until end of transaction block\n' \
  "fix: baseline cascade context"

# Mixed: new ERROR (line 2) + new WARNING (line 3) — both justifications needed.
# Sub-test a: both provided → PASS
assert_pass_staged "mixed ERROR+WARNING, both justifications → PASS" \
  $'existing content\n' \
  $'existing content\nERROR: bad query\nWARNING: related warning\n' \
  "fix: update mixed baseline

expected-error: test/expected/check2.out:2 — intentional error for negative test.
expected-warning: test/expected/check2.out:3 — related warning accepted alongside the error."

# Sub-test b: only expected-error provided, warning still missing → REJECT (Check 3)
assert_reject_staged "mixed ERROR+WARNING, only expected-error provided → REJECT" \
  $'existing content\n' \
  $'existing content\nERROR: bad query\nWARNING: related warning\n' \
  "fix: update mixed baseline

expected-error: test/expected/check2.out:2 — intentional error for negative test."

echo "── Check 4: a new 9xx SQL test is acknowledged as a release-gate test ──"

# _with_new_test NAME MSG: a repo where the commit adds test/sql/NAME.sql.
_with_new_test() {
  local name="$1" msg="$2" _repo _msgfile _rc=0
  _repo=$(mktemp -d)
  _msgfile="$TMPDIR/gate-msg-$$.txt"
  printf '%s\n\nModel: human\n' "$msg" > "$_msgfile"
  git -C "$_repo" init -q 2>/dev/null
  git -C "$_repo" config user.email "test@test.com"
  git -C "$_repo" config user.name "Tester"
  git -C "$_repo" config commit.gpgsign false
  git -C "$_repo" commit -q --allow-empty -m "initial" 2>/dev/null
  mkdir -p "$_repo/test/sql"
  printf 'SELECT 1;\n' > "$_repo/test/sql/$name.sql"
  git -C "$_repo" add "test/sql/$name.sql"
  (cd "$_repo" && bash "$HOOK" "$_msgfile") 2>/tmp/commit-msg.err || _rc=$?
  rm -rf "$_repo"
  return "$_rc"
}

gate_case() {
  local want="$1" label="$2" name="$3" msg="$4" exit_code=0
  _with_new_test "$name" "$msg" || exit_code=$?
  if [[ "$want" == pass && $exit_code -eq 0 ]] || [[ "$want" == reject && $exit_code -ne 0 ]]; then
    PASS=$((PASS+1)); printf '[%-6s OK] %s\n' "$want" "$label"
  else
    FAIL=$((FAIL+1)); printf '[FAIL     ] %s  (want %s, exit %d)\n' "$label" "$want" "$exit_code"
  fi
}

gate_case reject "new 9xx test without Release-gate-test: → REJECT" 905_slow_import "test: a slow import"
gate_case pass "new 9xx test with Release-gate-test: naming it → PASS" 905_slow_import "test: a slow import

Release-gate-test: 905_slow_import is slow (a full real-data import) and runs only at release candidates"
gate_case reject "Release-gate-test: naming another test → REJECT" 905_slow_import "test: a slow import

Release-gate-test: 906_other is slow and runs only at release candidates"
gate_case pass "new ordinary test below 900 needs no line → PASS" 480_ordinary "test: an ordinary test"

# _merge_brings_test NAME: a merge whose other parent already has test/sql/NAME.sql (its own commit
# named it); the merge brings it in and its message has no Release-gate-test: line.
_merge_brings_test() {
  local name="$1" _repo _msgfile _rc=0
  _repo=$(mktemp -d)
  _msgfile="$TMPDIR/gate-merge-msg-$$.txt"
  printf 'Merge master into feature\n\nModel: human\n' > "$_msgfile"
  git -C "$_repo" init -q -b main 2>/dev/null
  git -C "$_repo" config user.email "test@test.com"
  git -C "$_repo" config user.name "Tester"
  git -C "$_repo" config commit.gpgsign false
  git -C "$_repo" commit -q --allow-empty -m "initial"
  git -C "$_repo" switch -q -c feature
  git -C "$_repo" commit -q --allow-empty -m "feature work"
  git -C "$_repo" switch -q main
  mkdir -p "$_repo/test/sql"
  printf 'SELECT 1;\n' > "$_repo/test/sql/$name.sql"
  git -C "$_repo" add "test/sql/$name.sql"
  git -C "$_repo" commit -q --no-verify -m "test: $name"
  git -C "$_repo" switch -q feature
  git -C "$_repo" merge -q --no-commit --no-ff main >/dev/null 2>&1
  (cd "$_repo" && bash "$HOOK" "$_msgfile") 2>/tmp/commit-msg.err || _rc=$?
  rm -rf "$_repo"
  return "$_rc"
}
exit_code=0; _merge_brings_test 905_slow_import || exit_code=$?
if [[ $exit_code -eq 0 ]]; then PASS=$((PASS+1)); printf '[pass   OK] merge bringing a 9xx test its other parent has → PASS\n'
else FAIL=$((FAIL+1)); printf '[FAIL     ] merge bringing a 9xx test its other parent has  (want pass, exit %d)\n' "$exit_code"; fi

# hug's Model: trailer gate; runs only where it is installed (hug task install commit-msg).
if [[ -x "$(git rev-parse --git-common-dir)/hooks/hug-commit-msg" ]]; then
  exit_code=0; run_hook_raw $'docs: a message with no Model trailer\n' || exit_code=$?
  if [[ $exit_code -ne 0 ]]; then PASS=$((PASS+1)); printf '[reject OK ] no Model: trailer → REJECT\n'
  else FAIL=$((FAIL+1)); printf '[FAIL     ] no Model: trailer  (expected exit 1, got 0)\n'; fi
  exit_code=0; run_hook_raw $'docs: a message\n\nModel: claude-opus-5-5/high\n' || exit_code=$?
  if [[ $exit_code -eq 0 ]]; then PASS=$((PASS+1)); printf '[pass  OK ] Model: claude-opus-5-5/high → PASS\n'
  else FAIL=$((FAIL+1)); printf '[FAIL     ] Model: claude-opus-5-5/high  (expected exit 0, got %d)\n' "$exit_code"; fi
fi

# ── Report ──────────────────────────────────────────────────────────────

TOTAL=$((PASS + FAIL))
echo "────────────────────────────────────────"
if [[ $FAIL -eq 0 ]]; then
  echo "ALL GREEN: $PASS / $TOTAL tests passed"
  exit 0
else
  echo "FAILED: $FAIL / $TOTAL tests failed ($PASS passed)"
  exit 1
fi
