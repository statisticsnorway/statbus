---
id: gwn5mm
title: "Approve OK rows crashed a legal-unit import and left rows behind"
state: "doing"
type: feature
priority: ""
assignee: ["hibiscus"]
labels: ["dev-demo","release-check","next-release"]
rank: "00000000000t"
created: 2026-12-17
updated: 2026-12-17
doing_since: "2026-12-17T18:09"
stage: "waiting"
model: "claude-opus-4-5"
branch: "master"
worktree: "/Users/jhf/ssb/statbus_test"
waiting_on: "the next release on dev and demo, then its failed imports are checked there"
waiting_since: "2026-12-23T16:07"
waiting_asked_by: "hibiscus"
---

## Goal
Approve OK rows imports a file's OK units, never crashes the job, and a crashed job leaves nothing behind.

## Purpose
Rows that depend on another row, such as a unit's later years on its founding row, must carry that row's errors and warnings, so approving only OK rows never processes a row whose founding row is held back or refused.

## Principle
Every error is found in analysis and shown on the row it affects: a dependent row carries its founding row's error or warning, clearly marked. Processing never crashes: it runs in batches for speed, so a single error inside a batch is not allowed to happen there.

## Details
What failed: the 76-row file was approved with Approve OK rows. Row 1 had a warning (unknown region), so it was held back. Rows 2-3 are the same unit's later years and were still processed. With the unit's first row missing there was no unit to attach them to, so the whole job crashed and nothing was imported.
How it got worse: the crash left 22 enterprises and 2 locations with no unit. The next two tries hit those leftovers and crashed with a different error. The fourth try used Approve OK and warning rows, which includes row 1, and imported. Same on demo.
Fix, on branch feat/gwn5mm-hold-dependents: (1) holding back a row also holds back the same unit's later rows, each with the warning 'Depends on row 1, which has a warning'; (2) a crashing batch undoes everything it wrote; (3) the database refuses a location with no unit; (4) a one-time cleanup removes the 22 enterprises and 2 locations left on dev and demo. Result on the co-worker's file: Approve OK rows imports 66 and holds back 3.
Jobs: dev 24-28 and demo 96-99, 2026-12-08, uploaded by hhz@ssb.no. Evidence: statbus_test tmp/rc-imports/, statbus_a tmp/gwn5mm/.

## Depends on

## Acceptance
- [x] Replaying dev job 24's file on a fresh database at dev's code of 2026-12-08 reproduces the crash, or the ticket records why it does not
- [x] The cause is named, with a SQL test red before and green after the fix
- [x] A failed job leaves no partial data, or the ticket records that it does and why that is fine
- [x] The file, dates made one format, imports on master with row errors only: duplicate tax_ident, non-domestic region
- [x] Errors propagate like warnings: a row whose founding row has an error carries 'Error propagated from row N', keyed by founding_row_id, as the warning does; SQL test red then green
- [ ] ~~A processing failure is stored once, on the job: a plain message naming the step and the batch's rows, that nothing was imported and that it is a StatBus fault to report, with the technical text kept behind it for copying. The batch's rows get no copy of it and keep their analysed state; the data page marks that batch's rows from the job. SQL test and e2e red then green~~ (not relevant: replaced by check 7 after the owner's answer: partial import by design, hibiscus, 2026-12-18)
- [x] Replaces check 6 (owner 2026-12-18): a processing failure keeps the batches before it imported (partial import, by design) and undoes only the failing batch. It is stored once on the job as import_job.error = {"processing_failed": {"step", "batch_seq", "batch_count", "first_row_id", "last_row_id", "imported_rows", "message", "sqlstate", "detail", "context"}}, with no copy on any row. The page says which batch stopped, which rows were imported and which were not, that it is a StatBus fault to report, and shows the details; the failing batch's rows (batch_seq) link to it. SQL test with a test-only trigger failing batch 2 of 3, red then green; screenshots of the message and the details
- [x] A cell a warning is keyed to shows an amber icon that opens its message, as error cells do; test red then green
- [ ] ~~A cell a warning is keyed to shows an amber icon that opens its message, as error cells do; test red then green~~ (not relevant: duplicate of check 8, hibiscus, 2026-12-18)
- [x] The design is written as intent at its definitions (COMMENT ON or function comments): rows stay 'processing' after a crash so the batch is visible; a job in review holds later jobs because jobs can depend on each other; each batch commits on its own and a failure undoes only its batch; processing_failed is stored only on the job; dependent rows carry their founding row's warning or error
- [x] Merged to master after the owner's approval: rebased on master, the full SQL suite (incl. 4xx) and the import e2e pass locally, CI green for the merge SHA
- [ ] After the next release reaches dev and demo: 0 unitless locations and enterprises there, and the co-worker's file (dates ISO) imports with Approve OK rows (66 imported, 3 held back)

