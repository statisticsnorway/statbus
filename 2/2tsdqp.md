---
id: 2tsdqp
title: "Analysis refuses a row that processing would fail"
state: "doing"
type: bug
priority: "high"
assignee: ["flamingo"]
labels: []
group: ""
rank: "zzzzy"
created: 2026-11-21
updated: 2026-11-21
doing_since: "2026-11-28T16:19"
doing_with: "7dw69p"
stage: "waiting"
model: "claude-opus-5-5"
branch: "master"
worktree: "/Users/jhf/ssb/statbus"
waiting_on: "check 4 needs the next release on dev; check 6 needs the owner's approval of the design in notes"
waiting_since: "2026-11-28T19:53"
waiting_asked_by: "rabbit"
---

## Goal
A row analysis passes as 'use' is written by processing without error; a row that cannot be written is refused in analysis.

## Purpose
Jobs in Norway (Erik, 2026-11-11: 'null value in column name of relation establishment', 'Must have either legal_unit_id or enterprise_id') and in dev (Hedda, owner 2026-11-21) failed in processing after analysis passed them. A failure in processing is late: the user cannot fix it from the analysis view, and part of the job may already be applied.

## Principle
Analysis is the gate: it checks what the chosen merge mode will need from each row against the target as it is, so processing errors mean a bug in analysis, not in the file.

## Relevant details
Cause found for the Norway case (rolled-back prototype 2026-11-21, tmp/slack-todos/modes-bd.log): analyse_legal_unit and analyse_establishment require a name only when the unit is new (legal_unit_id IS NULL); analyse_valid_time checks only valid_from < valid_until. Nothing compares the row's period with the existing unit's life. With MERGE_ENTITY_PATCH (insert_or_update, the seeded default), a row whose period starts before the unit existed inserts that earlier stretch from the file's columns alone, so NOT NULL columns (name; the establishment's legal_unit_id/enterprise_id link) are missing and processing fails. Related: dbmsxy (update only given columns).

## Depends on

## Acceptance
- [x] [Owner] Inspects the failing jobs on Norway and dev and records each job id, its error and whether it is this cause, in this task's notes
- [x] A legal unit update row without a name whose period starts before the unit existed is refused in analysis with a message naming the unit's first date; a SQL test asserts the row's state, action and error
- [x] The same for an establishment update row without its legal unit link; a SQL test asserts it
- [ ] ~~On dev after the release, a clone of job 5 finishes with no processing error: its 48 sector rows are refused in analysis with the sector message and nothing else fails; the result is recorded here~~ (not relevant: Owner 2026-12-02 18:51: overtaken. Dev was reset; jobs 5/6 and their file no longer exist (dev now jobs 12-16). The case is covered by automated tests: SQL 430 (analysis refuses the sector row, rest processes, red before/green after) and e2e import-upload-refuses-legal-unit-columns (upload page refuses the column). Dev runs v2026.12.2-rc.01 which carries both., flamingo, 2026-12-02)
- [x] An establishment-of-legal-unit row with a sector code is refused in analysis with a message saying the sector belongs to its legal unit; a SQL test asserts the row's state, action and error
- [-] ~~A row that fails in processing fails alone: the other rows' units, statistics, contacts and activities are written; a SQL test with one bad row asserts the rest are processed~~ (not relevant: owner 2026-11-28: processing writes in batches for efficiency; per-row failure there is a dead end. Analysis refuses every row processing cannot write, rabbit, 2026-11-28)
- [x] An upload for establishments of legal units whose file has a column an establishment cannot hold (sector, legal form) is refused on the upload page with a message naming the column; a Playwright test asserts it

## Notes

