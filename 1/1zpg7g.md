---
id: 1zpg7g
title: "Review if warnings: the default review mode of an import job"
state: "done"
type: feature
priority: ""
assignee: ["hibiscus"]
labels: []
group: ""
rank: "zzzzzzzzzzz9"
created: 2026-12-01
updated: 2026-12-01
model: "claude-opus-4-5"
branch: "review/1zpg7g-review-if-warnings"
worktree: "/Users/jhf/ssb/statbus_a"
done_at: "2026-12-01T18:09"
done_release: "v2026.12.0"
---

## Goal
An import job stops for review when its analysis finds warnings or errors, a choice named Review if warnings, which new jobs get by default.

## Purpose
Users uploaded files with many warnings that went straight to processing because the default only stops for errors; warnings deserve a look before the data is used.

## Principle
One more review choice beside Review if errors, Always review and Never review; existing jobs keep their meaning; the worker decides with the warning_count it already computes.

## Details
Today public.import_job.review is boolean: NULL = review if errors, true = always, false = never. admin.import_job_process (see doc/db/function/admin_import_job_process(integer, jsonb).md, the 'IF job.review IS TRUE OR (job.review IS NULL AND v_error_count > 0)' branch) decides; v_warning_count is computed just above. UI: app/src/app/import/components/import-job-creator.tsx Select (auto/always/never), app/src/atoms/import.ts (review: null default), command palette (app/src/components/command-palette/command-palette.tsx 'Review if errors (auto)'), public.import_job_clone copies review. Suggested model: enum public.import_review_mode ('if_warnings','if_errors','always','never') with default 'if_warnings'; migrate NULL->if_errors, true->always, false->never for existing rows. Review if warnings also stops for errors.

## Depends on

## Acceptance
- [x] A SQL test shows a job in if_warnings stopping at waiting_for_review with warnings and no errors, and with errors; if_errors still proceeds with warnings only; existing rows keep their old meaning after the migration
- [x] The import page's Review mode offers Review if warnings first and selected by default; a Playwright test in Chromium and Firefox creates a job and finds review = if_warnings
- [x] [Owner] jhf tries an upload with warnings on the worker's slot and gives the go to land; recorded in a task note; outcome: landed, or revised as he says

## Notes


check 1: test/sql/438_import_review_if_warnings.sql (ea4a53a70): default job -> if_warnings, stops waiting_for_review with warnings only (0 errors) and with 1 error; if_errors with warnings -> finished; old NULL/true/false -> if_errors/always/never via down+up replay. Red: old rule leaves the default warnings job finished (tmp/test-438-red.log). ./dev.sh test fast: 150 ok, exit 0.
check 2: app/tests/e2e/import-review-mode.spec.ts: Select shows Review if warnings, options in order if_warnings/if_errors/always/never, created job has review=if_warnings; passed in chromium and firefox against https://a.statbus.org:3041.


Check 2 evidence detail: the spec asserts #review-mode shows 'Review if warnings' before any choice (selected by default) and that the options list in order starts with Review if warnings, then if_errors, always, never; it then reads back review=if_warnings from /rest.
check 3: jhf 2026-12-01 17:28: 'the review if warnings looks good and it's a sensible default ... this can land'. Rebased onto d0285ad06 as 2352cf2a3; ./dev.sh migrate-and-test fast on the rebased tree: All 147 passed, EXIT 0 (statbus_test tmp/test-1zpg7g-landing.log). Landed on master.
jhf 17:48 asked: Review if warnings also stops for errors? Yes: the decision is review='if_warnings' AND (error_count > 0 OR warning_count > 0) (migration 20261201155127 line 141); test 438 case B2 shows a job with an error and no warnings stopping at waiting_for_review.
jhf 17:55: name it 'Review if warnings or errors' so nobody reads it as warnings only; 17:56 the migration is unreleased, so edit it in place. Done on branch review/review-if-warnings-or-errors, 74d688d52: value if_warnings_or_errors, label Review if warnings or errors, migration and test 438 renamed; outcomes of 438 unchanged (tmp/438-old.rows vs tmp/438-new.rows); e2e Chromium+Firefox green. Full suite running before landing.
landed 74d688d on master 2026-12-01: import: the default review mode is named Review if warnings or errors (1zpg7g)
rabbit 18:57: on master, 74d688d52 changed review false→'never' in test/sql 419,421,423,425,430,431,432 but not their test/expected outputs, which echo the statement; ./dev.sh test <those> fails on master with echo-only diffs (fast CI does not run 4xx). Fixed on review/import-columns in 0b3bac438 (echo lines only); master needs the same until that branch lands.
rabbit 19:18: also left boolean review on master: test/sql/401 lines 78,108 (fixed on review/import-columns for 98gg49), and samples/norway/brreg/brreg-import-downloads-from-tmp.sh (review = false, 3x), brreg-import-selection.sh, brreg-monthly.sh:239 (false) — these scripts now fail on insert. Not touched by rabbit.
rabbit 20:27: 403, 404 and 418 also had echo-only false->'never' gaps in test/expected; fixed on review/import-columns (commit after 6c02a5ac8).
rabbit 22:54: the brreg scripts on master now write review = 'never' (d7840914b, ahv2q2); the boolean review leftovers of 19:18 are gone on origin/master.
shipped in v2026.12.0 (74d688d)
landed 2dbc17b on master 2026-12-01: test: 4xx expected outputs echo review 'never' as their SQL does since 74d688d52…
shipped in v2026.12.1 (2dbc17b)
## History
- 2026-12-01T15:48 todo -> doing/active (take)
- 2026-12-01T18:09 doing/active -> done (done); was doing_since: 2026-12-01T15:48