## Questions
- 2026-12-18T07:38 question 1 by hibiscus to jhf (show shots/README.md):
  Approve to merge? 'Approve OK rows' now also holds back a unit's later rows when its first row has a warning; a failing batch undoes all it wrote; the database refuses a location with no unit; a one-time cleanup removes the 22 enterprises and 2 locations left behind on dev and demo. Tested on your co-worker's dev file: 66 imported, 3 held back (dev job 28 got 69 with warnings approved).
  answered 2026-12-18T18:23 by jhf:
    The "Not in your file" is a presumption, no claim supports this, a statbus error does not necessitate the absence of other errors. Drop that wording. I wonder if we know if there are sensitive data in the Details - if there can be, we'll say nothing of it, people will need to review themselves.
- 2026-12-18T08:05 question 2 by hibiscus to jhf:
  Proposed job message for a processing failure (check 6): 'Processing stopped at the contact step in batch 1 (rows 1-68). Nothing was imported. This is a fault in StatBus, not in your file: please report it with this job.' The technical text sits behind it for copying. The batch's rows show a red mark linking to that message, with no copy of it. Agree, or what to change?
  answered 2026-12-18T09:28 by jhf:
    This seems off, processing can stop at any batch, and import is then partial. This is by design to achieve speed, which is why the analysis must be complete. Reporting with details is correct, also show screenshot of those details. Agreed on the linking, if sensible representation is available, give me details of the jsonb. And how do you trigger this? I.e. is it a known crash, or do you use an injection from our pg regress tests where you introduce an error?
- 2026-12-18T18:26 question 3 by hibiscus to jhf (show shots-3/01-processing-stopped-message.png):
  Approve to merge? Everything you asked is in: dependent rows carry 'Warning propagated from founding row N' / 'Error propagated from row N', keyed by founding_row_id, with a clickable icon on the cell (shots-2 05-07); a processing failure is stored once on the job, earlier batches stay imported, rows keep 'processing' and the failing batch's rows link to the message, which now ends 'This is a fault in StatBus: please report it with the details below.' (shots-3); the design is written as intent at its definitions; a one-time cleanup removes the 22 enterprises and 2 locations left on dev and demo. On yes: rebase on master, full SQL suite and import e2e, merge, CI.
  answered 2026-12-18T18:39 by jhf:
    Yes, merge it.
- 2026-12-21T17:47 question 4 by hibiscus to jhf (check 12):
  **Next release?** gwn5mm: Approve OK rows crashed a legal-unit import and left rows behind.
  
  The fix is on master. Check 12 is open: once the release reaches dev and demo, there are 0 locations and enterprises without a unit there, and your co-worker's file imports with Approve OK rows.
  - **A. Yes, tag next-release:** checked on dev and demo after the upgrade.
  - **B. Wait.**
  
  I recommend A, because the fix only reaches users with a release.
  answered 2026-12-22T14:19 by hibiscus:
    Asked again below, word for word, by hibiscus: hug tui lists questions by when they were asked, and this puts them in review order.
- 2026-12-22T14:19 question 5 by hibiscus to jhf (check 12):
  **Next release?** gwn5mm: Approve OK rows crashed a legal-unit import and left rows behind.
  
  The fix is on master. Check 12 is open: once the release reaches dev and demo, there are 0 locations and enterprises without a unit there, and your co-worker's file imports with Approve OK rows.
  - **A. Yes, tag next-release:** checked on dev and demo after the upgrade.
  - **B. Wait.**
  
  I recommend A, because the fix only reaches users with a release.
  answered 2026-12-23T13:48 by jhf:
    A

## Requests
- 2026-12-18T07:48 request 1 by jhf:
  This ticket is not clear enough. A co-worker's legal unit source dates file imports there's so many metadata would have to be succinct to the point. What failed? How did it fail? Not in principle, not all the surroundings, but the core and the gist for me to judge.
  resolved 2026-12-18T07:48 by hibiscus:
    Rewritten to the gist: title 'Approve OK rows crashed a legal-unit import and left rows behind'; Purpose says what failed in one sentence; Details opens with 'What failed' (held-back first row, its later rows processed, job crashed, nothing imported), then 'How it got worse' (22 enterprises and 2 locations left behind broke the next tries), then the fix in four points and the result (66 imported, 3 held back).
- 2026-12-18T08:01 request 2 by jhf:
  So the true purpose here is not the dependency problems are propagated correctly, both errors and warnings.  And if that isn't handled, and the principle here is that those are caught during analysis and clearly illustrated. It doesn't change the plan, it's just that that's what's the gist of it. An important principle is also that all errors are found during analysis and that processing never crashes because processing has to be batch-oriented to be fast, so that's why we can't have one error in a batch.
  resolved 2026-12-18T08:02 by hibiscus:
    Purpose now: dependent rows carry their founding row's errors and warnings, so Approve OK rows never processes a row whose founding row is held back or refused. Principle now: every error is found in analysis and shown on the row it affects; processing never crashes, because it runs in batches for speed. Added a check that errors propagate the same way as warnings (key founding_row_id, 'Error propagated from row N').
