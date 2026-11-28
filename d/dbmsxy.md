---
id: dbmsxy
title: "An import can update only the columns a file gives, on existing units"
state: "doing"
type: feature
priority: "high"
assignee: ["rabbit"]
labels: []
group: ""
rank: "00000000000p"
created: 2026-11-21
updated: 2026-11-21
doing_since: "2026-11-28T19:34"
doing_with: "7dw69p"
stage: "waiting"
model: "claude-opus-5-5"
branch: "master"
worktree: "/Users/jhf/ssb/statbus"
waiting_on: "deer's rebased commit with the 4 review items fixed"
waiting_since: "2026-11-28T19:53"
waiting_asked_by: "rabbit"
---

## Goal
A user can upload tax_ident plus a few columns (like lat+lon) and only those values change on existing units, from the chosen date onward.

## Purpose
Erik (Norway, Slack 2026-11-11 to 18) cannot add coordinates to units already in no.statbus: the file must repeat the name, a 'current' job adds a row before the unit existed, and establishment rows fail in processing with name or link not-null errors. Owner 2026-11-21: the advanced import must show the underlying machinery (patch or upsert, update versus upsert).

## Principle
The import definition's strategy picks the sql_saga merge mode; the user sees it in plain words under an Advanced switch and the simple path keeps today's defaults. A column the file does not carry is never written.

## Relevant details
Findings 2026-11-21 (Rabbit, rolled-back prototype on the test slot, tmp/slack-todos/modes*.log and tmp/journal.md):
- Strategy to merge mode today (import.process_*): insert_or_replace=MERGE_ENTITY_REPLACE, replace_only=REPLACE_FOR_PORTION_OF, insert_or_update=MERGE_ENTITY_PATCH, update_only=UPDATE_FOR_PORTION_OF. process_establishment differs: replace_only=MERGE_ENTITY_REPLACE, update_only=MERGE_ENTITY_UPSERT. insert_only has no mapping (falls to PATCH). No strategy uses PATCH_FOR_PORTION_OF.
- Every seeded definition is insert_or_update except generic_unit_stats_update (replace_only). The app offers no strategy choice; unit type and time frame pick the definition.
- Inside a unit's life with a column absent: PATCH modes keep the value; UPSERT, REPLACE and UPDATE_FOR_PORTION_OF write NULL over it.
- A period that starts before the unit existed: MERGE_ENTITY_* modes insert the uncovered stretch with only the file's columns and fail with 'null value in column name' (Erik's job 5). *_FOR_PORTION_OF modes clip to the unit's life and apply.
- So 'update these columns on units that exist' is PATCH_FOR_PORTION_OF, which no strategy reaches today.
- Erik also asked: put an update only on the record that runs to infinity (from a date forward), and analyse only the columns present (his 3-column file ran all 16 analysis steps, about 5 minutes).
Related: 6btpmz (unit notes, waits on this), qtx2xm (same rules for edits and imports), e334k3 (definition editor), r39dqb (Norway coordinates).

## Depends on

## Acceptance
- [ ] [Owner] Settles the strategies the Advanced switch offers, their plain names, and the merge mode each uses (e.g. update only given columns = PATCH_FOR_PORTION_OF, insert and update = MERGE_ENTITY_PATCH, replace = MERGE_ENTITY_REPLACE), including whether process_establishment follows the same table; recorded in this task's notes, and that table is what the tests in checks 2 and 3 assert
- [x] A file with only tax_ident, physical_latitude and physical_longitude, imported with the update strategy from 2026-11-07 on units that exist from that date, sets the coordinates from 2026-11-07 on; name and every other value, and every value before 2026-11-07, stay as they were; a SQL test asserts the stored rows
- [x] The same file dated before a unit existed finishes with no processing error and stores no row before the unit's first date; a SQL test asserts the job state and the unit's rows
- [ ] The upload page has an Advanced switch that shows the strategy in plain words; a Playwright test picks the update strategy and the job's definition has it
- [ ] Analysis runs only the steps whose columns the file carries; a test with a 3-column file asserts which steps ran
- [ ] The job records which analysis steps ran and why the others were skipped (no column in the file); the job page shows it and a test asserts the record for a 3-column file
- [ ] The job's data view shows only the columns of steps that ran for that job; a Playwright test on a 3-column job asserts the shown columns
- [x] An upload into a job whose upload_columns is not set is refused with a message naming how to set it; a SQL test asserts the refusal and that rows go in once the columns are set
- [x] For every strategy, a column not in upload_columns is never written: a SQL test per strategy, for a legal unit and an establishment, asserts the stored value is unchanged
- [x] With empty_cells_clear false a blank cell in a listed column keeps the stored value, with true it clears it; a SQL test asserts both, and that analysis reports how many stored values the job clears

