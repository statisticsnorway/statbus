---
id: 6xfw8b
title: "Identifier clashes: download them and fix them with a correction job"
state: "doing"
type: feature
priority: ""
assignee: ["hibiscus"]
labels: []
rank: "zzzzzzzzzzyh"
created: 2026-12-03
updated: 2026-12-03
doing_since: "2026-12-03T13:06"
stage: "review"
model: "claude-opus-5-5"
branch: "master"
worktree: "/Users/jhf/ssb/statbus"
review_since: "2026-12-03T15:47"
review_by: "rabbit"
---

## Goal
A person downloads a failed job's identifier clashes, corrects them in a correction job, and reruns the failed job.

## Purpose
Owner workflow 2026-12-03: units loaded one year with wrong identifiers make next year's import fail, because an identifier changed or points at another unit. Normal update jobs never change or remove a stored identifier (they may use any unique subset), so today there is no principled way to correct one.

## Principle
Principled blocks, not machinery: the correction job is its own import type and is not linked to the failed job; the person reruns the failed job with clone settings and upload. Every identifier given must match as strictly as in a normal upload. History of a change lives in the unit's notes (added, never replacing); old identifiers are not kept as disabled rows. Unresolved rows are errors, so the person iterates: download errors, fix, upload again. Normal update jobs keep never removing identifiers.

## Details
A failed import job whose rows clash on identifiers lets a person download the clashes, decide the right identifier for each unit with a note why, upload them as an identifier correction job, and then rerun the failed job so those rows import.

Agreed flow (jhf, 2026-12-03):

1. Clash: an unstable identifier (the stored value differs from the file's for the same unit) or identifiers pointing at different units. A duplicate within the file is not a clash.
2. Failed job's data page: one Download button opens a menu. Headings, each with CSV and Excel, shown when its count > 0: Errors without identifier clashes, Identifier clashes, Warnings, Held back, OK rows, All rows. A row with a clash goes only to Identifier clashes. File name: <slug>-identifier-clashes.csv|xlsx.
3. Clash file columns: row_id, unit_type, name, the plain (non-clashing) identifiers, then per clashing identifier type only: <code>_existing (stored), <code>_upload (from the file, for reading), <code> (empty, to fill), and notes (empty, to fill).
   Example: row_id,unit_type,name,stat_ident,tax_ident_existing,tax_ident_upload,tax_ident,notes
4. Command palette: 'Download job <slug>...' opens a sub-page with the same headings (also found by typing at top level). 'Create job to correct identifiers' is available everywhere and opens the upload page of a new correction job.
5. Correction job: new import mode and one definition 'identifier_correction' for all unit types (external_ident is one table). Update only, no time frame, regular identifiers only in this version (a hierarchical column is an error). Steps: identifier_correction analysis, edit_info, metadata. Header check: at least one <code>_existing/<code> pair; row_id, name and <code>_upload are ignored.
6. Analysis per row: the unit is found from every <code>_existing and plain identifier, all must point at the same unit; unit_type must match that unit; the new value passes its type's rule and is not held by a unit outside the job (swaps inside the job are allowed); notes are required.
7. Empty values follow the same Simple | Advanced setting: Empty keeps (default) makes an empty new value a row error; Advanced Empty clears removes that identifier, but the unit must keep at least one identifier.
8. Processing: the whole job in one batch so swaps work: delete the changed old identifiers, insert the new ones, add 'code old -> new: note' to the unit's notes.
9. Example files identifier_correction_demo.csv and .xlsx with the other demo files, on demo legal units: a change, a swap and a removal (removal only under Empty clears).
10. Then the person reruns the failed job with clone settings and upload.

Related: 88xdxv, dyq6td (identifier conflict messages).

## Depends on

## Acceptance
- [x] [Owner] jhf approves the agreed flow in Details; approval starts the build
- [x] A failed job's 'Identifier clashes' download (CSV and Excel) holds only clash rows with the columns in Details 3; 'Errors without identifier clashes' holds the other error rows (SQL and vitest)
- [x] A correction job changes identifiers incl. a swap and adds notes; a missing new value or note, or a mismatched existing value or unit_type, is an error; under Empty clears an empty new value removes the identifier; the demo example file imports as designed (SQL test red then green)
- [x] Rerunning the failed job with clone settings and upload imports the rows that failed before (SQL test)
- [x] The data page Download menu, the palette Download sub-page and 'Create job to correct identifiers' observed in Chromium and Firefox, screenshots read and attached

## Requests
- 2026-12-17T17:23 request 1 by jhf (see qtx2xm request 1):
  resolved 2026-12-17T20:59 by hibiscus:
    Lint fixed by hibiscus: Goal one sentence, Purpose and Principle added where missing, 5g93bt's long title shortened (old title and goal moved to Details), 6xfw8b's old goal moved to Details; board upgrade removed the empty group: line from 859 tasks after qdmf0f's two later 'Acceptance criteria' headings were named so hug can read it.
- 2026-12-18T19:04 request 2 by jhf:
  This work is in a branch I presume - I'm not happy with it yet - i.e. the flow got convoluted, and I need to interactively talk to someone about this design and how to land this branch.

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