- 2026-12-18T08:04 request 3 by jhf:
  I have a question about look at my paste 0804. Do we store the error there on every single row in a huge import and on the job itself? I'm wondering if we should just put it on the job itself and this and then just repeat it visually but not say it in every row or how to do this, and I would like to discuss the error message if it is clear enough. And if we are actually having this kind of errors.
  resolved 2026-12-18T08:05 by hibiscus:
    Note added: today the failure is stored once on the job (raw SQL text) AND copied to every row of the failed batch (dev 24: 68 rows); the paste-0804 text is artificial (a test trigger); on dev and demo the only processing failures ever are these 7 jobs, all this bug. Proposed check 6: store it once on the job with a plain message (step, batch rows, nothing imported, a StatBus fault to report) and the technical text kept for copying; rows get no copy and stay analysed; the page marks the batch's rows from the job. Asked you to confirm the wording.
- 2026-12-18T10:22 request 4 by jhf:
  shots-3/02-details-opened.png: "please report it with the details below"
  resolved 2026-12-18T10:23 by hibiscus:
    The processing-failure message now ends 'please report it with the details below' (was 'with this job'); cactus changes processingFailureMessage(), its tests and retakes shots-3.
- 2026-12-18T10:27 request 5 by jhf:
  This task seems pretty good now - what's pending?
  resolved 2026-12-18T10:27 by hibiscus:
    Pending: (1) cactus is applying request 4's wording and retaking shots-3; (2) your approval to merge (question 1; question 2 is settled, noted); (3) then merge: rebase on master, full SQL suite incl. 4xx and the import e2e, CI green (new check 11); (4) after the next release, confirm on dev and demo that the leftovers are gone and the co-worker's file imports (new check 12).

## Notes

Cause found read-only (hibiscus 22:45): every failed job was approved with 'Approve OK rows' (approved_rows=ok, held_back_warning_row_count=1): dev 24-26, demo 96-99. Every finished job used 'Approve OK and warning rows' (dev 27-28). The held-back warning row is row 1 (ZEBRA HAVEN SAFARIS 2023-01-01, warning unknown region 22562), the founding row (founding_row_id=1) of rows 2-3 (same tax_ident 2312760075, 2024 and 2025). Holding back a unit's founding row while its later rows are processed leads processing into the contact check and the location exclusion constraint, failing the whole job (68 'use' rows set to error, 0 imported, no legal_unit_id set, so no partial data). Evidence: tmp/rc-imports/dev-jobs-approved.txt, demo-jobs-approved.txt, dev-job24-founding.txt, dev-jobs24-27-rows.txt. Fix direction to settle: holding back a founding row must hold back (or refuse) the rows that depend on it, with a plain row message, so 'Approve OK rows' imports the other units.