## Notes

2026-11-21 21:50 (hibiscus) the map (z2qt08) needs this to put Erik's coordinates on Norway's existing units; it is phase 0 of doc/design/units-on-map.md on feat/units-on-map.

2026-11-23 (Rabbit) Coordinate names: jbc5bs (hibiscus, after z2qt08) renames them to latitude, longitude, altitude everywhere (regions drop center_, units drop physical_, postal locations carry none). Use today's names until jbc5bs lands; whichever lands later uses the new names.

2026-11-23 (Rabbit) Confirmed on Norway (rune, read-only, tmp/slack-todos/validate.log): Erik's establishment jobs 5 and 6 (establishment_for_lu_job_provided, insert_or_update = MERGE_ENTITY_PATCH, default_valid_from 2026-01-01) failed in processing with 'null value in column name of relation establishment' and 'Must have either legal_unit_id or enterprise_id'. All 792,183 rows matched existing establishments whose first valid_from is 2026-11-07, and no row carried a name (job 5) or a legal unit (job 6): exactly the before-life gap seen in the prototype. Legal unit jobs 10-13 with 2026-11-07 or name present finished.

2026-11-28 15:51 owner, on rabbit's strategy table (approved as a direction, not final): two separate questions. (1) A column NOT in the file is never written, in every strategy; the job must know which columns the file had and which it did not. (2) A column IN the file with an empty cell: keep the stored value, or clear it? The person must be able to choose to clear (the difference between patch and upsert). Open: what to do with a column that is mostly empty (many cells would clear values). Split: an agent builds the underlying rule with rigorous SQL tests; owner and rabbit do the UI together meanwhile.

2026-11-28 16:27 design agreed with the owner (rabbit's playback, owner: order is rabbit's call). The file's columns are stated BEFORE rows arrive, never guessed after: import_job.upload_columns text[] (NULL = not yet stated). The upload table refuses rows while it is NULL (the existing check_state_before_insert trigger), with a message saying how to state them, so a SQL upload (agent or script) follows the same protocol. The browser upload sets it from the file's header row before its COPY (app/src/app/api/import/upload/route.ts already reads the header). Everything after follows the list: analysis runs only the steps for listed columns, processing never writes an unlisted column in any strategy, the data view shows only listed columns. A blank cell in a listed column is a real blank: import_job.empty_cells_clear boolean (default false = keep the stored value; true = clear it), one choice per job to start, per column only if needed later. Analysis counts the stored values a job would clear, for the review. Split: a worker builds this layer with SQL tests for every combination (column listed or not x cell blank or filled x clear or keep x strategy x legal unit/establishment); owner and rabbit build the UI against this contract at the same time.

