---
id: yzga6e
title: "Held-back warning rows are not marked as errors"
state: "done"
type: feature
priority: ""
assignee: ["mizaru"]
labels: []
group: ""
rank: "zzzzzzzzzzxn"
created: 2026-12-03
updated: 2026-12-03
model: "claude-opus-5-5"
branch: "master"
worktree: "/Users/jhf/ssb/statbus"
done_at: "2026-12-03T10:36"
---

## Goal
A row held back by 'Approve OK rows' keeps a state that says held back, never state error, so errors mean errors.

## Purpose
Owner review of rc.04 (2026-12-03): on a job approved for OK rows only, the data page shows rows with only a warning ('missing') as State error, Action skip, Errors '-'. Marking warnings as errors to route them hides what the row is; the data page, filters and counts then mix real errors with held-back warnings.

## Principle
Declarative and precise: state says how far the row got and what is true of it, action says what was decided. A warning stays a warning and an error stays an error; the review decision is recorded as its own value (e.g. a held_back state or action), not by borrowing 'error'. Job completion, counts and the 'held back' filter read that value. Fix forward in a migration; rows already held back by released code are migrated to the new value. Set-based SQL.

## Details
admin.import_job_process, WHEN 'approved' (migration 20261202192742_review_approves_ok_rows_or_ok_and_warning_rows): UPDATE ... SET action = 'skip', state = 'error', batch_seq = NULL WHERE state = 'analysed' AND action = 'use' AND warnings non-empty; held_back_warning_row_count on import_job. Check every reader of state = 'error' (progress counts in admin.import_job_progress_update, job finish conditions, app data page filters and the held-back filter/download) before choosing between a new import_data_state value and an action value. Screenshot from owner: job data page, rows 450-452, Operation update, State error, Action skip, Warnings missing.

## Depends on

## Acceptance
- [x] On a job approved for OK rows, a row with only warnings shows its held-back value in State or Action, and Errors stays empty; no row without an error has state error
- [x] The job's error count equals rows with errors; the held-back count and filter equal the held-back rows; the job finishes as before
- [x] A migration test: rows held back under the old code read as held back after the upgrade
- [x] Red before the fix and green after in a SQL test; data page checked in Chromium and Firefox

## Notes


Jørgen H. Fjeld set assignee ["mizaru"] here at 2026-12-03T10:16:24Z (commit d286f2cdcab5 "hug task set yzga6e"); the board had ["held-back"]; kept ["held-back"]
check 1: test 461 A1/A2 (e53e50a03): W01/W02 state analysed, action hold, no batch, errors empty; rows in state error = rows with an error (1). Data page shows State analysed, Action hold, Errors '-'.
check 2: 461 A3: job finished, error_count 1 = rows with error, held_back_warning_row_count 2 = rows with action hold, import_completed_pct 100; held-back filter (action hold) shows 2 rows; get_import_job_progress counts held_back 2, analysed 0.
check 3: 461 Part B: down migration then a job under released code (skip/error), up migration: both jobs' rows read analysed/hold/no batch, counts unchanged.
check 4: Red on master (tmp/test-461-red.log: W01 state error, action skip; 'hold' invalid). Green after; fast suite: only expected diffs + 122 'tuple concurrently updated' in setup.sql ALTER ROLE race (passes alone, pre-existing). Chromium+Firefox: tmp/yzga6e-page.mjs, screenshots tmp/yzga6e-*-held-back.png.
landed e53e50a on master 2026-12-03: import: review holds back warning rows with action hold, not state error…
Pushed e53e50a03. CI: app build & lint success; images, Go test, harness in progress at report time. Pre-existing race seen once in fast suite: 122_crash_recovery setup.sql ALTER ROLE 'tuple concurrently updated' under parallel tests (passes alone).
Reflection (open, 2026-12-03, mizaru): Check 1 offered 'State or Action' and check 2 said 'finishes as before'; the hold choice needed the CHECK chk_batch_seq_state_action on every data table, which the details did not name. Instructions otherwise guided well.
landed e98ac75 on master 2026-12-17: e2e: approve OK rows holds back the warning row as analysed/hold (yzga6e…
## History
- 2026-12-03T10:16 todo -> doing/active (take)
- 2026-12-03T10:36 doing/active -> done (done); was doing_since: 2026-12-03T10:16
