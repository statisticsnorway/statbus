---
id: ey4h3k
title: "Fast Tests: a late trigger for an older commit cancels the newest commit's run"
state: "doing"
type: feature
priority: ""
assignee: ["kestrel"]
labels: []
group: ""
rank: "zzzzzzzzzzzj"
created: 2026-12-03
updated: 2026-12-03
doing_since: "2026-12-03T14:02"
stage: "active"
model: "claude-opus-5-5"
branch: "pipeline-fixes"
worktree: "/Users/jhf/ssb/statbus_k"
---

## Goal
Fast Tests on master always finishes a run for the newest commit, whatever order Images finishes in.

## Purpose
At f09c1d9ea the only finished Fast Tests run tested 2e796ee5c: its Images finished late, its workflow_run trigger shared the branch concurrency group and cancelled the run for f09c1d9ea. The release gate then rightly found no green at HEAD and a local run was needed.

## Principle
Newer commits win: a trigger for a commit that is no longer the branch tip must not cancel a run for its descendant. No change right before a release.

## Details
fast-tests.yaml jobs 'pg_regress fast suite' (line ~308) and 'import speed tests' (~146): concurrency group fast-tests-<head_branch>, cancel-in-progress true. Runs 47098815801 (exercised 2e796ee5c, success, filed under f09c1d9ea) and 47097721758 (exercised f09c1d9ea, cancelled). The gate in cli/internal/release/workflow_check.go reads the exercised-sha marker correctly.

## Depends on

## Acceptance
- [ ] A push sequence where an older commit's Images finishes after a newer one's leaves a green or red Fast Tests run whose exercised-sha is the newest commit

## Notes


landed dd68fce on master 2026-12-03: ci: a late Images trigger for an older commit no longer cancels the tip's Fast…
landed ff31356 on master 2026-12-03: ci: concurrency test knows classify's stale output; stale run cannot cancel the…
## History
- 2026-12-03T14:02 todo -> doing/active (take)