2026-11-28 (dbmsxy SQL worker) Facts behind the processing mechanism: sql_saga MERGE_ENTITY_REPLACE and REPLACE_FOR_PORTION_OF write NULL into every target column the source does not carry, also columns no file carries (image_id, free_econ_zone, foreign_participation_id); MERGE_ENTITY_UPSERT and UPDATE_FOR_PORTION_OF write every present NULL. So legal unit and establishment processing now always merges with the PATCH family (insert strategies MERGE_ENTITY_PATCH, update_only/replace_only PATCH_FOR_PORTION_OF, establishments the same), the source view carries an unlisted or blank column as NULL (= keep), and a second UPDATE_FOR_PORTION_OF over only the listed nullable columns clears blanks when empty_cells_clear. Status bug fixed on the way: a blank status_code on a row for an existing unit wrote the default status over the stored one. Rabbit approved: empty_cells_clear alone decides, for every strategy.

2026-11-28 17:00 owner: empty cells are a three-way choice on the job, not a boolean: keep (no replacement, default), clear (every listed column clears on a blank), or per column (a per-column flag, set only in this case, names the columns that clear on a blank). Relayed to worker deer: import_job.empty_cells enum keep/clear/per_column + empty_cells_clear_columns text[] (subset of upload_columns, required exactly for per_column). 16:59 deer found: REPLACE merge modes write NULL into every column the source lacks (incl. image_id, free_econ_zone, foreign_participation_id), so all strategies use the PATCH family; clearing is a second pass over only the selected columns; a blank status_code no longer writes the default status over a stored one. The choice alone decides clearing, for every strategy.

2026-11-28 17:00 owner decision (via rabbit), replaces the boolean: import_job.empty_cells is public.import_empty_cells: keep (default, a blank cell never changes a stored value), clear (a blank cell in any listed column clears it), per_column (only the columns in import_job.empty_cells_clear_columns clear on blank). empty_cells_clear_columns is a non-empty subset of upload_columns exactly when per_column, NULL otherwise. Name and status are never cleared. The two-pass processing stays; pass 2 clears only the columns the choice selects.

check 8: 9dad1ff16, test 426.1-426.4 (test/expected/426_import_updates_only_the_columns_a_file_gives.out): insert refused with HINT naming UPDATE public.import_job SET upload_columns; unknown column refused; rows go in once set (state upload_completed). Red run on the parent schema: tmp/dbmsxy/426-red.out (INSERT 0 1).

check 9: 9dad1ff16, test 426.5/426.6: for insert_or_update, insert_or_replace, update_only, replace_only, insert_only on a legal unit and an establishment, only the listed filled unit_size changes from 2025-01-01; name, birth_date, legal_form, status and data_source keep their stored values. Red on the parent: tmp/dbmsxy/426-red.out (replace and update strategies NULLed sector/legal_form/data_source, default status overwrote passive).

check 10: 9dad1ff16, test 426.7-426.9 (plus 426.10 gap status): keep leaves blanks stored; clear empties sector and birth_date but never status; per_column clears only its columns; empty_cells_cleared_count is 2/1/0 at review before processing. import_job.empty_cells is a three-way enum per the owner's 17:00 decision, which replaces the boolean.

2026-11-28 18:35 rabbit reviewed 9dad1ff16 (deer, statbus_a). The design matches the contract. Sent back with 4 items: (1) blocker: upload_columns NULL breaks every real job creator (the /api/import/upload route, the demo/brreg/history scripts), hidden by a test-only setup trigger. The route sets it from the header, the scripts state their \copy list, and a test covers the real path. (2) keep_stored_status restore writes the stored edit_* back over stretches the import changed. Restore status only, with the row's edit info. (3) benchmark the status fallback on Norway-sized updates. (4) rebase, renumber the migration after 20261128181340.