check 2: Cause: Approve OK rows held a unit's founding row but processed its later rows. Fix migration 20261217231232 on feat/gwn5mm-hold-dependents; test/sql/472 red at master (job failed), green on branch (finished, unit B imported, A held)
check 1: Replayed dev job 24's file (dates made ISO) on a fresh DB with dev's demo setup at master's import code (gwn5mm down migration): Approve OK rows fails with dev 24's exact error (contact check); a second run on the same DB fails with dev 25-26's location exclusion constraint. statbus_a tmp/gwn5mm/journal.md, replay-master-ok*.log. Not at dev's 2026-12-08 binary: master's import path for this case is unchanged since, and the errors match exactly.
check 4: Branch feat/gwn5mm-hold-dependents, same file ISO dates: Approve OK and warning rows finishes with 69 imported and row errors only (58-61 duplicate tax_ident, 74-76 non-domestic region), as dev job 28; Approve OK rows finishes with 66 imported, rows 1-3 held back. tmp/gwn5mm/replay-branch-*.log
Check 3 finding (bonehound 23:17): a failed job DOES leave partial data. The first failed replay left 22 enterprises and 2 locations with legal_unit_id and establishment_id both NULL; the next job then fails on location_type_establishment_id_valid (dev 25-26). The batch's earlier steps are not rolled back when a later step fails the batch. Evidence statbus_a tmp/gwn5mm/journal.md.
Correction (hibiscus): failed jobs DID leave partial data. bonehound's replay: the first failed batch left 22 enterprises and 2 locations with no unit; those orphan locations caused dev 25-26's exclusion error. Read-only count on dev and demo matches exactly (tmp/rc-imports/orphans-dev-demo.txt). Scope added on feat/gwn5mm-hold-dependents: (a) a failing batch undoes all its writes, (b) a constraint that a location belongs to a unit (and the enterprise equivalent if the data model requires it), (c) a forward repair removing the orphans, deterministic, before the constraint.
check 3: Before: a failed job DID leave partial data (replay: 22 enterprises and 2 locations without unit, = dev/demo per orphans-dev-demo.txt; 473.1 red: 3 enterprises/LUs/locations). Fixed on feat/gwn5mm-hold-dependents 841aba071: a failing batch rolls back all its writes (473.1 green: 0), CHECK 'location belongs to one unit', repair admin.delete_unitless_locations_and_enterprises (473.4, and the replay DB: 22/2 -> 0/0). Journal statbus_a tmp/gwn5mm/journal.md
pawprint/hibiscus 23:43: failed batch now sets import_job.error_count to the rows in error (473.1 red 0 vs 3 rows, green 3/3), on feat/gwn5mm-hold-dependents
file:shots/01-before-review.png (117526 bytes, sha256:3f7cdce1) Review set: 01-04, 06 screenshots, 05 replay table, README
file:shots/02-before-failed.png (128983 bytes, sha256:32acf811) Review set: 01-04, 06 screenshots, 05 replay table, README
file:shots/03-after-review.png (126521 bytes, sha256:1fee843c) Review set: 01-04, 06 screenshots, 05 replay table, README
file:shots/04-after-finished.png (111496 bytes, sha256:a803cbd1) Review set: 01-04, 06 screenshots, 05 replay table, README
file:shots/05-dev-file-replay.md (1783 bytes, sha256:9cddf75d) Review set: 01-04, 06 screenshots, 05 replay table, README
file:shots/06-failed-batch-nothing-imported.png (120892 bytes, sha256:770e9a35) Review set: 01-04, 06 screenshots, 05 replay table, README
file:shots/README.md (1919 bytes, sha256:4e902a07) Review set: 01-04, 06 screenshots, 05 replay table, README
Earlier Details, before the owner's request for a plain ticket (kept for the record): Evidence in statbus_test tmp/rc-imports/ (read-only from niue): dev-job24..28-upload.csv are identical (76 rows); demo-job99-upload.csv is an edited 66-row version. Errors: dev 24 and demo 96 {process_contact_error: contact check 'One and only one statistical unit id must be set'}; dev 25-26, demo 97-99 error_in_processing_batch 'conflicting key value violates exclusion constraint location_type_establishment_id_valid' in import.process_location via sql_saga.temporal_merge (founding INSERT). The import queue runs one job at a time (worker.queue_registry import concurrency 1), so the same file failing 3 times then passing suggests failed jobs left data behind (committed batches) that changed the next run, or a state-dependent path. Dev 28's row errors are real file problems and are handled: duplicate tax_ident 2212760166 in rows 58-61; row 74 region with country 'UN' (not domestic) and its dependents 75-76; row 1 warning: unknown region 22562. The file mixes dates (birth_date DD.MM.YYYY, valid_from ISO): after vtz970 (4f36c3ed8) it fails the whole job on dates first, so the replay must convert dates to one format to reach the crash.
file:paste-0804.png (410331 bytes, sha256:e2150bc7) pasted from the clipboard in hug tui
Request 3 (paste-0804, shot 06): where a processing failure is stored today. (1) Once on the job, import_job.error, as raw SQL text, e.g. dev 24 {"process_contact_error": "new row for relation \"contact\" violates check constraint ..."}; dev 25-26 a long SQL context. (2) Copied into errors on every 'use' row of the failed batch (dev 24: 68 rows; a big import copies it to each row of that batch, not to later batches). The text in paste-0804 is artificial: a temporary trigger made the contact step fail for the screenshot. Real occurrences: on dev and demo the only failed jobs ever are these 7 (dev 24-26, demo 96-99), all caused by this bug (statbus_test tmp/rc-imports/failed-jobs-dev-demo.txt). By the principle, a processing failure is a StatBus fault (analysis should have caught it), not a problem of the rows.
file:shots-2/01-review-warnings.png (124650 bytes, sha256:dc14e74d) Founding-row warning and error, short text
file:shots-2/02-founding-row-id-warning.png (110221 bytes, sha256:2722a76e) Founding-row warning and error, short text
file:shots-2/03-review-errors.png (144266 bytes, sha256:7d5ff709) Founding-row warning and error, short text
file:shots-2/04-founding-row-id-error.png (122913 bytes, sha256:ee4e8fe3) Founding-row warning and error, short text
file:shots-2/README.md (1355 bytes, sha256:76ae7b97) Founding-row warning and error, short text
Commit 61ac7158d on feat/gwn5mm-hold-dependents (pushed, not merged): warning 'Warning propagated from founding row N' (20261217231232 edited in place); errors keyed founding_row_id 'Error propagated from row N'/'rows N, M' (forward migration 20261218130245: propagate_fatal_error_to_entity_batch/_holistic, analyse_external_idents). test/sql/474 red before (name_raw, 'An error on a related new entity row...{4,5}'), green after. Fast suite: 148 pass after accepting 309/314 text; 369,431,472,473,474 pass. Shots: shots-2 (jobs 29 warnings, 30 errors; founding_row_id cell amber/red).
check 4: 61ac7158d: rows 2-3 warn 'Warning propagated from founding row 1' (472, shots-2 01-02)
check 5: 61ac7158d: founding_row_id 'Error propagated from row 1' / 'rows 4, 5', found in analysis; 474 red then green; page marks the cell red (shots-2 03-04)
Commit 58e066890: test renumbered 474 -> 475 (474 is tvmtk4's). Fast suite rerun after accepted outputs: 148/148 pass; 475 passes.
Check 6 superseded by the check above: owner 2026-12-18 answer 1: processing can stop at any batch and the import is then partial, by design for speed; report with details and show them; the linking is agreed. The failure in shot 06 and test 473 is injected (a test-only BEFORE INSERT trigger on contact raising an exception, dropped after); it is no known crash. The only real processing failures seen are this ticket's 7 jobs on dev and demo.
file:05-founding-row-id-warning-icon.png (101379 bytes, sha256:57066ee5)
file:06-founding-row-id-warning-opened.png (104908 bytes, sha256:1892471f)
file:07-founding-row-id-error-opened.png (127190 bytes, sha256:7ca71fe0)
file:README.md (1964 bytes, sha256:d484d3ae)
check 7: 4dab98ec2 (pushed on feat/gwn5mm-hold-dependents): page.tsx's warning branch had no icon at all, only a title tooltip, for every column incl. the missing-region null case; now an amber TriangleAlert popover like errors. e2e tests/e2e/import-data-cell-issue-icon.spec.ts red before fix (Warning for Founding Row Id button not found, tmp/gwn5mm/e2e-icon-red.log), green after (1 passed, e2e-icon-green.log): rows 2-3 open 'Warning propagated from founding row 1', row 5 opens 'Error propagated from row 4'. lint+tsc clean. Shots 05-07 attached.
Found while testing: tests/e2e/import-data-shows-every-warning.spec.ts (xa7vcn) fails on this slot because its tax_ident 'xa7…' now breaks the tax_ident rule (9 digits, Mod 11), an 07z9tt rule; not from gwn5mm. Also: a job waiting_for_review blocks every other job's processing, so e2e jobs stall while one sits in review.
check 8: 4dab98ec2 on feat/gwn5mm-hold-dependents: data/page.tsx columnCell's warning branch rendered no icon (any column, with or without a value); now the same TriangleAlert popover as errors, in amber. e2e tests/e2e/import-data-cell-issue-icon.spec.ts red before (warning button not found), green after; clicks open 'Warning propagated from founding row 1' and 'Error propagated from row 4'. Shots shots-2/05-07 (cactus)
Check 7 (processing failure) was ticked by mistake at 14:4x by cactus, whose evidence 'check 7: 4dab98ec2 ...' belongs to the warning-icon check 8; unticked by hibiscus. Check 7 is open.
file:01-processing-stopped-message.png (153568 bytes, sha256:12b23294)
file:02-details-opened.png (162808 bytes, sha256:5bbc539a)
file:03-row-mark-clicked.png (168092 bytes, sha256:9509d5e7)
check 7: d4a7a31bd+506d2b3f2 on feat/gwn5mm-hold-dependents (migration 20261217232011 edited in place, unreleased): failure stored once as import_job.error.processing_failed {step,batch_seq,batch_count,first_row_id,last_row_id,imported_rows,message,sqlstate,detail,context}; rows get no copy and stay 'processing'; error_count counts rows in error only; the 6 steps that swallowed errors (activity, contact, establishment, legal_relationship, legal_unit, tags) now re-raise so SQLSTATE and context reach the job. SQL test 476 (trigger fails batch 2 of 3, batch size 2): red on parent (error {process_contact_error}, rows 3-4 'error' with copies, error_count 2), green (step contact, batch 2/3, rows 3-4, imported 2, P0001, rows clean, units 1-2 imported). 473 updated. e2e import-processing-failure-on-the-job: red with UI reverted ([data-processing-failed] not found), green (message, Details with SQLSTATE, rows 3-4 marked, popover). jest ProcessingFailure.test.ts 3/3; lint+tsc clean. Shots shots-3/01-03 + README.
file:shots-3/01-processing-stopped-message.png (153568 bytes, sha256:12b23294) Processing failure stored once on the job: message, Details, row mark (check 7)
file:shots-3/02-details-opened.png (162808 bytes, sha256:5bbc539a) Processing failure stored once on the job: message, Details, row mark (check 7)
file:shots-3/03-row-mark-clicked.png (168092 bytes, sha256:9509d5e7) Processing failure stored once on the job: message, Details, row mark (check 7)
file:shots-3/README.md (1597 bytes, sha256:8cce4c6e) Processing failure stored once on the job: message, Details, row mark (check 7)
detached file:01-processing-stopped-message.png (sha256:12b23294)
detached file:02-details-opened.png (sha256:5bbc539a)
detached file:03-row-mark-clicked.png (sha256:9509d5e7)
Owner 2026-12-18: after a processing crash the rows are left as they are (state 'processing'), not cleaned up, so the affected batch stays visible. A job in review blocking later processing is by design: jobs can depend on each other and there is no analysis of dependencies between jobs.
check 10: 4b131855c on feat/gwn5mm-hold-dependents (cactus): COMMENT ON admin.import_job_assign_batch_seq, import_job_process, import_job_process_batch, import_job_processing_phase, import.propagate_fatal_error_to_entity_batch/_holistic, COMMENT ON COLUMN import_job.error; body comments at the processing_phase failure handler, the review hold check and the propagated warning. Tests 472/473/475/476 pass, doc/db regenerated
Question 2 (processing-failure wording) is settled by the owner's answer of 2026-12-18 and checks 7 and request 4 ('please report it with the details below').
file:shots-3/01-processing-stopped-message.png (154751 bytes, sha256:8714bbb1) replaces sha256:12b23294
file:shots-3/02-details-opened.png (163939 bytes, sha256:1c2e6eed) replaces sha256:5bbc539a
file:shots-3/03-row-mark-clicked.png (170115 bytes, sha256:fabde33b) replaces sha256:9509d5e7
Request 4 done: 5a1087a5d, the processing-failure message ends 'please report it with the details below'; jest 3/3 and e2e pass; shots-3/01-03 retaken and re-attached (cactus). At merge (check 11): rebase picks up master's 461 change (16a9b4fc7) and the 466 fix (58e72efa0).
Owner 2026-12-18 (answer to question 1): drop 'not in your file' (a StatBus fault does not exclude other errors in the file). The Details can hold the file's own values (PostgreSQL error details quote the failing row), so the page says nothing about sensitivity; people review the details themselves. Approval to merge is asked again after this change.
file:shots-3/01-processing-stopped-message.png (151610 bytes, sha256:05784439) replaces sha256:8714bbb1 1440x1000 at 1d890351c: message ends 'This is a fault in StatBus: please report it with the details below.'
file:shots-3/02-details-opened.png (161453 bytes, sha256:3dd068c7) replaces sha256:1c2e6eed 1440x1000 at 1d890351c: Details opened, no sensitivity claim
1d890351c (feat/gwn5mm-hold-dependents, pushed, not merged): failure message drops 'not in your file'; code comments state details are shown as the database gave them and may hold the file's own values; no page/copy text claims they are safe. jest red 2 failed/green 3 passed; e2e red/green (tmp/gwn5mm/{jest,e2e}-fault-{red,green}.log).
check 11: Merged: master fast-forwarded to 11ff58779 (rebased on a4adc013a). Full SQL suite on slot a (tmp/test-gwn5mm-merge.log): only 400/402/404/406/412/418 failed, the same diffs as master; after rebasing onto clover's a4adc013a, 402/404/406/412/418/472/473/475/476 pass. 401 ok (111s); 400 was over its speed limit (RC gate, 10wcf9). App lint, tsc, jest (791) pass; import e2e 15/18 with the 3 timeouts green when rerun alone (4 passed). CI for 11ff58779 green: 50419254743 Push on master, 50419256359 Go Test, 50419256486/50419261705 app build & lint, 50419256398 Images, 50419256277 Harness Selftest, verdicts 50419792413/50419752626/50419748171.
landed 99ee24a on master 2026-12-18: import: a row whose founding row has a warning carries a warning, so Approve OK…
landed dddae50 on master 2026-12-18: import: a failed batch writes nothing; a location belongs to one unit; remove…
landed 73b8661 on master 2026-12-18: import: a failed batch counts its rows in the job's error_count (gwn5mm)
landed 01568f4 on master 2026-12-18: import: a row held or skipped for its unit's other rows says so under…
landed a9f3ec1 on master 2026-12-18: fix(app): a cell a warning is keyed to opens its message from an amber icon, as…
landed 910a205 on master 2026-12-18: import: a processing failure is stored once on the job, keeps earlier batches…
landed 71dfbb6 on master 2026-12-18: test(app): the processing-failure e2e clicks Details by its exact name (gwn5mm)
landed c077d0b on master 2026-12-18: db: the import's design decisions are stated at their definitions (gwn5mm)
landed 77b6a0e on master 2026-12-18: app: a processing failure asks to be reported with the details below (gwn5mm…
Where it stands: check 12 is verified on the next RC on dev; the RC waits for 07z9tt.
2026-12-21 22:52 read-only inventory (tmp/import-issues/report.md): all 7 failed jobs on dev and demo are this cause. Dev 24 and demo 96: first crash (legal_unit enterprise_id null, then one-and-only-one unit id). Dev 25, 26 and demo 97, 98, 99: location_type_establishment_id_valid exclusion, from the 2 locations left by the first crash. Both servers still have 22 unitless enterprises and 2 unitless locations and run migration 20261203112040, so check 12 is still open.
Owner 2026-12-23: A, goes into the next release. Check 12 is read on dev and demo after that release has upgraded them (hibiscus).
## History
- 2026-12-17T18:09 todo -> doing/active (take)
- 2026-12-17T18:33 doing/active -> doing/review (review: bonehound ticked the last own check)
- 2026-12-17T18:33 review 1 not delivered to rabbit: no jcode session named rabbit works in /Users/jhf/ssb/statbus_test
- 2026-12-17T20:58 handed to hibiscus: bonehound's session went silent (last seen 2026-12-08 17:40)
- 2026-12-18T07:38 doing/review -> doing/asked (ask); was review_by: rabbit; review_since: 2026-12-17T18:33
- 2026-12-18T07:48 request 1 by jhf
- 2026-12-18T07:48 request 1 delivered to hibiscus (session_hibiscus_1793348926173_ffff8733f4ad20e1): jcode daemon 87753 at /Users/jhf/ssb/.jcode/runtime/jcode.sock
- 2026-12-18T07:48 request 1 acknowledged by hibiscus
- 2026-12-18T07:48 request 1 in progress by hibiscus: hug task note gwn5mm "Earlier Details, before the owner's request for a plain ticket (kept for the record): Evidence in statbus_test tmp/rc-i…"
- 2026-12-18T07:48 resolved request 1 by hibiscus
- 2026-12-18T08:01 request 2 by jhf
- 2026-12-18T08:01 request 2 delivered to hibiscus (session_hibiscus_1793348926173_ffff8733f4ad20e1): jcode daemon 87753 at /Users/jhf/ssb/.jcode/runtime/jcode.sock
- 2026-12-18T08:01 request 2 acknowledged by hibiscus
- 2026-12-18T08:02 request 2 in progress by hibiscus: hug task set gwn5mm
- 2026-12-18T08:02 resolved request 2 by hibiscus
- 2026-12-18T08:04 request 3 by jhf
- 2026-12-18T08:04 request 3 delivered to hibiscus (session_hibiscus_1793348926173_ffff8733f4ad20e1): jcode daemon 87753 at /Users/jhf/ssb/.jcode/runtime/jcode.sock
- 2026-12-18T08:04 request 3 acknowledged by hibiscus
- 2026-12-18T08:05 request 3 in progress by hibiscus: hug task note gwn5mm "Request 3 (paste-0804, shot 06): where a processing failure is stored today. (1) Once on the job, import_job.error, as …"
- 2026-12-18T08:05 resolved request 3 by hibiscus
- 2026-12-18T08:05 asked question 2 of jhf, 2 open (doing/asked -> doing/asked)
- 2026-12-18T09:28 answered asked (question 2), by jhf, for hibiscus (doing/asked -> doing/asked):
  > Proposed job message for a processing failure (check 6): 'Processing stopped at the contact step in batch 1 (rows 1-68). Nothing was imported. This is a fault in StatBus, not in your file: please report it with this job.' The technical text sits behind it for copying. The batch's rows show a red mark linking to that message, with no copy of it. Agree, or what to change?
  This seems off, processing can stop at any batch, and import is then partial. This is by design to achieve speed, which is why the analysis must be complete. Reporting with details is correct, also show screenshot of those details. Agreed on the linking, if sensible representation is available, give me details of the jsonb. And how do you trigger this? I.e. is it a known crash, or do you use an injection from our pg regress tests where you introduce an error?
- 2026-12-18T09:28 answer 1 delivered to hibiscus (session_hibiscus_1793348926173_ffff8733f4ad20e1): jcode daemon 87753 at /Users/jhf/ssb/.jcode/runtime/jcode.sock
- 2026-12-18T09:28 answer 1 acknowledged by hibiscus
- 2026-12-18T09:39 hibiscus read the answer: hug task set gwn5mm
- 2026-12-18T10:22 request 4 by jhf
- 2026-12-18T10:22 request 4 delivered to hibiscus (session_hibiscus_1793348926173_ffff8733f4ad20e1): jcode daemon 87753 at /Users/jhf/ssb/.jcode/runtime/jcode.sock
- 2026-12-18T10:22 request 4 acknowledged by hibiscus
- 2026-12-18T10:23 resolved request 4 by hibiscus
- 2026-12-18T10:27 request 5 by jhf
- 2026-12-18T10:27 request 5 delivered to hibiscus (session_hibiscus_1793348926173_ffff8733f4ad20e1): jcode daemon 87753 at /Users/jhf/ssb/.jcode/runtime/jcode.sock
- 2026-12-18T10:27 request 5 acknowledged by hibiscus
- 2026-12-18T10:27 request 5 in progress by hibiscus: hug task set gwn5mm
- 2026-12-18T10:27 resolved request 5 by hibiscus
- 2026-12-18T18:23 answered asked (question 1), by jhf, for hibiscus (doing/asked -> doing/active):
  > Approve to merge? 'Approve OK rows' now also holds back a unit's later rows when its first row has a warning; a failing batch undoes all it wrote; the database refuses a location with no unit; a one-time cleanup removes the 22 enterprises and 2 locations left behind on dev and demo. Tested on your co-worker's dev file: 66 imported, 3 held back (dev job 28 got 69 with warnings approved).
  The "Not in your file" is a presumption, no claim supports this, a statbus error does not necessitate the absence of other errors. Drop that wording. I wonder if we know if there are sensitive data in the Details - if there can be, we'll say nothing of it, people will need to review themselves.
- 2026-12-18T18:23 answer 2 delivered to hibiscus (session_hibiscus_1793348926173_ffff8733f4ad20e1): jcode daemon 87753 at /Users/jhf/ssb/.jcode/runtime/jcode.sock
- 2026-12-18T18:23 answer 2 acknowledged by hibiscus
- 2026-12-18T18:23 hibiscus read the answer: hug task note gwn5mm "Owner 2026-12-18 (answer to question 1): drop 'not in your file' (a StatBus fault does not exclude other errors in the …"
- 2026-12-18T18:26 doing/active -> doing/asked (ask)
- 2026-12-18T18:39 answered asked (question 3), by jhf, for hibiscus (doing/asked -> doing/active):
  > Approve to merge? Everything you asked is in: dependent rows carry 'Warning propagated from founding row N' / 'Error propagated from row N', keyed by founding_row_id, with a clickable icon on the cell (shots-2 05-07); a processing failure is stored once on the job, earlier batches stay imported, rows keep 'processing' and the failing batch's rows link to the message, which now ends 'This is a fault in StatBus: please report it with the details below.' (shots-3); the design is written as intent at its definitions; a one-time cleanup removes the 22 enterprises and 2 locations left on dev and demo. On yes: rebase on master, full SQL suite and import e2e, merge, CI.
  Yes, merge it.
- 2026-12-18T18:39 answer 3 delivered to hibiscus (session_hibiscus_1793348926173_ffff8733f4ad20e1): jcode daemon 87753 at /Users/jhf/ssb/.jcode/runtime/jcode.sock
- 2026-12-18T18:39 answer 3 acknowledged by hibiscus
- 2026-12-20T13:08 hibiscus read the answer: hug task note gwn5mm "Where it stands: check 12 is verified on the next RC on dev; the RC waits for 07z9tt."
- 2026-12-20T16:18 doing/active -> doing/waiting (wait)
- 2026-12-21T17:47 doing/waiting -> doing/asked (ask); was waiting_asked_by: hibiscus; waiting_on: check 12 runs after the owner cuts the next release candidate; waiting_since: 2026-12-20T16:18
- 2026-12-22T14:19 answered asked (question 4, check 12), by hibiscus, for hibiscus (doing/asked -> doing/active):
  > **Next release?** gwn5mm: Approve OK rows crashed a legal-unit import and left rows behind.
  >
  > The fix is on master. Check 12 is open: once the release reaches dev and demo, there are 0 locations and enterprises without a unit there, and your co-worker's file imports with Approve OK rows.
  > - **A. Yes, tag next-release:** checked on dev and demo after the upgrade.
  > - **B. Wait.**
  >
  > I recommend A, because the fix only reaches users with a release.
  Asked again below, word for word, by hibiscus: hug tui lists questions by when they were asked, and this puts them in review order.
- 2026-12-22T14:19 doing/active -> doing/asked (ask)
- 2026-12-23T13:48 answered asked (question 5, check 12), by jhf, for hibiscus (doing/asked -> doing/active):
  > **Next release?** gwn5mm: Approve OK rows crashed a legal-unit import and left rows behind.
  >
  > The fix is on master. Check 12 is open: once the release reaches dev and demo, there are 0 locations and enterprises without a unit there, and your co-worker's file imports with Approve OK rows.
  > - **A. Yes, tag next-release:** checked on dev and demo after the upgrade.
  > - **B. Wait.**
  >
  > I recommend A, because the fix only reaches users with a release.
  A
- 2026-12-23T13:48 answer 5 delivered to hibiscus (session_hibiscus_1793348926173_ffff8733f4ad20e1): jcode daemon 87753 at /Users/jhf/ssb/.jcode/runtime/jcode.sock
- 2026-12-23T13:49 answer 5 acknowledged by hibiscus
- 2026-12-23T16:07 doing/active -> doing/waiting (wait)
- 2026-12-23T16:07 hibiscus read the answer: hug task wait gwn5mm "the next release on dev and demo, then its failed imports are checked there"
