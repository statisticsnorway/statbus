---
id: tvmtk4
title: "Import job pages say plainly what was chosen and what went wrong"
state: "done"
type: feature
priority: ""
assignee: ["hibiscus"]
labels: []
rank: "zzzzzzzzzzz5"
created: 2026-12-17
updated: 2026-12-17
model: "claude-opus-5-5"
branch: "master"
worktree: "/Users/jhf/ssb/statbus_test"
done_at: "2026-12-19T17:55"
---

## Goal
An import job shows its date format, what it skipped and why it failed, in plain words.

## Purpose
Owner review of vtz970: 2010-02-31 was told to pick another format though its form is right, and failed jobs show Processed 0/1 and '1 ok' for rows never imported.

## Principle
One ticket for the failed-job wording and counts, to keep the task count down. Forward migration only; vtz970's migration is released to master.

## Details
Found by pawprint in ~/ssb/statbus_d/tmp/vtz970/shots/ 07a, 07b, 09. Wording: a well-formed but non-existent day, e.g. '2010-02-31 is not a real day', and the job message does not tell the person to change format when every bad date has the right form. Counts: jobs list Processed and the data page's ok count on a failed job.

## Depends on

## Acceptance
- [x] SQL test red then green: 2010-02-31 in a YYYY-MM-DD job gives a row error and job message saying it is not a real day, with no advice to change format
- [x] e2e or test red then green: a failed job's list row and data page say nothing was imported, no 'N ok' counted as imported
- [x] Owner approved screenshots in a new numbered folder
- [x] Error downloads (CSV and Excel) write each error as plain text under the file's own column name (via the job's mapping), e.g. 'birth_date: 01.02.1999 is not a date in the form YYYY-MM-DD', and empty cells when there is nothing to report; test red then green
- [x] Upload page: Simple shows the date format as a plain line with the definition's default; Advanced shows the list of four; it starts in Advanced when the job's format differs from the default; the failure message says to switch to Advanced and choose the format; e2e red then green
- [x] Job data page: the 'Not run: ...' steps line moves behind an (i) in the header ('Steps: N run, M not run'), and the header shows the job's date format (e.g. 'Dates day.month.year (17.08.2010)'); e2e red then green
- [x] A date failure message says in one short sentence why the whole job is refused: when any date can't be read for certain, nothing is imported, so no wrong date is stored; SQL test red then green
- [x] A date failure lets analysis finish: the date check marks each bad cell as a row error, every analysis step still runs, and only then the job ends as failed (never reaching review or processing). The Analysis column shows the full result (N ok, M err), so a person sees every problem in one round; SQL test red then green
- [x] Processed uses the regular display for a failed job: the bar and count of imported rows (0 when nothing was imported, the earlier batches' rows after a processing failure), not a special 'Nothing imported' text; test red then green
- [x] The date failure message leads with the issue, then the consequence, then the two remedies: '2 dates in birth_date are not in the form YYYY-MM-DD, for example row 1: 01.02.1999. When one date is in another form, the others may be read wrong too, so nothing was imported. Write the dates in your file as YYYY-MM-DD, or choose your file's date format under Advanced on the upload page, and import again.' A day that does not exist: '1 date in birth_date is not a real day: row 1 has 2010-02-31. Nothing was imported. Correct it in your file and import again.' SQL test red then green
- [x] The date failure message is three lines (issue, consequence, remedies), separated by newlines stored in the job error's jsonb string (\n), and the message box and the job list's error dialog show those line breaks (white-space: pre-line); test red then green
- [x] Analysis reports analysis only: a failed job's rows that passed analysis count as 'N ok' (green) in the jobs list's Analysis bar and the data page's counts, never 'not imported'; what was imported shows only in Processed (the red 0); rows that passed analysis have state analysed, not analysing; test red then green

## Questions
- 2026-12-18T07:38 question 1 by hibiscus to jhf (show README.md):
  Approve to merge? Import job pages: '2010-02-31 is not a real day'; failed jobs say 'Nothing imported' and 'N not imported'; error downloads are plain text under the file's own column names; upload shows the date format in Simple and lets you change it in Advanced; the job header shows its date format and 'Steps N run, M not run (i)'; the date failure says why the whole job is refused.
  answered 2026-12-18T15:07 by jhf:
    This seems out of date - but you ask again when all has landed, and presented in this task, i.e. with screenshots if anything relevant.
- 2026-12-18T10:37 question 2 by hibiscus to jhf:
  Two changes from your remarks, now checks on this ticket. (1) Today the date check runs before analysis and ends the job at once, so no other error is found; proposed: analysis runs to the end, bad dates are row errors among the rest, and the job then fails before review. (2) 'Nothing imported' is a special text for any failed job; it is also wrong now that a processing failure keeps earlier batches. Proposed: the regular bar and count of imported rows (0, or e.g. 4 of 12), in red for a failed job. Go?
  answered 2026-12-18T13:18 by jhf:
    Yes, this seems to be a break of our architecture of analysis, based on available columns.
- 2026-12-18T14:53 question 3 by hibiscus to jhf:
  Single pass needs one ownership move. birth_date and death_date belong to the legal_unit and establishment steps (priority 20), but two earlier steps need the parsed dates: date_consistency (12) and the establishment-to-legal-unit link (19), so each parses the text again. Proposal: the date_consistency step (12) owns birth_date and death_date. It reads each cell once, stores the date or a row error, then checks consistency; later steps read only the parsed dates. valid_from and valid_to stay with valid_time (10). A migration moves the two columns to that step, so new jobs' definition snapshots change; jobs already in analysis when an upgrade lands restart their analysis. Go?
  answered 2026-12-18T15:05 by jhf:
    Agreed
- 2026-12-18T19:34 question 4 by hibiscus to jhf (show 02-failed-job-message-opened.png):
  Approve to merge? Branch head 6d79d24ca on master a4adc013a, every check but this one ticked. Dates are read once, by the date step; a bad date is a row error, analysis finishes, and the job fails before review with the full Analysis counts (shots-2 01, 04). The message is three lines: issue, consequence, remedy (02, 03). Processed shows the usual bar and count in red (01). Simple shows only the date line; Advanced the formats. A custom definition without the date step is refused (test 474.7). Note: failed jobs from before this change show a grey 0% Analysis bar (01, jobs 22, 26, 27). On yes: full suite, e2e, merge, CI.
  answered 2026-12-19T14:46 by hibiscus:
    Superseded: jhf said on 2026-12-19 (answer to question 5) that approving shots-3 makes this shots-2 question obsolete.
- 2026-12-19T09:09 question 5 by hibiscus to jhf (show shots-3/02-failed-job-data-page-ok-chip-and-row-states.png):
  Approve to merge? Your request 5 is in (check 12, shots-3): a failed job's Analysis says what analysis found, '1 ok 1 warn 2 err' with ok in green, on the jobs list (01) and the data page (02); Processed alone shows what was imported, the red 0. Rows that passed now read 'analysed': analysis ends like any job's, then the job fails. Branch head 7ca56198b on today's master; the rebase also restored master's founding-row warning that an older branch migration had dropped (test 369). PG tests 148/148, jest 810, import e2e pass. Failed jobs from before this change still show a grey 0% Analysis bar (jobs 26, 27). On yes: full suite, e2e, merge, CI.
  answered 2026-12-19T14:46 by jhf:
    Yes, this green shots round three looks good. I think that makes the other question also barring shots number two obsolete.

## Requests
- 2026-12-18T13:17 request 1 by jhf:
  11-failed-job-before-download.png: Some newlines in that text would truly make it a bit less dense! And I guess jsonb can embed them?
  resolved 2026-12-18T13:17 by hibiscus:
    Yes, a jsonb string holds newlines (\n). New check 11: the date failure message is three lines, issue / consequence / remedies, and both places that show it keep the line breaks. clover does it with checks 8-10.
- 2026-12-18T13:19 request 2 by jhf:
  The architecture of analysis, full and batched passes, all collecting errors, surely this is an analysis step, and should be integrated! We are not doing multple redundant passes? I mean is going on here
  resolved 2026-12-18T13:20 by hibiscus:
    Yes, it was a redundant pass: the analysis steps already read dates in the job's form and collect row errors in both passes; vtz970 added a separate whole-file pass before analysis. Check 8 now removes it: dates stay with the steps that own them, and after analysis one job-level decision, from the errors already collected, fails the job before review. Noted on the ticket; clover confirms the plan, then builds it red then green.
- 2026-12-18T15:05 request 3 by jhf:
  Not sure we should care aboout in progress jobs.
  resolved 2026-12-18T15:06 by hibiscus:
    Dropped: no special handling for jobs mid-analysis during the upgrade; clover builds check 8 without the in-flight rule.
- 2026-12-18T15:05 request 4 by jhf:
  That requires more testing for a corner case
  resolved 2026-12-18T15:06 by hibiscus:
    Agreed and dropped with request 3: no in-flight rule, so no corner-case test.
- 2026-12-19T08:38 request 5 by jhf:
  Look at my three latest screenshots I think you overdid the precautions, when analysis is Ok it is truly ok, since analysis and processing are different steps. Now processing seeps into analysis and overdoes it - ok is ok - for analysis, but processing still clearly shows it's status.
  resolved 2026-12-19T08:39 by hibiscus:
    New check 12: Analysis says only what analysis found. In a failed job, a row that passed analysis counts as 'N ok' in green in the jobs list and on the data page, not 'not imported'; Processed alone shows what was imported (the red 0). Also in your shot: rows 3-4 still read state 'analysing' after analysis finished; they should read analysed, and check 12 covers that too. clover makes the change on the branch; I ask you again with new shots.

## Notes


Check 2 also covers: a failed job's 'N ok' chip counts rows that are in error (seen by bonehound, ~/ssb/statbus_a/tmp/gwn5mm/shots/06-failed-batch-nothing-imported.png: '3 ok' on a failed batch, 0 imported).
check 1: test/sql/472 red (tmp/tvmtk4/471-red.out) then green; 472.x: 2010-02-31 -> 'is not a real day', advice 'Correct the dates in the file', no format advice. c34322c76
check 2: failed-job.test.ts red (tmp/tvmtk4/*-red.txt, rowcounts-red.txt) then green: processedText 'Nothing imported', okRowsLabel 'not imported', rowCounts ok=0 for failed. Shots tmp/tvmtk4/shots/05, 07 (chip '1 not imported'). hibiscus' gwn5mm case (stale error_count) now reads 'N not imported'.
check 4: import.issues_text via file_column_name; 472 red/green; tmp/tvmtk4/shots/12c csv: 'birth_date: 01.02.1999 is not a date in the form YYYY-MM-DD', empty warnings ""; 12b xlsx saved
check 5: import-date-format.test.ts red then green (startsInAdvanced, labels); shots tmp/tvmtk4/shots/01,02,03,06
check 6: job-columns.test.ts stepsSummary red then green; shots tmp/tvmtk4/shots/04, 08
check 7: 472 red then green: message contains 'When a date can't be read for certain, nothing is imported, so no wrong date is stored.'; shot tmp/tvmtk4/shots/06
file:01-upload-simple-dates-line.png (125884 bytes, sha256:f1d54dc1) Review set (Excel download stays in ~/ssb/statbus_d/tmp/tvmtk4/shots/)
file:02-upload-advanced-date-format-list.png (161663 bytes, sha256:786d08f1) Review set (Excel download stays in ~/ssb/statbus_d/tmp/tvmtk4/shots/)
file:03-upload-opens-in-advanced-when-job-format-differs.png (155264 bytes, sha256:eae25635) Review set (Excel download stays in ~/ssb/statbus_d/tmp/tvmtk4/shots/)
file:04-day-first-job-data-page-header-dates-and-steps.png (107613 bytes, sha256:9a42c9c0) Review set (Excel download stays in ~/ssb/statbus_d/tmp/tvmtk4/shots/)
file:05-jobs-list-failed-job-nothing-imported.png (169076 bytes, sha256:e882e267) Review set (Excel download stays in ~/ssb/statbus_d/tmp/tvmtk4/shots/)
file:06-failed-job-message-wrong-form-points-to-advanced.png (180439 bytes, sha256:637114c5) Review set (Excel download stays in ~/ssb/statbus_d/tmp/tvmtk4/shots/)
file:07-failed-job-data-page-not-imported-and-row-errors.png (130258 bytes, sha256:5598ebaa) Review set (Excel download stays in ~/ssb/statbus_d/tmp/tvmtk4/shots/)
file:08-data-page-steps-info-opened.png (146241 bytes, sha256:7aca4f14) Review set (Excel download stays in ~/ssb/statbus_d/tmp/tvmtk4/shots/)
file:09-not-a-real-day-message.png (186845 bytes, sha256:d3b00b24) Review set (Excel download stays in ~/ssb/statbus_d/tmp/tvmtk4/shots/)
file:10-not-a-real-day-data-page.png (112050 bytes, sha256:8946445c) Review set (Excel download stays in ~/ssb/statbus_d/tmp/tvmtk4/shots/)
file:11-failed-job-before-download.png (130258 bytes, sha256:5598ebaa) Review set (Excel download stays in ~/ssb/statbus_d/tmp/tvmtk4/shots/)
file:13-jobs-list-all-jobs.png (183363 bytes, sha256:f6a9deac) Review set (Excel download stays in ~/ssb/statbus_d/tmp/tvmtk4/shots/)
file:12c-import_job_26-errors.csv (897 bytes, sha256:bcff04c4) Review set (Excel download stays in ~/ssb/statbus_d/tmp/tvmtk4/shots/)
file:README.md (2521 bytes, sha256:766a78e6) Review set (Excel download stays in ~/ssb/statbus_d/tmp/tvmtk4/shots/)
file:01-upload-simple-dates-line.png (124049 bytes, sha256:d531f3c1) replaces sha256:f1d54dc1
file:README.md (2578 bytes, sha256:255fb8d0) replaces sha256:766a78e6
af30aef3d: Simple upload date line now only 'Dates are written year-month-day, like 2010-08-17.' Advanced unchanged. No jest/e2e asserted the old text; the shot script tmp/tvmtk4/shot01.mjs asserts the exact Simple line (passed). lint 0 errors, tsc ok, jest src/app/import 33 passed. Shot 01 retaken at 1440x1000.
Correction: the Simple date line change is commit af30aef3d (pushed on feat/tvmtk4-failed-job-plain), not af30aef3d.
Correction: the Simple date line change is commit 0d4d772be (pushed on feat/tvmtk4-failed-job-plain); the previous note's af30aef3d was the parent.
d9bcc773c: e2e app/tests/e2e/import-upload-date-format.spec.ts asserts Simple shows exactly 'Dates are written year-month-day, like 2010-08-17.' with no date-format list, and Advanced lists the four forms. Red with af30aef3d's component (Received the line plus 'Another form: choose it in Advanced.', statbus_d/tmp/tvmtk4/e2e-date-red.log); green on 0d4d772be (e2e-date-green.log).
Owner 2026-12-18 (answer to question 2): yes to checks 8 and 9; the pre-analysis date pass breaks the architecture of analysis based on available columns. Check 8 is therefore built as part of the steps that own date columns, each reading its dates with import.parse_date; the job-wide failure is decided after analysis.
Finding (hibiscus, request 2): the analysis steps already read dates in the job's form, with import.safe_cast_to_date(.., date_format), in analyse_valid_time, analyse_legal_unit, analyse_establishment, analyse_date_consistency and analyse_link_establishment_to_legal_unit, writing row errors in the full and batched passes. vtz970's import.job_dates_fail is a redundant extra pass over the whole file before analysis. Check 8 therefore removes that pass and adds only a job-level decision after analysis, built from the errors the steps collected: any date error fails the job before review.
Owner 2026-12-18, single pass: each date cell's text is read exactly once, by the analysis step that owns its column; that one read gives the parsed date and, on failure, the row error under that column. Nothing re-reads or re-parses date text (the link step's safe_cast_to_date on birth_date_raw goes; it uses the parsed column). After analysis the job-level decision only counts the date errors already recorded. Any date error fails the job: no review, no approval, whatever the review setting (strict by intent).
For question 3 (clover's findings, nothing changed): (a) an upgrade stops the worker, migrates, then resumes each job where it stopped, with its old definition snapshot and the new procedure code; there is no restart rule today. For the ownership move only jobs in analysing_data matter: a row past step 12 but not yet at 20 would reach the new legal_unit step with an empty parsed birth_date and silently lose it. Rule in the same migration: rows of jobs in analysing_data with last_completed_priority >= 12 go back to 11 and rerun from date_consistency (each step clears its own keys, so rerunning is safe). Jobs in review, approved, processing or done are unaffected. (b) The second reads of birth_date/death_date text are in date_consistency (12) and the link step (19); process_* and count_empty_cells_cleared only check whether the column is given, not its value.
Owner 2026-12-18 answer 2: agreed, date_consistency (12) owns birth_date and death_date; jobs in analysis when the upgrade lands rerun from step 12. clover builds check 8 accordingly.
Owner 2026-12-18 (requests 3 and 4): jobs mid-analysis during an upgrade are not catered for; the in-flight reset rule and its test are dropped, since the corner case needs more testing than it is worth.
Owner 2026-12-18 answer 3: the merge question was out of date. Ask again once checks 8-11 have landed, with an up-to-date summary and the relevant screenshots (shots-2) attached to this task.
file:01-jobs-list-failed-job-analysis-and-processed.png (205484 bytes, sha256:80850493)
file:02-failed-job-message-opened.png (197628 bytes, sha256:e092ccc1)
file:03-not-a-real-day-message.png (189420 bytes, sha256:5c0c0711)
file:04-failed-job-data-page-all-row-errors.png (135763 bytes, sha256:66122ad5)
Checks 8-11 on feat/tvmtk4-failed-job-plain (not merged): 9f4a171e5 (10, 11: three-line message, pre-line box; 474 and jest ErrorDisplay.test.tsx red then green), af40ecf37 (9: Processed bar and count, red; failed-job.test.ts red then green), 3843076ca (8: birth/death dates owned by date_consistency, one read each, date errors fail the job after analysis whatever its review setting; 474.6 red then green; single-pass grep in the commit message), d82aa987f (8: jobs list shows a failed job's analysis counts; e2e import-failed-job-shows-full-analysis red then green). Full SQL suite run: the remaining failures (400 timing under load, 402, 404 date-dependent text, 406, 412, 418, 466) fail the same way on the parent. Shots in shots-2/ (attached).
file:shots-2-README.md (1157 bytes, sha256:42266d29)
Rebased on origin/master; head acd3253ee. 45b7b532f: 474.7 shows a custom definition mapping birth_date without date_consistency is invalid (existing mapping-step validation). acd3253ee: 402 expected gets only the column-move hunks. Full suite after rebase: only 400, 402, 404, 406, 412, 418 fail, and each fails identically with branch migrations held out (master schema). Causes: 400 es jobs over the 490 ms CI limit on this loaded machine; 402 reset() gained stopped_work and the analysed-row check changed (hold); 404 prints the analysis day (rule A message) so its expected moves daily; 406 inserts region 9999, now refused by location_region_is_not_missing; 412 stat_definition gained 4 columns; 418 expects the pre-42ffhx consistency wording.
check 8: 8566e52fd, 3dfa91185, 45b7b532f (head acd3253ee): date_consistency reads each birth/death cell once, date errors are row errors, the job fails after analysis whatever review. SQL 474.6 red /Users/jhf/ssb/statbus_d/tmp/tvmtk4/test-474-8-red.log (error_count 1, analysis incomplete, missing name not found) then green /Users/jhf/ssb/statbus_d/tmp/tvmtk4/test-474-8-green.log (error_count 2, analysis complete, states upload_completed->preparing_data->analysing_data->failed with review=always). e2e import-failed-job-shows-full-analysis red /Users/jhf/ssb/statbus_d/tmp/tvmtk4/e2e-failed-full-red.log then green /Users/jhf/ssb/statbus_d/tmp/tvmtk4/e2e-failed-full-green.log (Analysis '1 not imported 2 err'). 474.7: no date lost without the step. shots-2/01, 04.
check 9: 07c3945e6 (head acd3253ee): failed job Processed = regular bar and imported count, red. jest failed-job.test.ts red /Users/jhf/ssb/statbus_d/tmp/tvmtk4/jest-9-11-red.log then green; e2e import-failed-job-shows-full-analysis asserts the red bar and '0'. shots-2/01.
check 10: ee09e3536 (head acd3253ee): issue, consequence, remedies; per-column counts. SQL 474 red /Users/jhf/ssb/statbus_d/tmp/tvmtk4/test-474-10-red.log then green /Users/jhf/ssb/statbus_d/tmp/tvmtk4/test-474-10-green.log (474.1, 474.2, 474.5). shots-2/02, 03.
check 11: ee09e3536 (head acd3253ee): three lines with \n in the job error; 474 shows them (psql +|). JobErrorDisplay whitespace-pre-line: jest ErrorDisplay.test.tsx red /Users/jhf/ssb/statbus_d/tmp/tvmtk4/jest-9-11-red.log then green. shots-2/02, 03, 04.
Master test fixes found by tvmtk4: a4adc013a on master (402 reset stopped_work + analysed CHECK, 404 pinned analysis day 2026-06-15, 406 regular region, 412 external_ident_type columns, 418 42ffhx wording), run at master schema against slot d. tvmtk4 rebased onto it: head 6d79d24ca (402 keeps both master's and the column-move hunks). 400 left to 10wcf9.
file:paste-0831.png (180842 bytes, sha256:1405ca33) pasted from the clipboard in hug tui
file:paste-0831-2.png (50314 bytes, sha256:5325abda) pasted from the clipboard in hug tui
file:paste-0832.png (41379 bytes, sha256:5cb9d498) pasted from the clipboard in hug tui
file:shots-3/01-jobs-list-failed-job-analysis-ok.png (205482 bytes, sha256:000bd638)
file:shots-3/02-failed-job-data-page-ok-chip-and-row-states.png (134506 bytes, sha256:6b54187e)
file:shots-3/README.md (788 bytes, sha256:dd3ba611)
check 12: Branch feat/tvmtk4-failed-job-plain rebased on origin/master, head 7ca56198b (f7d06489e, dc5c1b752, 7ca56198b, plus e2e fix). Counts: a failed job's Analysis and data page chip read 'N ok' in green like any job's; only Processed shows what was imported (red 0). jest failed-job.test.ts rowCounts red statbus_d/tmp/tvmtk4/jest-12-red.log, then green; e2e import-failed-job-shows-full-analysis expects '1 ok 2 err' (green, e2e-12-green.log). Row state cause: the date-failure branch of admin.import_job_process failed the job before the analysing->analysed row update, so clean rows stayed 'analysing'. Migration 20261219134127 marks them analysed first, then fails the job. SQL 474.1 and 474.6 red (tmp/tvmtk4/test-474-12-red.diff), then green. Other failure paths: an analysis step exception stops analysis mid-step (rows stay analysing, honestly unfinished); processing failures keep 'processing' by design (gwn5mm). Also found and fixed: the branch's 20261218200714 had dropped master's founding-row warning propagation from import_job_process (test 369 red); 7ca56198b restores it. Full ./dev.sh test pg: 148/148 passed. lint 0 errors, tsc ok, jest 810 passed, import e2e 5 passed. Shots: shots-3 (attached), job 45: '1 ok 1 warn 2 err', rows 3 and 4 analysed.
check 3: jhf approved 2026-12-19 (answer to question 5): shots-3 (check 12), on top of shots/ and shots-2
Merge rebase: re-timed 3 migrations to 20261219134124-126, after master's 20261219025807. There is no function overlap with 8rjgej. PG suite green (148), 4xx 402-479 green after 470's expected file was updated to analysed rows (check 12, e1022f94). App lint, tsc and jest are green. Local e2e: the 500 came from my base URL. Slot d serves via Caddy at https://d.localhost:3071 (PUBLIC_BROWSER_REST_URL), and the bare dev server on 3077 has no working /rest proxy. That is local env, not the branch. Two specs (cell-issue-icon, shows-every-warning) need loaded units in the dev DB, which was freshly recreated without data, so they are unrunnable locally. Browser Specs dispatched on the branch (Images run 50543195844).
landed bfa9659 on master 2026-12-19: import: a failed job says plainly what went wrong and that nothing was imported…
landed e4c1cbb on master 2026-12-19: import: Simple upload date line states only the format (tvmtk4)
landed fa7e596 on master 2026-12-19: test(e2e): Simple upload states the date form in one line, Advanced lists the…
landed 08d6779 on master 2026-12-19: import: a date failure message reads issue, consequence, remedies on three lines…
landed 3551ff7 on master 2026-12-19: import: a failed job's Processed shows the regular bar and count, in red (tvmtk4…
landed b33d627 on master 2026-12-19: import: each date cell is read once by its owning step; a date error fails the…
landed 0788773 on master 2026-12-19: import: the jobs list shows a failed job's full analysis counts (tvmtk4 check 8)
landed cb383c4 on master 2026-12-19: test: a custom definition that maps birth_date without date_consistency is…
landed 261d3fe on master 2026-12-19: test: 402 expects the birth and death dates among the date_consistency step's…
landed eca15e6 on master 2026-12-19: import: a date-failed job's analysis ends like any other's, its clean rows…
landed 8d60f55 on master 2026-12-19: import: a failed job's analysis counts its clean rows as ok, like any job's…
landed f08ed0b on master 2026-12-19: test(e2e): the data view spec reads the steps not run behind the header's (i)…
landed 3b554cf on master 2026-12-19: import: restore master's founding-row warning and design comments in…
landed ad68d13 on master 2026-12-19: migrations: re-time tvmtk4's migrations after master's 20261219025807 (tvmtk4)
landed 8b89f79 on master 2026-12-19: test: 470 expects a date-failed job's clean rows analysed, like any job's…
Landed on master at 8b89f79ff. CI for 8b89f79ff: Browser Specs 50546988737 success, Images 50546456801 success, app build 50546456818 success. Go Test 50546456874 failed on 3y64xw's lint, red since d88bd968c and fixed by abf7064aa. PG Tests 50546988744 was cancelled (superseded). CI for abf7064aa, which contains tvmtk4: PG Tests 50548044343 success. Its Browser Specs 50548044281 failed only on regions-download-columns, a 2-min timeout. The app code is identical to 8b89f79ff, where that spec passed, so this is not tvmtk4. Reported to hibiscus.
Reflection (open, 2026-12-19, tulip): The merge brief did not say that slot d's e2e base URL is https://d.localhost:3071 via Caddy. I used the dev server on 3077, whose /rest proxy returns 500, and lost about an hour to sign-in timeouts. The brief also did not say that a recreated dev DB lacks the e2e user and the loaded units that some import specs need, so local e2e is only partial after a rebuild. Browser Specs on CI was the real check.
## History
- 2026-12-17T18:21 todo -> doing/active (take)
- 2026-12-18T07:38 doing/active -> doing/asked (ask)
- 2026-12-18T10:37 asked question 2 of jhf, 2 open (doing/asked -> doing/asked)
- 2026-12-18T13:17 request 1 by jhf
- 2026-12-18T13:17 request 1 not delivered to jcode-d: no jcode session named jcode-d on this machine
- 2026-12-18T13:17 request 1 delivered to hibiscus (session_hibiscus_1793348926173_ffff8733f4ad20e1): jcode daemon 87753 at /Users/jhf/ssb/.jcode/runtime/jcode.sock
- 2026-12-18T13:17 request 1 acknowledged by hibiscus
- 2026-12-18T13:17 request 1 in progress by hibiscus: hug task set tvmtk4
- 2026-12-18T13:17 resolved request 1 by hibiscus
- 2026-12-18T13:18 answered asked (question 2), by jhf, for hibiscus (doing/asked -> doing/asked):
  > Two changes from your remarks, now checks on this ticket. (1) Today the date check runs before analysis and ends the job at once, so no other error is found; proposed: analysis runs to the end, bad dates are row errors among the rest, and the job then fails before review. (2) 'Nothing imported' is a special text for any failed job; it is also wrong now that a processing failure keeps earlier batches. Proposed: the regular bar and count of imported rows (0, or e.g. 4 of 12), in red for a failed job. Go?
  Yes, this seems to be a break of our architecture of analysis, based on available columns.
- 2026-12-18T13:18 answer 1 delivered to hibiscus (session_hibiscus_1793348926173_ffff8733f4ad20e1): jcode daemon 87753 at /Users/jhf/ssb/.jcode/runtime/jcode.sock
- 2026-12-18T13:18 answer 1 acknowledged by hibiscus
- 2026-12-18T13:19 hibiscus read the answer: hug task note tvmtk4 "Owner 2026-12-18 (answer to question 2): yes to checks 8 and 9; the pre-analysis date pass breaks the architecture of a…"
- 2026-12-18T13:19 request 2 by jhf
- 2026-12-18T13:19 request 2 not delivered to jcode-d: no jcode session named jcode-d on this machine
- 2026-12-18T13:19 request 2 delivered to hibiscus (session_hibiscus_1793348926173_ffff8733f4ad20e1): jcode daemon 87753 at /Users/jhf/ssb/.jcode/runtime/jcode.sock
- 2026-12-18T13:20 request 2 acknowledged by hibiscus
- 2026-12-18T13:20 request 2 in progress by hibiscus: hug task note tvmtk4 "Finding (hibiscus, request 2): the analysis steps already read dates in the job's form, with import.safe_cast_to_date(.…"
- 2026-12-18T13:20 resolved request 2 by hibiscus
- 2026-12-18T14:53 asked question 3 of jhf, 2 open (doing/asked -> doing/asked)
- 2026-12-18T15:05 answered asked (question 3), by jhf, for hibiscus (doing/asked -> doing/asked):
  > Single pass needs one ownership move. birth_date and death_date belong to the legal_unit and establishment steps (priority 20), but two earlier steps need the parsed dates: date_consistency (12) and the establishment-to-legal-unit link (19), so each parses the text again. Proposal: the date_consistency step (12) owns birth_date and death_date. It reads each cell once, stores the date or a row error, then checks consistency; later steps read only the parsed dates. valid_from and valid_to stay with valid_time (10). A migration moves the two columns to that step, so new jobs' definition snapshots change; jobs already in analysis when an upgrade lands restart their analysis. Go?
  Agreed
- 2026-12-18T15:05 answer 2 delivered to hibiscus (session_hibiscus_1793348926173_ffff8733f4ad20e1): jcode daemon 87753 at /Users/jhf/ssb/.jcode/runtime/jcode.sock
- 2026-12-18T15:05 answer 2 acknowledged by hibiscus
- 2026-12-18T15:05 hibiscus read the answer: hug task note tvmtk4 "Owner 2026-12-18 answer 2: agreed, date_consistency (12) owns birth_date and death_date; jobs in analysis when the upgr…"
- 2026-12-18T15:05 request 3 by jhf
- 2026-12-18T15:05 request 3 not delivered to jcode-d: no jcode session named jcode-d on this machine
- 2026-12-18T15:05 request 3 delivered to hibiscus (session_hibiscus_1793348926173_ffff8733f4ad20e1): jcode daemon 87753 at /Users/jhf/ssb/.jcode/runtime/jcode.sock
- 2026-12-18T15:05 request 4 by jhf
- 2026-12-18T15:05 request 4 not delivered to jcode-d: no jcode session named jcode-d on this machine
- 2026-12-18T15:05 request 4 delivered to hibiscus (session_hibiscus_1793348926173_ffff8733f4ad20e1): jcode daemon 87753 at /Users/jhf/ssb/.jcode/runtime/jcode.sock
- 2026-12-18T15:06 request 3 acknowledged by hibiscus
- 2026-12-18T15:06 request 4 acknowledged by hibiscus
- 2026-12-18T15:06 request 3 in progress by hibiscus: hug task note tvmtk4 "Owner 2026-12-18 (requests 3 and 4): jobs mid-analysis during an upgrade are not catered for; the in-flight reset rule …"
- 2026-12-18T15:06 request 4 in progress by hibiscus: hug task note tvmtk4 "Owner 2026-12-18 (requests 3 and 4): jobs mid-analysis during an upgrade are not catered for; the in-flight reset rule …"
- 2026-12-18T15:06 resolved request 3 by hibiscus
- 2026-12-18T15:06 resolved request 4 by hibiscus
- 2026-12-18T15:07 answered asked (question 1), by jhf, for hibiscus (doing/asked -> doing/active):
  > Approve to merge? Import job pages: '2010-02-31 is not a real day'; failed jobs say 'Nothing imported' and 'N not imported'; error downloads are plain text under the file's own column names; upload shows the date format in Simple and lets you change it in Advanced; the job header shows its date format and 'Steps N run, M not run (i)'; the date failure says why the whole job is refused.
  This seems out of date - but you ask again when all has landed, and presented in this task, i.e. with screenshots if anything relevant.
- 2026-12-18T15:07 answer 3 delivered to hibiscus (session_hibiscus_1793348926173_ffff8733f4ad20e1): jcode daemon 87753 at /Users/jhf/ssb/.jcode/runtime/jcode.sock
- 2026-12-18T15:07 answer 3 acknowledged by hibiscus
- 2026-12-18T17:22 hibiscus read the answer: hug task note tvmtk4 "Owner 2026-12-18 answer 3: the merge question was out of date. Ask again once checks 8-11 have landed, with an up-to-da…"
- 2026-12-18T19:34 doing/active -> doing/asked (ask)
- 2026-12-19T08:38 request 5 by jhf
- 2026-12-19T08:38 request 5 not delivered to jcode-d: no jcode session named jcode-d on this machine
- 2026-12-19T08:38 request 5 delivered to hibiscus (session_hibiscus_1793348926173_ffff8733f4ad20e1): jcode daemon 87753 at /Users/jhf/ssb/.jcode/runtime/jcode.sock
- 2026-12-19T08:38 request 5 acknowledged by hibiscus
- 2026-12-19T08:39 request 5 in progress by hibiscus: hug task set tvmtk4
- 2026-12-19T08:39 resolved request 5 by hibiscus
- 2026-12-19T09:09 asked question 5 of jhf, 2 open (doing/asked -> doing/asked)
- 2026-12-19T09:09 handed to hibiscus: seedling's session went silent (last seen 2026-12-02 12:47)
- 2026-12-19T14:46 answered asked (question 5), by jhf, for hibiscus (doing/asked -> doing/asked):
  > Approve to merge? Your request 5 is in (check 12, shots-3): a failed job's Analysis says what analysis found, '1 ok 1 warn 2 err' with ok in green, on the jobs list (01) and the data page (02); Processed alone shows what was imported, the red 0. Rows that passed now read 'analysed': analysis ends like any job's, then the job fails. Branch head 7ca56198b on today's master; the rebase also restored master's founding-row warning that an older branch migration had dropped (test 369). PG tests 148/148, jest 810, import e2e pass. Failed jobs from before this change still show a grey 0% Analysis bar (jobs 26, 27). On yes: full suite, e2e, merge, CI.
  Yes, this green shots round three looks good. I think that makes the other question also barring shots number two obsolete.
- 2026-12-19T14:46 answer 4 delivered to hibiscus (session_hibiscus_1793348926173_ffff8733f4ad20e1): jcode daemon 87753 at /Users/jhf/ssb/.jcode/runtime/jcode.sock
- 2026-12-19T14:46 answer 4 acknowledged by hibiscus
- 2026-12-19T14:46 answered asked (question 4), by hibiscus, for hibiscus (doing/asked -> doing/active):
  > Approve to merge? Branch head 6d79d24ca on master a4adc013a, every check but this one ticked. Dates are read once, by the date step; a bad date is a row error, analysis finishes, and the job fails before review with the full Analysis counts (shots-2 01, 04). The message is three lines: issue, consequence, remedy (02, 03). Processed shows the usual bar and count in red (01). Simple shows only the date line; Advanced the formats. A custom definition without the date step is refused (test 474.7). Note: failed jobs from before this change show a grey 0% Analysis bar (01, jobs 22, 26, 27). On yes: full suite, e2e, merge, CI.
  Superseded: jhf said on 2026-12-19 (answer to question 5) that approving shots-3 makes this shots-2 question obsolete.
- 2026-12-19T14:46 answer 4 in progress by hibiscus: hug task answer tvmtk4 4 "Superseded: jhf said on 2026-12-19 (answer to question 5) that approving shots-3 makes this shots-2 question obsolete."
- 2026-12-19T17:55 doing/active -> done (done); was doing_since: 2026-12-17T18:21
