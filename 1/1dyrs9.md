---
id: 1dyrs9
title: "Rename the Fast Tests suite to PG Tests"
state: "done"
type: feature
priority: ""
assignee: ["blossom"]
labels: []
rank: "zzzzzzzzzzvv"
created: 2026-12-04
updated: 2026-12-04
model: "claude-opus-5-5"
branch: "master"
worktree: "/Users/jhf/ssb/statbus_test"
done_at: "2026-12-19T01:47"
---

## Goal
The PostgreSQL regression suite and its CI workflow are named PG tests, not fast tests, everywhere people type or read the name.

## Purpose
The suite is not fast: run locally by several agents at once it overloads the developer's machine, and the name invites running it as a quick check. Agents run only the SQL tests they touch locally and the full suite on GitHub.

## Principle
One rename across names people type and read; keep an old alias only where a release gate or run history needs it. App/TS and Go checks stay local; only the PG suite moves to GitHub.

## Details
Names today: ./dev.sh test fast, .github/workflows/fast-tests.yaml ('Fast Tests @ exercised-sha=...'), cli/internal/release/workflow_check.go WorkflowFastTests, SKIP_FAST_TESTS, doc/release-workflow-gates.md, AGENTS.md 'Run SQL tests with ./dev.sh test fast'.

## Depends on

## Acceptance
- [x] ./dev.sh test pg runs the suite and the CI workflow is named PG Tests
- [x] ./sb release stable still finds the PG suite's run at an RC commit (Go test)
- [x] AGENTS.md tells agents to run touched SQL tests locally and the full PG suite on GitHub, with app/TS and Go checks local

## Notes


check 1: aee15c75f: dev.sh selector pg (fast errors pointing to pg); pg-tests.yaml run 50454858029 'PG Tests @ exercised-sha=aee15c75' completed/success, CI Verdicts PG Tests 50456229028 success
check 2: workflow_check_pg_rename_test.go: CheckWorkflowAtCommit falls back to fast-tests.yaml for pre-rename RC commits; red without fallback (tmp/1dyrs9-gate-red.log), green; full go test ./... green; Go Test 50454467309 success at aee15c75f
check 3: AGENTS.md at aee15c75f: touched SQL tests locally, full PG suite on GitHub, app/TS and Go local
landed aee15c7 on master 2026-12-19: ci: rename Fast Tests suite to PG Tests (1dyrs9)
## History
- 2026-12-19T01:17 todo -> doing/active (take)
- 2026-12-19T01:47 doing/active -> doing/review (review: blossom ticked the last own check)
- 2026-12-19T01:47 review 1 not delivered to hibiscus: no jcode session named hibiscus works in /Users/jhf/ssb/statbus_test; hibiscus's session session_hibiscus_1793348926173_ffff8733f4ad20e1 in /Users/jhf/ssb/statbus works in another repository, which never gets the board's items
- 2026-12-19T01:47 doing/review -> done (done); was doing_since: 2026-12-19T01:17; review_by: hibiscus; review_since: 2026-12-19T01:47