2026-11-22 (Rabbit) dev.statbus.org jobs 5 and 6 inspected read-only (tmp/slack-todos/dev-jobs.log). Both establishment_for_lu_job_provided, the same 7642-row file; analysis refused 7592 (legal unit not found) and passed 48. Job 5's file had a sector column: the 48 rows carried sector 8300, processing failed with 'new row for relation establishment violates check constraint enterprise_id enables sector_id' (an establishment of a legal unit cannot hold a sector, its legal unit does). Their stat_for_unit rows then failed ('One and only one statistical unit id must be set'), and process_contact and process_activity failed as a batch for all 7642 rows; job state failed. Job 6, same file without the sector column: 48 processed, finished. Job 5 also ignored legal_form, legal unit stat/tax ident, stat_ident and tax_ident columns. Owner 2026-11-22: columns an establishment cannot hold must not be offered or silently ignored; the upload refuses them with a message.

2026-11-23 (Rabbit) Norway (rune) evidence for the first check: Erik's jobs 5 and 6 failed in processing (792,183 rows each, all existing establishments from 2026-11-07, job period from 2026-01-01, no name / no legal unit); cause as in this task's details. Dev jobs 5 and 6 are noted above.


file:import-jobs-dev-demo-2026-11-28.log (5048 bytes, sha256:7f6d14d3)
file:import-errors-dev.log (1486 bytes, sha256:c4671d2f)
file:import-errors-demo.log (576 bytes, sha256:7ff03989)
file:import-errors-no.log (1358 bytes, sha256:a03a17f6)
2026-11-28 15:18 rabbit, read-only inventory of every import job in the last 45 days on dev, demo and Norway (attached logs). Failed in PROCESSING (this task's cause): dev 5 (48 rows passed analysis, process failed: establishment sector check 'enterprise_id enables sector_id', then contact/activity/stat 'One and only one statistical unit id' cascades on all 7642 rows); Norway 5 (null name on establishment, 8000 rows written before the stop) and Norway 6 ('Must have either legal_unit_id or enterprise_id', 8000). Refused in ANALYSIS (correct gate, but some messages need affordances): dev 3 duplicate nuel identifiers (234 rows); dev 4/5/6 'Legal unit not found' (7592-7640 rows: the LU file's identifiers did not match); demo 81 status codes 1-4 not found (144, then fixed in job 82); demo 83 'no active default status' (10); demo 84 numeric with spaces '43 256 517' (1); Norway 3 'Unknown rel_type_code' (4206, roller file); Norway 7 tax_ident already used by a formal establishment (792183: wrong definition chosen, establishment_without_lu). Demo has no failed job.
2026-11-28 15:37 owner: check 6 ('a row that fails in processing fails alone') is the wrong direction. Processing writes in batches (8000 rows) for efficiency; making it fail per row would make the code convoluted, a dead end. Analysis is the gate and must refuse every row processing cannot write; a processing error means an analysis bug. Owner approved checks 2+3 (refuse update rows before the unit existed that lack name / legal-unit link, message names the unit's first date), following existing conventions, for worker A in statbus_b.
check 1: Inventory 2026-11-28 15:18 (rabbit, read-only, logs attached): processing failures of this cause: Norway 5 (null name, 8000 rows) and Norway 6 (no legal unit/enterprise link, 8000 rows); dev 5 is the sector cause (check 5). The rest were analysis refusals; demo had no failed job.
2026-11-28 15:42 owner: the sector rule must be refined by mode. Constraint 'enterprise_id enables sector_id' (establishment): sector_id may be set only when enterprise_id is set, i.e. an informal establishment (directly under an enterprise) needs and may carry a sector; a formal one (under a legal unit) takes it from its legal unit. So the refusal applies only to establishment_formal rows, never to establishment_informal. Owner also: one worker for now, queued, no clobbering; keep it simple.
2026-11-28 15:44 rabbit, groundwork for item 2 (read-only): of establishment's check constraints only 'enterprise_id enables sector_id' (sector only with enterprise_id) depends on the mode; legal form is not a column of establishment, unit size and status are allowed in both modes. Both establishment definitions offer sector_code (establishment_for_lu_job_provided, mode establishment_formal; establishment_without_lu_job_provided, mode establishment_informal). import.analyse_establishment resolves sector the same way in both modes (it already branches on mode for primary conflicts at its line ~197). So item 2 = in establishment_formal mode, a row with a sector code is refused (error on sector_code_raw: the sector comes from its legal unit); informal rows unchanged. Smallest change, same function as item 1: queue after item 1 lands.
check 2: 431_import_refuses_row_before_unit_exists (pushed in 3630f709e as 425, renumbered to 431 after 4mbvvw took 425): legal unit update row without name starting 2023-01-01, before the unit's 2024-01-01, is state error, action skip, error names 2024-01-01; job finished without job error. Red/green recorded in tmp/test-2tsdqp-*.log
check 3: Same test 431.4-431.6: establishment row without name and legal unit link starting before the establishment is refused under key establishment, naming its first date; stored versions unchanged
Check 5 red (tmp/test-2tsdqp-sector-red.log): without migration 20261128170332, a formal ES job with one sector row fails whole on 'enterprise_id enables sector_id', both rows processed with unhandled_error_process_est, which reproduces dev job 5. Green: the sector row is error/skip with sector_code_raw 'An establishment of a legal unit has the sector of its legal unit, so it cannot have its own (1110)...', the other row is processed, the job is finished, and an informal establishment keeps its sector (test 430). Decision for deer (dbmsxy): status_id gets a gap fallback in processing; name and the ES links are refused in analysis, so I'm widening the 2tsdqp guard from 'before the first date' to 'any period not covered by the stored timeline'.
landed d8afc17 on master 2026-11-28: import: analysis refuses a row that would create an existing unit earlier…
check 5: 366b4e3cc, migration 20261128170332, test 430: formal ES row with sector 1110 is state error, action skip, sector_code_raw 'An establishment of a legal unit has the sector of its legal unit, so it cannot have its own (1110). Leave the sector out, or set it on the legal unit.'; the other row is processed, job finished, no job error; informal ES keeps its sector. Red: without migration the job failed on 'enterprise_id enables sector_id' (tmp/test-2tsdqp-sector-red.log). Fast suite 147/147 (tmp/test-2tsdqp-sector-fast.log).
landed 366b4e3 on master 2026-11-28: import: analysis refuses a sector on an establishment of a legal unit, which…
108f3cb03 (migration 20261128181340, test 432): the guard covers any stretch an existing unit has no version for (a gap, or past the last version), not only before the first. Nameless LU rows, and ES rows without name or legal unit, are error/skip with a message naming the stretch ('no version from 2023-04-01 to 2023-06-30' / 'from 2023-04-01 on'). A row inside the versions is used and keeps stored values. Red: all three jobs failed in processing on not-null name (tmp/test-2tsdqp-gap-red.log). Fast suite 147/147. Decided with deer (dbmsxy): status_id gets a fallback in processing to the stored value nearest the row, and the default only for new units. Name and links are refused in analysis.
landed 108f3cb on master 2026-11-28: import: analysis refuses a row reaching where the unit has no version without…
CI green for 366b4e3cc (sector rule, test 430) and 108f3cb03 (gap/after-end guard, test 432): Fast Tests, Go Test, app build & lint, Images, Harness Selftest all success. Open: check 4 (clone of dev job 5 after the next release) and check 6 (the upload page refuses columns an establishment cannot hold).
2026-11-28 18:55 rabbit, design for check 6, waiting for the owner's approval. On the upload page of an establishment_formal job, the header is checked against the columns that belong to the legal unit: sector_code and legal_form_code. If the file has any of them, Upload is refused before anything is sent, with: 'This file has sector_code, legal_form_code. An establishment of a legal unit takes these from its legal unit. Remove the columns, or upload them with the legal units.' Informal establishment jobs keep sector_code. Analysis (366b4e3cc) stays the gate for script and API uploads. A Playwright test uploads such a file and asserts the message. The change goes in import-job-upload.tsx, next to the dbmsxy column preview, so it waits for that preview to be reviewed.
2026-11-28 19:08 rabbit, end-to-end on local dev (statbus_local, Norway copy, commit 108f3cb0): in Firefox, Import > Establishments, Continue, chose tmp/2tsdqp-e2e/es-job-dates.csv, Upload through /api/import/upload, then the worker analysed it. Job 17 (establishment_for_lu_job_provided, Live frame 2026-01-01 on) went to waiting_for_review, no job error. Rows (tmp/2tsdqp-e2e/result.log): (1) 811545082 with sector 1110: error/skip, sector_code_raw 'An establishment of a legal unit has the sector of its legal unit...'; (2) 811545112 without name or legal unit, stored from 2026-11-07: error/skip, establishment 'This establishment exists from 2026-11-07. A row starting 2026-01-01 would create it earlier and needs a name and its legal unit...'; (3) 811545252 with name and legal unit: analysed/use; (4) new 2TSDQP0001: analysed/use. The review page shows the same 2 ok, 2 err. Rejected afterwards, so nothing was written (external_ident 2TSDQP0001 count 0). Processing is covered by tests 430/432, since a rejected job cannot be replayed. Side finding: one click on 'Continue to Upload Establishments' created two jobs (16 and 17, 3 µs apart) and sent the file twice. It may be the automation's click; logged on a new task.
2026-11-28 21:47 rabbit, check 6 built, uncommitted until the owner reviews it in Firefox (tab 165, import_job_36). upload-columns.ts has refusedColumns and refusedColumnsMessage: for establishment_formal, sector_code and legal_form_code are refused, informal keeps sector_code. import-job-upload.tsx shows 'This file has the columns sector_code, legal_form_code. An establishment of a legal unit takes them from its legal unit. Remove the columns from the file, or upload them with the legal units.', disables Upload, and leaves refused columns out of the preview chips. Jest 7/7. Playwright app/tests/e2e/import-upload-refuses-legal-unit-columns.spec.ts passes twice in a row (data-refused-columns=sector_code,legal_form_code, Upload disabled, job still waiting_for_upload with upload_columns NULL). Ships with the dbmsxy column preview in the same file.
check 6: 48b52f522: import-job-upload.tsx refuses sector_code and legal_form_code for establishment_formal jobs with 'This file has the columns sector_code, legal_form_code. An establishment of a legal unit takes them from its legal unit. Remove the columns from the file, or upload them with the legal units.' and disables Upload; informal keeps sector. Playwright app/tests/e2e/import-upload-refuses-legal-unit-columns.spec.ts asserts data-refused-columns=sector_code,legal_form_code, the message, Upload disabled, and the job still waiting_for_upload with upload_columns NULL (3 passed). Seen in Firefox tab 165. The owner reviews it after landing.
landed 48b52f5 on master 2026-11-28: app: the upload page names the columns a file changes and what its empty cells…
2026-11-28 22:50: check 6 was ticked on 48b52f522, which is reverted on master (88247581e) because the owner reviews UI before it lands. The work is on branch review/upload-page. Check 6 holds once that branch merges after the review.
shipped in v2026.12.0 (d8afc17)
rabbit 2026-12-02 17:23: check 6's upload refusal is on master now (refusedColumns in upload-columns.ts, landed with the dbmsxy upload page de765badf, released in v2026.12.1); checks 2,3,5 shipped in v2026.12.0 (108f3cb03, 366b4e3cc). Only check 4 remains: a clone of job 5 on dev.
flamingo 18:51: correction to the 22:50 note on 11-28: check 6 holds on master. refusedColumns/refusedColumnsMessage are in app/src/app/import/components/import-job-upload.tsx and the e2e spec import-upload-refuses-legal-unit-columns.spec.ts is on master; the revert was undone when review/upload-page landed.
## History
- 2026-11-28T16:19 todo -> doing/active (take with 7dw69p)
- 2026-11-28T19:53 doing/active -> doing/waiting (wait)