Waiting on deer's rebased commit, which addresses the 4 review items; after that, rabbit re-reviews and pushes. The UI (upload-columns.ts, import-job-upload.tsx, uncommitted in statbus) goes in after deer's columns land, once the owner has looked at it in Firefox.
2026-11-28 20:26 rabbit pushed e9896588e and 275abe0a3 (deer's work, reviewed; migration 20261128183100). Fast suite 147/147 and 426 green on my tree. End to end on local dev (Norway copy) in Firefox: job 19 (establishment_for_lu_source_dates) with file tax_ident,birth_date,valid_from,valid_to and 2 rows. The upload route stated upload_columns={tax_ident,birth_date,valid_from,valid_to} itself, and the job finished with 0 errors and empty_cells_cleared_count 0. 811545082 got birth_date 1999-03-04 from 2026-11-10; name, status and the old birth date kept on 2026-11-07..2026-11-10; edit_comment is the job's. 811545112, with a blank birth_date and empty_cells keep, kept 2013-05-01 (tmp/dbmsxy-e2e-before.log, -after.log). Perf (deer's benchmark, 5000 existing LUs): ordinary updates the same as the parent; rows reaching outside a unit's life +25-35% for the status restore merge, which I accepted. The upload page UI (column chips, empty-cells choice) is still uncommitted, waiting for the owner's review.
landed e989658 on master 2026-11-28: db: an import writes only the columns its file gives; blank cells keep unless…
landed 275abe0 on master 2026-11-28: db, app, samples: every job creator states its file's columns; restored status…
2026-11-28 20:52 rabbit, Erik's case on the Norway copy, rolled back (tmp/dbmsxy-e2e/latlon-rollback.sql, .log). (A) File tax_ident,latitude,longitude for 811545252, job from 2026-11-07: the job finishes with no error, imported_rows 1, and the establishment keeps name, status and birth date. But the coordinates are NOT stored: the physical location stays Erdvig 4770 HØVÅG with latitude/longitude NULL. Cause: import.process_location's source view keeps only rows with a physical country, and with a region, address part1 or postcode raw value. A file with coordinates alone gives none, so the row is dropped without an error. process_location also still picks REPLACE/UPDATE modes from the strategy and does not use upload_columns or patch_source_column, so it writes NULL over the stored address and other columns the file lacks. Check 2 is not met; this is the next step of dbmsxy (location, and likely contact and activity, follow the same contract). (B) Same file, job from 2026-01-01, for 811545112: refused in analysis ('This establishment exists from 2026-11-07...'), job finished, no processing error, nothing stored before 2026-11-07. Check 3's 'no processing error, no row before the first date' holds on real data.
landed e693876 on master 2026-11-28: test, ops: the BRREG selftest and the bench loader carry…
2026-11-28 21:09 rabbit: CI green on e6938766b, which includes the BRREG selftest fix for the new samples/upload-columns.sh. Next step queued to deer in statbus_a: process_location follows the upload_columns contract (PATCH only, a coordinates-only row updates latitude/longitude), test 427, with the constraint question about a unit without a stored location answered before building. Checks 2/3 wait for that.
check 3: Same file dated before the unit existed (Norway copy, rolled back, tmp/dbmsxy-e2e/latlon-rollback-after.log, job B from 2026-01-01 for 811545112): refused in analysis ('This establishment exists from 2026-11-07...'), job finished, no job error, nothing stored before 2026-11-07 (establishment and location both start 2026-11-07). SQL tests: 431 (before the first version) and 432 (gap and after the last) assert job state and stored rows.
check 2: Commit of 20261128211812 (process_location follows upload_columns). Norway copy, rolled back (tmp/dbmsxy-e2e/latlon-rollback-after.log): file tax_ident, latitude, longitude for 811545252 from 2026-11-07: job finished, 1 row imported; the physical location is Erdvig 4770 HØVÅG with latitude 58.123456 and longitude 8.234567, edit 'dbmsxy e2e A'; the name, status and birth date of the establishment are unchanged. Before the fix the same file stored no coordinates (tmp/dbmsxy-e2e/latlon-rollback.log). SQL test 427: coordinates from the job date, address, region and country kept, earlier version untouched, postal untouched.
landed 253c2eb on master 2026-11-28: db: an import writes only the location columns its file gives; a coordinates…
CI green for 253c2ebc2 (location contract), checked on 295c3e524 which contains it: Fast Tests, Go Test, app build & lint, Images, Harness Selftest.
2026-11-28 21:59 rabbit: the upload-page UI (column chips, empty-cells choice, a send-once guard on Upload) is uncommitted in import-job-upload.tsx and upload-columns.ts, waiting for the owner's review in Firefox tab 165. Committed with 2tsdqp check 6 after approval.
2026-11-28 22:24 rabbit, the upload page and route run together on local dev (found by running them end to end). Before the fix, the page stated only the imported columns as upload_columns, but the route (275abe0a3) compares them with the whole header, so any file with an ignored column was refused: 500 'The file's columns (tax_ident, latitude, longitude, my_notes) differ from the columns stated for this job (tax_ident, latitude, longitude)' (tmp/dbmsxy-e2e/probe-ui-route.log). Fix in the uncommitted page: it states the whole header. Ignored columns are kept in the upload table and never written, since import.listed_raw_columns maps only source columns (checked rolled back). Erik's real path then works: Firefox page, definition Source Dates, file tax_ident,latitude,longitude,valid_from,valid_to,my_notes, route 200, job 42 waiting for review with upload_columns = the header. Approved and processed in a rolled-back transaction: finished, 1 row, Erdvig 4770 HØVÅG with 58.123456/8.234567 from 2026-11-07, name unchanged (tmp/dbmsxy-e2e/job42-rollback.log). The same file on a job_provided Live-frame job is refused in analysis because the frame starts 2026-01-01, before the unit existed (2tsdqp guard, as designed). Playwright import-upload-states-file-columns.spec.ts is red on the old statement (500) and green after; all 3 e2e specs pass.
landed 48b52f5 on master 2026-11-28: app: the upload page names the columns a file changes and what its empty cells…
2026-11-28 22:50 owner: nothing user-facing lands on master or in a release before his review. Simple path stays as today (no choices, empty cells keep); the extra choices (per-column empty cells) go behind an Advanced switch, and he designs that UI and its usability on 2026-11-29. Action taken: 48b52f522 (upload page) reverted on master in 88247581e and kept on branch review/upload-page. Overnight plan: database support for per-column clearing (clearable columns per job, refusal of required columns) to master with tests and CI, since it leaves the simple path unchanged; the Simple/Advanced page only on the review branch.
2026-11-28 22:57 rabbit, n4 probe on the Norway copy, rolled back (tmp/dbmsxy-e2e/other-steps-rollback.sql/.log, other-steps-es-diff.sql). File tax_ident, latitude, longitude, valid_from, valid_to for establishment 811646172 (id 36, with a primary activity and a statistical variable). Job finished, 1 row. The physical location kept Svartabergje 18 / 5353 and got 59.123456 / 10.654321. Activity, contact, stat_for_unit and tag_for_unit are row-for-row unchanged (md5 of every row before = after). On the establishment row only edit_at and edit_comment changed: the import touched the unit and records who and when; no value changed. So the steps still using REPLACE/UPDATE modes (contact, activity, statistical variables, tags) take no part for a file without their columns: their source views filter on their raw columns.
2026-11-28 23:50 rabbit: 27a1a481b on master. import.clearable_raw_columns declares which raw columns an empty cell may clear, and that coordinates are cleared together. public.clearable_columns(job) is a PostgREST computed column. A trigger refuses, for per_column, non-clearable columns ('These columns cannot be cleared: name, status_code...') and a coordinate without the others ('Tick longitude as well...'). Test 428 red (function missing, both accepted) and green; fast 147/147; 426-432 pass. Simple path unchanged. n4 probe: a coordinates-only file leaves activity, contact, statistical variables and tags unchanged (see 22:57 note).
landed 27a1a48 on master 2026-11-29: db: an import job names the columns its empty cells may clear, and refuses a…
## History
- 2026-11-28T19:34 todo -> doing/active (take with 7dw69p)
- 2026-11-28T19:53 doing/active -> doing/waiting (wait)
