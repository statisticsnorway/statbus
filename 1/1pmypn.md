---
id: 1pmypn
title: "Arc harness: a rerun of failed jobs says to dispatch the scenario instead"
state: "done"
type: feature
priority: ""
assignee: ["hibiscus"]
labels: []
rank: "00000000000l"
created: 2026-12-21
updated: 2026-12-21
model: "claude-opus-5-5"
branch: "master"
worktree: "/Users/jhf/ssb/statbus_test"
held_by: ["hibiscus"]
done_at: "2026-12-21T12:54"
---

## Goal
Rerunning a failed Upgrade Arc Harness job stops at once with a message naming the single-scenario dispatch that works.

## Purpose
gh run rerun --failed cannot work: the first attempt's teardown deletes the test/* fixture refs, so the rerun fails late with git rc=128 and no hint (snail, run 50731248907 attempt 2).

## Principle
Refuse a rerun (github.run_attempt > 1) before any paid side effect, with the exact 'gh workflow run upgrade-arc-harness.yaml ... scenarios=<name>' to use; keeping fixtures alive until an unknown last attempt would leave refs behind.

## Details
Fixture refs are named test/upgrade-arc-<fixture>-<runid> and deleted by the 'Teardown (delete test/* branches)' job. A rerun of failed jobs reruns only the failed matrix jobs, not Construct, so the refs are gone: 'couldn't find remote ref test/upgrade-arc-working-migration-<runid>'.

## Depends on

## Acceptance
- [x] A harness self-test of the arc job's first step with run_attempt=2 refuses with the dispatch command and does no git fetch; red before (today it proceeds to the fetch)

## Notes


check 1: arc-rerun-refused-test.sh runs run-arc's real step from the workflow: attempt 1 passes silently; attempts 2 and 3 exit 1 with an ::error annotation and the gh workflow run line (scenario, plus from/to/base_sha for a ladder run). Red before at b01e290f2 (no such step; tmp/1pmypn/red.log in statbus_b), green at 389442fa2. Refused attempts also skip the always() upload and reap steps. Registered in Harness Selftest; master CI running.
landed b01e290 on master 2026-12-21: test(harness): a rerun of failed arc jobs is refused with the dispatch that…
landed 389442f on master 2026-12-21: fix(harness): a rerun of failed arc jobs stops at once and names the scenario…
Master CI fully green at 7822f0d31 (contains bb0f1b51f): PG Tests 50859370518, Go Test 50858697845, Harness Selftest 50858697893, app build, Images. The PG failure on bb0f1b51f was test 478's date (fixed in 68eb5616d).
Reflection (open, 2026-12-21, hibiscus): One gap: I changed a workflow without running the Go tests that read it (cli/cmd workflow tests); AGENTS.md's 'Run the relevant regression suite' did not tell me that workflow YAML has Go tests. A line in the install/upgrade testing guide naming cli/cmd's workflow tests for .github/workflows edits would have caught it before push.
landed bb0f1b5 on master 2026-12-21: fix(harness): the arc rerun guard follows the freshness guard (1pmypn)
## History
- 2026-12-21T11:09 todo -> doing/active (take)
- 2026-12-21T12:54 doing/active -> done (done); was doing_since: 2026-12-21T11:09
