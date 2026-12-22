---
id: 6xfw8b
title: "Identifier clashes: download them and fix them with a correction job"
state: "doing"
type: feature
priority: ""
assignee: ["hibiscus"]
labels: ["plan","next-release"]
rank: "000000000033"
created: 2026-12-03
updated: 2026-12-03
doing_since: "2026-12-03T13:06"
stage: "asked"
model: "claude-opus-5-5"
branch: "master"
worktree: "/Users/jhf/ssb/statbus"
held_by: ["hibiscus"]
asked_for: "jhf"
asked_since: "2026-12-22T15:32"
asked_by: "hibiscus"
asked_check: "6"
asked_what: "**Part A, downloads by kind of error: land it?**\n\nOn a failed job, Download gives the rows by kind, each with its count, as CSV or Excel: Identifier mismatch, Identifier conflict, Other errors, OK rows, All rows. The palette has the same choices. Shots 01 to 04.\n\nShots are attached as shots-review-1/*. To try it yourself, job 6 on slot d still has its errors: https://d.localhost:3071/import/jobs/try_it_legal_units_2026/data\n\nIt works. One thing confuses (finding 7, shot 04): after the units are corrected, the menu counts against the registry as it is now, while the table still shows the errors from the run. Corrected rows then download under Other errors.\n- **A. Land it, with finding 7 fixed:** the menu uses the errors from the run, like the table.\n- **B. Land it as it is.**\n- **C. Change something else:** say what.\n- **D. Drop it.**\n\nI recommend A."
---

## Goal
A person downloads a failed job's identifier clashes, corrects them in a correction job, and reruns the failed job.

## Purpose
Owner workflow 2026-12-03: units loaded one year with wrong identifiers make next year's import fail, because an identifier changed or points at another unit. Normal update jobs never change or remove a stored identifier (they may use any unique subset), so today there is no principled way to correct one.

## Principle
Principled blocks, not machinery: the correction job is its own import type and is not linked to the failed job; the person reruns the failed job with clone settings and upload. Every identifier given must match as strictly as in a normal upload. History of a change lives in the unit's notes (added, never replacing); old identifiers are not kept as disabled rows. Unresolved rows are errors, so the person iterates: download errors, fix, upload again. Normal update jobs keep never removing identifiers.

## Details
Branch fix-invalid-identifiers (pushed, 0f2d1487a, 13 commits, 82 files, about 7800 lines; last work 2026-12-05; 60 commits behind master; worktree ~/ssb/statbus_j). The owner is not happy with the flow (request 2, 2026-12-18): it grew convoluted through the 12-03..12-05 iterations and needs an interactive design talk before it lands. The branch as it stands:
A. Downloads of a failed job, named as the errors lead: Identifier mismatch (the row finds one unit, one value differs from the stored), Identifier conflict (the row finds two units), Other errors, OK rows, All rows. Data page Download menu and palette sub-page.
B. The mismatch file: one line per failed row and unit, with <code>_existing, <code>_upload and an empty right value <code>, plus notes. The right value decides: equal to the stored value means the file was wrong; another value changes the stored identifier with a note on the unit.
C. An identifier_correction import job (own mode and definition, update only, no time frame, one batch so swaps work) applies the changes and writes 'code old -> new: note' to the unit's notes.
D. Apply corrections to job X: makes a new job derived from the failed one (derived_from_job_id) holding only its identifier-failed rows with the right values written in; the failed job is never changed. Apply / Not now panel, Derived from in job details and list, palette items Apply corrections and Clone identifier error rows.
E. Unit page: editing an identifier goes through public.external_ident_correct, with an optional note to the unit's notes; What now? help in error cells links to the unit for a few rows.
F. Smaller fixes: messages name units by identifiers, a unit named in an error opens in a new tab, Firefox dev fix.
Conflicts (two units) have no correction design yet. The first agreed flow (2026-12-03) is in this file's git history.

## Depends on

## Acceptance
- [x] [Owner] jhf approves the flow agreed on 2026-12-03 (this file's git history); approval starts the build
- [x] A failed job's Identifier mismatch download (CSV and Excel) holds only mismatch rows with the columns in Details B; Other errors holds the remaining error rows (SQL and vitest)
- [x] A correction job changes identifiers incl. a swap and adds notes; a missing new value or note, or a mismatched existing value or unit_type, is an error; under Empty clears an empty new value removes the identifier; the demo example file imports as designed (SQL test red then green)
- [x] Rerunning the failed job with clone settings and upload imports the rows that failed before (SQL test)
- [x] The data page Download menu, the palette Download sub-page and 'Create job to correct identifiers' observed in Chromium and Firefox, screenshots read and attached
- [ ] [Owner] After the whole branch is rebased onto master (owner decision 2026-12-21), jhf reviews it on slot d and decides part by part (A-F) what lands, what is cleaned up first and what is dropped; each decision is recorded here and leads to that part's landing in check 7
- [ ] The parts jhf keeps land as he decides in check 6, one reviewable change at a time: full SQL suite and e2e green, owner approves from fresh screenshots

## Requests
- 2026-12-17T17:23 request 1 by jhf (see qtx2xm request 1):
  resolved 2026-12-17T20:59 by hibiscus:
    Lint fixed by hibiscus: Goal one sentence, Purpose and Principle added where missing, 5g93bt's long title shortened (old title and goal moved to Details), 6xfw8b's old goal moved to Details; board upgrade removed the empty group: line from 859 tasks after qdmf0f's two later 'Acceptance criteria' headings were named so hug can read it.
- 2026-12-18T19:04 request 2 by jhf:
  This work is in a branch I presume - I'm not happy with it yet - i.e. the flow got convoluted, and I need to interactively talk to someone about this design and how to land this branch.
  resolved 2026-12-18T19:05 by hibiscus:
    Yes, it is on branch fix-invalid-identifiers (pushed, 0f2d1487a, not merged, 60 commits behind master). Details now describe the branch as it stands, in six parts A-F (downloads by error kind, mismatch file with a right value, correction job, apply to a derived copy of the failed job, unit-page edit with a note, small fixes). New check 6: you and hibiscus settle the design interactively (which parts land, in what order, conflicts); check 7: landing as agreed. hibiscus is available for that talk now, in the jcode console.
- 2026-12-20T14:52 request 3 by jhf:
  Will pick this up after other work. needs rebase on master then, and then I'll review and rethink it then.
  resolved 2026-12-20T14:52 by hibiscus:
    Noted on the ticket: on hold until you pick it up; it will be rebased on master first, then you review.

## Questions
- 2026-12-19T08:51 question 1 by hibiscus to jhf:
  How should the identifier-clash branch land? My proposal: land A (downloads named by error kind), E (unit-page identifier edit with a note) and F (small fixes) first, each on its own; keep C (the correction job) only for changing stored identifiers, and when the file was wrong you fix the file and rerun with clone settings and upload, as agreed on 2026-12-03; drop D (the derived copy of the failed job, its Apply / Not now panel and Derived from), where most of the tangle is; conflicts (a row finding two units) are fixed on the unit page (E) for now, with no design of their own. Yes, or which parts differ? I am also available to talk it through live.
  answered 2026-12-21T17:44 by hibiscus:
    Superseded (recorded by hibiscus): jhf decided B in the console on 2026-12-21: rebase the whole branch onto master first, then review it on slot d and decide part by part what lands, what is cleaned up and what is dropped. Checks 6 and 7 were rewritten for that.
- 2026-12-21T18:18 question 2 by hibiscus to jhf (check 6):
  **Ready for your part-by-part review** (check 6). The identifier-clash branch is rebased onto master and green.
  
  Branch fix-invalid-identifiers at ba00de85a: PG Tests 50917774753, app build and lint 50917769934, and Go Test 50878357269 (at dd08f6ab8) all pass. Slot d runs it on a fresh database at https://d.localhost:3071. hamster's note on this ticket has the conflict resolutions and logs.
  
  The parts, as named in the 2026-12-19 question:
  - **A:** downloads named by error kind.
  - **C:** the correction job for stored identifiers.
  - **D:** the derived copy of a failed job, with Apply / Not now and Derived from.
  - **E:** the unit-page identifier edit with a note.
  - **F:** small fixes.
  
  For each part, answer one of:
  - **land:** it lands as its own change, with screenshots;
  - **clean up first:** say what;
  - **drop.**
  
  When you want to look, I can bring screenshots of any part, or walk through it with you live.
  answered 2026-12-22T14:17 by hibiscus:
    Withdrawn by hibiscus: slot d's database was empty, so there was nothing to review, and part B was missing from the list. Asked again, one question per part, once screenshots are attached.
- 2026-12-22T15:32 question 3 by hibiscus to jhf (check 6):
  **Part A, downloads by kind of error: land it?**
  
  On a failed job, Download gives the rows by kind, each with its count, as CSV or Excel: Identifier mismatch, Identifier conflict, Other errors, OK rows, All rows. The palette has the same choices. Shots 01 to 04.
  
  Shots are attached as shots-review-1/*. To try it yourself, job 6 on slot d still has its errors: https://d.localhost:3071/import/jobs/try_it_legal_units_2026/data
  
  It works. One thing confuses (finding 7, shot 04): after the units are corrected, the menu counts against the registry as it is now, while the table still shows the errors from the run. Corrected rows then download under Other errors.
  - **A. Land it, with finding 7 fixed:** the menu uses the errors from the run, like the table.
  - **B. Land it as it is.**
  - **C. Change something else:** say what.
  - **D. Drop it.**
  
  I recommend A.
- 2026-12-22T15:32 question 4 by hibiscus to jhf (check 6):
  **Part D, Apply corrections (a new job made from the failed one): keep it or drop it?**
  
  This one decides the most, so it comes before the correction job itself. When a correction job finishes, a panel offers 'Apply corrections to job ...' or 'Not now'. Apply copies the failed job's identifier rows into a new job, with the right values written in, and runs it. Shots 11 to 17 and 23.
  
  It works, but three of the seven findings are here:
  - finding 3: What now? tells the person to choose Clone identifier error rows, and that choice is gone once the units are fixed;
  - finding 4: a correction job made on its own cannot be applied to a failed job, because the list only has finished ones;
  - finding 6: right after Apply, the page lacks the definition and the link to the source job.
  
  The options:
  - **A. Drop it:** the person corrects the stored identifiers, then reruns the failed job with Clone settings and upload. That is the flow agreed on 2026-12-03, where the correction job is not linked to the failed job. Where the file was wrong, they fix their own file. The panel, 'Derived from' and the two palette choices go.
  - **B. Keep it, with the three findings fixed:** fewer steps for the person, and more kinds of job to understand and maintain.
  
  I recommend A. It is the principle written on this ticket, and most of what felt convoluted is in this part.
- 2026-12-22T15:32 question 5 by hibiscus to jhf (check 6):
  **Parts B and C, the mismatch file and the correction job: land them?**
  
  The person downloads the mismatch file, writes the right value on each line with a note on why, creates an Identifier correction job from the palette, and uploads the file. Stored identifiers change, and each change goes into the unit's notes. Shots 05 to 10.
  
  It works. Two texts are wrong:
  - finding 1 (shot 08): the page says valid_from and valid_to are required; a correction file has neither;
  - finding 5 (shots 09, 10): the page says an empty line changes nothing, and also that it is an error.
  
  The options:
  - **A. Land them, with both texts fixed,** and an empty line meaning 'not decided, changes nothing' everywhere. If part D is dropped, the page's text about Apply goes too.
  - **B. Land them, but an empty line is an error** everywhere, so no line is forgotten.
  - **C. Change something else:** say what.
  - **D. Drop them:** identifiers are then corrected only one unit at a time, on the unit page (part E).
  
  I recommend A. A person can then fill in the lines they are sure of and upload the rest later.
- 2026-12-22T15:32 question 6 by hibiscus to jhf (check 6):
  **Part E, correct an identifier on the unit's page: land it?**
  
  The pencil beside an identifier lets a person change, remove or add it, with an optional note on why. The unit's notes keep the old value, the new value, who and when. A value that another unit has is refused, and that unit is named. Shots 18 to 22.
  
  It works. One defect (finding 2, shot 19): when a save is refused, the typed note is lost, and only the new value stays.
  - **A. Land it, with the note kept.**
  - **B. Change something else:** say what.
  - **C. Drop it.**
  
  I recommend A. It is also the only way to fix a stored identifier behind a conflict (a row that finds two units), because the correction file covers only mismatches.
- 2026-12-22T15:32 question 7 by hibiscus to jhf (check 6):
  **Part F, 'What now?' on an error: land it?**
  
  Opening an identifier error shows 'What now?', with steps for a wrong file and for a wrong stored value, and links that open the units in a new tab. Shots 24 to 27.
  
  It works in Chromium and Firefox. Its last step names Clone identifier error rows, which belongs to part D and disappears once the units are fixed (finding 3).
  - **A. Land it, with the steps matching your answer on part D:** if D is dropped, the last step becomes Clone settings and upload.
  - **B. Land it with shorter text:** say what should go.
  - **C. Drop it.**
  
  I recommend A.

## Notes
2026-12-03: flow agreed with jhf step by step in session piglet. Code facts: helper_process_external_idents never deletes an identifier (MERGE skips empty cells); Empty clears applies only to temporal tables; unit_notes (one row per unit) has no import column today.

check 1: jhf approved the agreed flow in Details at 2026-12-03 15:09 in session piglet
Red 2026-12-03 15:13 on slot j (branch fix-invalid-identifiers, base 9ac27ea79): test/sql/464_identifier_clashes_and_correction_job.sql loads 4 LUs, next year's job fails rows 1-2 on identifier clashes and row 3 on a bad date; then ERROR: function public.import_job_identifier_clashes(integer) does not exist; no identifier_correction definition. Log: statbus_j/tmp/6xfw8b-red.log.
check 2: Test 464.2-464.3 (import_job_identifier_clashes, _clash_columns, _clash_file) hold only clash rows with Details-3 columns; errors-without-clashes excludes them; jest import-download-query.test.ts passes. Commits 94ab71cf2, b1662264f on fix-invalid-identifiers.
check 3: Test 464.4-464.6 and 464.8: change, swap, notes, the 5 error rows, Empty clears removal, header refusal; demo csv imports with change+swap+removal and notes. Red tmp/6xfw8b-red.log, green tmp/test-6xfw8b-464b.log; fast suite green tmp/test-6xfw8b-fast2.log.
check 4: Test 464.7: import_job_clone_settings_and_upload of the failed job imports ALFA AS and BETA AS.
check 5: Chromium and Firefox via tmp/6xfw8b-shots.mjs on slot j (job fixids_2026): menu shows Errors without identifier clashes (1), Identifier clashes (2), OK rows, All rows; palette Download job sub-page same; Create job to correct identifiers opens upload page. Screenshots read: statbus_j/tmp/6xfw8b-shots/{chromium,firefox}-*.png.
Only identifier_correction_demo.csv ships: app/public/demo has no .xlsx demo for any job, so Details 9's .xlsx was left out. Excel downloads of the clash file work. Branch fix-invalid-identifiers (94ab71cf2, b1662264f) is not pushed and waits for hibiscus's go. Slot j dev server https://j.localhost:3131, jobs fixids_2025/fixids_2026, ready for jhf's visual test.
jhf review 2026-12-04: rebased on origin/master (42ffhx cell triangles); job list links correction jobs to /import/upload/<slug> and shows 'No time frame' (34aef82bf); messages name units by identifiers, not ids: forward migration 20261204111837 for released analyse_external_idents + own migration edited. Tests 462/464 green.
jhf 2026-12-04: errors lead with their kind (Identifier mismatch/conflict/taken, plus Identifier not found, Unit type mismatch, Note missing, New value missing, Last identifier, Identifier changed twice, New value given twice), quote values and names, and show the file's identifiers and each unit's identifiers. What now? popover (lib/import-issue-help.ts) in the expanded Errors cell and the cell-triangle popover; clash Excel has a 'What now' sheet. Commit 59e8b65b7; fast suite diffs were only these messages (112, 300, 309, 311, 314 accepted). Screenshots tmp/6xfw8b-shots/chromium-what-now-*.png. Follow-up: kcy1r0 (fix in the data table).
jhf 2026-12-04: What now? adds 'If the stored value is wrong, for one or a few units' with links to the unit's General info page (found by its identifiers). Unit page identifier edits go through public.external_ident_correct: optional note; the unit's notes get 'code old → new: note', or '(by NAME)' without a note; the shared line is public.identifier_change_text, used by the correction job too. Test 464.9; fast suite green (tmp/test-6xfw8b-fast4.log); Chromium flow tmp/6xfw8b-shots/chromium-unit-*.png. Commit 388c65119.
For hibiscus, from piglet (status 17:40Z): nothing committed or pushed since 388c65119. Building jhf's new design. The clash file gets a fix column (existing/upload) and one line per unit found; corrections apply to a copy of the failed job and never change the original; tracking is a single derived_from_job_id. Uncommitted on fix-invalid-identifiers: migration 20261204172435 (derived_from_job_id, clone with only some rows, import_job_apply_identifier_corrections, import_job_identifier_error_rows, a computed field corrections_applied_job_id), edits to 20261203151612, test 464 rewritten. Frontend in progress: palette items 'Apply corrections to job X' and 'Clone identifier error rows…', an Apply / Not now panel on a finished correction job, and 'Derived from' in the job details. Next: re-check test 464's accepted output (accepted, not yet reviewed line by line), the help and doc texts, doc-db, the fast suite, a browser check, a commit, and a report to jhf. No push without hibiscus's go.
Before push: re-timestamp this branch's migrations (20261203151612, 20261204111837, 20261204121502, 20261204172435) to be newer than every migration on origin/master; duckling adds 20261204174254 and mushroom 20261204173803 (hibiscus, 17:47Z).
04355a0bb (local, unpushed): corrections apply to a copy of the failed job. fix column (existing/upload), one line per unit found; import_job_apply_identifier_corrections + derived_from_job_id + clone with p_row_ids + corrections_applied_job (PostgREST relationship). App: Apply corrections / Not now panel, palette Apply corrections and Clone identifier error rows…, Derived from, jobs list tones down applied. Defect fixed on the way: identifier_clash_count counted lines, not rows (test 464: 4 before, 3 after). Browser check (tmp/6xfw8b-apply.mjs, shots tmp/6xfw8b-shots/apply-*.png): download → fill → create from failed job → panel → Apply → job 13 4 ok → 'Applied to job' → list toned down. Fresh scenario reset for jhf (jobs 14, 15). Fast suite rerun running. Before push: retimestamp migrations after master's newest.
CI 04355a0bb (branch): app build & lint success, Go Test success, pg_regress fast suite 153 ok / 0 not ok (stamp recorded); run marked cancelled because the job's 30-min timeout hit the following Live-database tests step (no seed image for a branch commit, migrations replayed). Waiting for jhf to test the Apply flow on slot j (jobs 14/15).
Unit pages opened in a new tab from an import error showed 'Something went wrong' in Firefox until reloaded. Cause: React's development build calls performance.measure with a negative end, which Firefox rejects (https://github.com/vercel/next.js/issues/86060). Fixed with a script that runs on the development server only, in 9975c6547. Firefox repro tmp/6xfw8b-newtab-ff.mjs: 3/3 failed without the fix, 0/3 with it. New-tab link: a9f580d7a.
Design change with jhf (2026-12-05): mismatch and conflict are split. df846b8b8: identifier mismatch file, one line per failed row, no fix column; the right value is the one decision (stored = file wrong, other = register changes with note; always written into the rerun copy; empty = not decided). Conflict rows stay with other errors until designed separately. Browser check tmp/6xfw8b-mismatch.mjs passed. Scenario reset: jobs 19 legal_units_2024, 20 legal_units_2025.
cc98d4524: the Download menu names the failed-row sections the same way the error messages start: Identifier mismatch, Identifier conflict, Other errors (jhf). import.job_identifier_findings is the shared block, and public.import_job_identifier_conflicts and identifier_conflict_count are new. Browser check tmp/6xfw8b-sections.mjs passed.
To design with conflicts (from hibiscus): the cross-type clash message 'Identifier already used by a Establishment: {"tax_ident_raw": ...}' (test 300 row 3, master's text) doesn't lead with a kind or name the unit yet.
CI on 0f2d1487a (rebased onto master, migrations 20261205011001-005): Fast Tests 47459889079, Go Test 47459893049 and app build & lint 47459863708 all completed with success.
Owner request 3 (2026-12-20): on hold until other work is done; then rebase on master, and he reviews and rethinks it.
Owner decision 2026-12-21 (console): B. Rebase the whole branch fix-invalid-identifiers onto master first, then clean up, split and merge incrementally according to the owner's findings. Rebase delegated to a worker on slot d (no remote boxes).
Rebased branch fix-invalid-identifiers now at ba00de85a (on dd08f6ab8 by fish). 108_test_code_gen failed in CI (PG Tests 50878344246) because its expected output was made on slot d after a migration down/up round trip, which used up sequence ids (definition 24, where a fresh migration gives 23). Slot d DB recreated: 108 failed exactly as in CI, the CI output was accepted and 108 passes; the 13 tests the branch changes, 464 included, pass on the fresh DB. App: tsc, lint (0 errors, 5 warnings as on master), 121 suites/824 tests pass. CI at ba00de85a: PG Tests 50917774753 success, app build & lint 50917769934 success; Go Test 50878357269 success at dd08f6ab8. How fish resolved conflicts: the branch's migrations were moved to 20261221190001..005, after master's; master's changed functions (analyse_external_idents, import_job_clone_settings) were taken from master with the branch's changes applied on top; the mismatch/conflict counts now include failed jobs. Logs: statbus_d tmp/6xfw8b/ (rebase-notes.md, test-108-{red,fresh,green}.log, test-branch.log, app-checks.log, ci-art/). Slot d (https://d.localhost:3071) is running the branch for review.
file:shots-review-1/01-failed-job-page.png (150771 bytes, sha256:14b345c4) Review part by part on slot d: README, 27 screenshots, CSV files
file:shots-review-1/02-download-menu.png (163734 bytes, sha256:98f643ab) Review part by part on slot d: README, 27 screenshots, CSV files
file:shots-review-1/03-palette-download.png (151789 bytes, sha256:99fde36f) Review part by part on slot d: README, 27 screenshots, CSV files
file:shots-review-1/04-download-menu-after-fixes.png (158745 bytes, sha256:546fb1ef) Review part by part on slot d: README, 27 screenshots, CSV files
file:shots-review-1/05-mismatch-file.png (31591 bytes, sha256:c50203a5) Review part by part on slot d: README, 27 screenshots, CSV files
file:shots-review-1/06-mismatch-what-now-sheet.png (229186 bytes, sha256:13915203) Review part by part on slot d: README, 27 screenshots, CSV files
file:shots-review-1/07-palette-create.png (137259 bytes, sha256:046e020d) Review part by part on slot d: README, 27 screenshots, CSV files
file:shots-review-1/08-correction-upload-page.png (139105 bytes, sha256:ead2c5c4) Review part by part on slot d: README, 27 screenshots, CSV files
file:shots-review-1/09-correction-file-chosen.png (179564 bytes, sha256:23fbc18f) Review part by part on slot d: README, 27 screenshots, CSV files
file:shots-review-1/10-line-left-empty.png (85352 bytes, sha256:4687e5a0) Review part by part on slot d: README, 27 screenshots, CSV files
file:shots-review-1/11-correction-job-panel.png (114461 bytes, sha256:8a8e2477) Review part by part on slot d: README, 27 screenshots, CSV files
file:shots-review-1/12-not-now-palette.png (117593 bytes, sha256:c09560b3) Review part by part on slot d: README, 27 screenshots, CSV files
file:shots-review-1/13-applied-job.png (118004 bytes, sha256:fe210387) Review part by part on slot d: README, 27 screenshots, CSV files
file:shots-review-1/14-correction-job-after.png (95448 bytes, sha256:191f9077) Review part by part on slot d: README, 27 screenshots, CSV files
file:shots-review-1/15-jobs-list.png (160592 bytes, sha256:f283d562) Review part by part on slot d: README, 27 screenshots, CSV files
file:shots-review-1/16-pick-a-job-list.png (90183 bytes, sha256:875fb3a7) Review part by part on slot d: README, 27 screenshots, CSV files
file:shots-review-1/17-right-after-apply.png (110359 bytes, sha256:87381ca7) Review part by part on slot d: README, 27 screenshots, CSV files
file:shots-review-1/18-unit-edit-with-note.png (121649 bytes, sha256:b26c7a48) Review part by part on slot d: README, 27 screenshots, CSV files
file:shots-review-1/19-value-on-another-unit.png (137737 bytes, sha256:1f57667e) Review part by part on slot d: README, 27 screenshots, CSV files
file:shots-review-1/20-remove-value-confirm.png (95945 bytes, sha256:cc14fecf) Review part by part on slot d: README, 27 screenshots, CSV files
file:shots-review-1/21-saved-note-on-unit.png (128345 bytes, sha256:b83feb7f) Review part by part on slot d: README, 27 screenshots, CSV files
file:shots-review-1/22-saved-without-note.png (126855 bytes, sha256:b6319c05) Review part by part on slot d: README, 27 screenshots, CSV files
file:shots-review-1/23-no-clone-identifier-error-rows.png (130597 bytes, sha256:a57b52c4) Review part by part on slot d: README, 27 screenshots, CSV files
file:shots-review-1/24-what-now-mismatch.png (236247 bytes, sha256:0cb7a18c) Review part by part on slot d: README, 27 screenshots, CSV files
file:shots-review-1/25-unit-new-tab.png (109490 bytes, sha256:756b18ce) Review part by part on slot d: README, 27 screenshots, CSV files
file:shots-review-1/26-what-now-conflict.png (252734 bytes, sha256:24df6517) Review part by part on slot d: README, 27 screenshots, CSV files
file:shots-review-1/27-firefox-new-tab.png (127137 bytes, sha256:f40df456) Review part by part on slot d: README, 27 screenshots, CSV files
file:shots-review-1/README.md (7127 bytes, sha256:79e9f764) Review part by part on slot d: README, 27 screenshots, CSV files
file:shots-review-1/files/legal_units_2026-identifier-conflict.csv (2338 bytes, sha256:b415b773) Review part by part on slot d: README, 27 screenshots, CSV files
file:shots-review-1/files/legal_units_2026-identifier-mismatch-filled.csv (268 bytes, sha256:a94ef13a) Review part by part on slot d: README, 27 screenshots, CSV files
file:shots-review-1/files/legal_units_2026-identifier-mismatch.csv (200 bytes, sha256:f4f1e600) Review part by part on slot d: README, 27 screenshots, CSV files
file:shots-review-1/files/legal_units_2026-ok-rows.csv (721 bytes, sha256:baaaa37d) Review part by part on slot d: README, 27 screenshots, CSV files
file:shots-review-1/files/legal_units_2026-other-errors.csv (785 bytes, sha256:ac889ab7) Review part by part on slot d: README, 27 screenshots, CSV files
file:shots-review-1/files/standalone-correction.csv (186 bytes, sha256:c4b14b5c) Review part by part on slot d: README, 27 screenshots, CSV files
file:shots-review-1/README.md (7484 bytes, sha256:1c7e97df) replaces sha256:79e9f764 README with finding 7 added
## History
- 2026-12-03T13:06 todo -> doing/active (take)
- 2026-12-03T15:47 doing/active -> doing/review (review: piglet ticked the last own check)
- 2026-12-03T15:47 review 1 delivered to rabbit (session_rabbit_1796250486666_5ba25b05d7745b45)
- 2026-12-17T17:23 request 1 by jhf (see qtx2xm request 1)
- 2026-12-17T20:58 handed to hibiscus: piglet's session went silent (last seen 2026-12-09 18:54)
- 2026-12-17T20:59 resolved request 1 by hibiscus
- 2026-12-18T19:04 request 2 by jhf
- 2026-12-18T19:04 request 2 delivered to hibiscus (session_hibiscus_1793348926173_ffff8733f4ad20e1): jcode daemon 87753 at /Users/jhf/ssb/.jcode/runtime/jcode.sock
- 2026-12-18T19:04 request 2 acknowledged by hibiscus
- 2026-12-18T19:04 request 2 in progress by hibiscus: hug task set 6xfw8b
- 2026-12-18T19:05 resolved request 2 by hibiscus
- 2026-12-19T08:51 doing/review -> doing/asked (ask); was review_by: rabbit; review_since: 2026-12-03T15:47
- 2026-12-20T14:52 request 3 by jhf
- 2026-12-20T14:52 request 3 delivered to hibiscus (session_hibiscus_1793348926173_ffff8733f4ad20e1): jcode daemon 87753 at /Users/jhf/ssb/.jcode/runtime/jcode.sock
- 2026-12-20T14:52 resolved request 3 by hibiscus
- 2026-12-20T14:52 request 3 acknowledged by hibiscus
- 2026-12-21T17:44 answered asked, by hibiscus, for hibiscus (doing/asked -> doing/active):
  > How should the identifier-clash branch land? My proposal: land A (downloads named by error kind), E (unit-page identifier edit with a note) and F (small fixes) first, each on its own; keep C (the correction job) only for changing stored identifiers, and when the file was wrong you fix the file and rerun with clone settings and upload, as agreed on 2026-12-03; drop D (the derived copy of the failed job, its Apply / Not now panel and Derived from), where most of the tangle is; conflicts (a row finding two units) are fixed on the unit page (E) for now, with no design of their own. Yes, or which parts differ? I am also available to talk it through live.
  Superseded (recorded by hibiscus): jhf decided B in the console on 2026-12-21: rebase the whole branch onto master first, then review it on slot d and decide part by part what lands, what is cleaned up and what is dropped. Checks 6 and 7 were rewritten for that.
- 2026-12-21T18:18 doing/active -> doing/asked (ask)
- 2026-12-22T14:17 answered asked (question 2, check 6), by hibiscus, for hibiscus (doing/asked -> doing/active):
  > **Ready for your part-by-part review** (check 6). The identifier-clash branch is rebased onto master and green.
  >
  > Branch fix-invalid-identifiers at ba00de85a: PG Tests 50917774753, app build and lint 50917769934, and Go Test 50878357269 (at dd08f6ab8) all pass. Slot d runs it on a fresh database at https://d.localhost:3071. hamster's note on this ticket has the conflict resolutions and logs.
  >
  > The parts, as named in the 2026-12-19 question:
  > - **A:** downloads named by error kind.
  > - **C:** the correction job for stored identifiers.
  > - **D:** the derived copy of a failed job, with Apply / Not now and Derived from.
  > - **E:** the unit-page identifier edit with a note.
  > - **F:** small fixes.
  >
  > For each part, answer one of:
  > - **land:** it lands as its own change, with screenshots;
  > - **clean up first:** say what;
  > - **drop.**
  >
  > When you want to look, I can bring screenshots of any part, or walk through it with you live.
  Withdrawn by hibiscus: slot d's database was empty, so there was nothing to review, and part B was missing from the list. Asked again, one question per part, once screenshots are attached.
- 2026-12-22T15:32 doing/active -> doing/asked (ask)
- 2026-12-22T15:32 asked question 4 of jhf, 2 open (doing/asked -> doing/asked)
- 2026-12-22T15:32 asked question 5 of jhf, 3 open (doing/asked -> doing/asked)
- 2026-12-22T15:32 asked question 6 of jhf, 4 open (doing/asked -> doing/asked)
- 2026-12-22T15:32 asked question 7 of jhf, 5 open (doing/asked -> doing/asked)
