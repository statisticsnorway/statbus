---
id: cpmwx2
title: "Clone settings, or settings and upload: two literal clone functions"
state: "done"
type: feature
priority: ""
assignee: ["rabbit"]
labels: []
group: ""
rank: "zzzzzzzzzzus"
created: 2026-12-01
updated: 2026-12-01
model: "claude-opus-5-5"
branch: "review/import-columns"
worktree: "/Users/jhf/ssb/statbus"
done_at: "2026-12-02T16:39"
---

## Goal
A job is cloned by import_job_clone_settings or import_job_clone_settings_and_upload, in SQL and in the palette alike.

## Purpose
Two clone paths give different jobs: the palette (command-palette.tsx handleClone) drops the source's note, data source, edit comment and batch sizes and has no rows; public.import_job_clone keeps them and copies the rows (test 433). The owner named the two cases literally.

## Principle
One concept, one name: a clone means the same in the app and the database. Each function's name says what it copies, and the palette calls those functions rather than building the job itself.

## Details
Owner decision 2026-12-01 22:26 (check 1, note of that time). Build: a migration with public.import_job_clone_settings(p_source_job_id, p_slug, p_review DEFAULT NULL) holding the one list of settings (description 'Clone of job #N: ...'; keeps time_frame_ident and recomputes dates as today; review is p_review, else the source's), and public.import_job_clone_settings_and_upload calling it, then admin.import_job_state_file_columns and the row copy. Drop public.import_job_clone (down restores it). COMMENT ON both functions. Move tests 305, 355, 433, 442 to clone_settings_and_upload; doc/import-system.md; doc/db; types. Palette: both actions keep today's review step (the job page has no review control) and pass the choice as p_review.

## Depends on

## Acceptance
- [x] [Owner] Decides whether the palette's 'Clone job for re-upload' is import_job_clone (same file again) or a new job for the same settings (upload a new file), and what it carries
- [ ] ~~The palette clone carries what was decided; a Playwright test asserts the clone's comment, data source and review~~ (not relevant: replaced by checks 5-7 naming the decided functions and labels, rabbit, 2026-12-01)
- [ ] ~~A SQL test asserts import_job_clone_settings copies every setting and leaves the job waiting_for_upload with no rows, and clone_settings_and_upload's job has the source's file columns and rows~~ (not relevant: split into checks 5 and 6, rabbit, 2026-12-01)
- [x] A SQL test asserts public.import_job_clone_settings gives a job with the source's definition, time frame, empty_cells, review, data source, edit comment, note and batch sizes, in state waiting_for_upload with no upload rows
- [x] A SQL test asserts public.import_job_clone_settings_and_upload gives a job with those settings plus the source's stated file columns and every upload row, and public.import_job_clone no longer exists
- [x] The palette offers 'Clone settings…' and 'Clone settings and upload…', each calling its SQL function; a Playwright test asserts each clone's comment, data source and review (and rows for the second), then deletes the clones

## Notes

check 1: Owner 2026-12-01 22:26: two literal functions. public.import_job_clone_settings(source): a new job with every setting of the source (definition, time frame or dates, empty_cells, review, data source, edit comment, note, batch sizes), no rows, waits for an upload. public.import_job_clone_settings_and_upload(source): calls clone_settings, states the source's file columns and copies its _upload rows (today's import_job_clone). 'clone' alone and import_job_clone go away. Palette: 'Clone settings…' and 'Clone settings and upload…', calling those functions.

Check 1 answered by the owner in chat 2026-12-01 22:26: SQL public.import_job_clone_settings and public.import_job_clone_settings_and_upload; palette labels 'Clone settings…' and 'Clone settings and upload…'. 'Clone' alone and public.import_job_clone go away.


e2e stall diagnosed: import-data-view job stayed upload_completed because the owner's clone job 211 sat in waiting_for_review, which holds later jobs in the queue by design. Rejected 211 (review clone, to be cleaned); data-view spec then passed. Clone spec: toast title appears twice (live region), assertion uses .first().
Fixes committed 990925ed5 on review/import-columns (data page waits for table with spinner, PGRST205 retried quietly; palette 'Cloning job N…' toast; clone keeps data source only while enabled, 446.6). e2e 44/44, tsc clean, jest 6/6. Local review clones 208-211 deleted. Awaiting owner's second Firefox look.
Owner 12:08 in Firefox: Clone settings and Clone settings and upload both work well (spinner while cloning, data page waits). Asked: the review-mode step should open with the job's default review mode highlighted, so Enter takes it without arrowing down.
f93f08671: review step opens on the suggested mode (new job: if warnings or errors; clone: the source's mode, marked 'as job N'), Enter takes it. e2e command-palette-clone red on old palette (no option selected, tmp/cpmwx2/e2e-highlight-red.log), green after (2 passed); tsc, eslint, jest 240/240.
check 4: test/sql/446 (446.1-446.6): clone_settings copies definition, time frame, empty_cells, review, data source (while enabled), edit comment, note, batch sizes; waiting_for_upload, no rows. Green on 990925ed5.
check 5: test/sql/446: clone_settings_and_upload carries those settings plus the file columns and every upload row; import_job_clone is dropped (7d9f42704). Green.
check 6: Palette 'Clone settings…' / 'Clone settings and upload…'; app/tests/e2e/command-palette-clone.spec.ts asserts comment, data source, review (Enter keeps the source's, a click picks another) and rows; 2 passed on f93f08671. Owner approved both in Firefox 12:29 (spinner, data page waits, review highlight).
Owner 12:29: both clones approved in Firefox, and the highlight of the source job's review mode is the right default.
landed 52ddb1e on master 2026-12-02: db, app: a job is cloned with its settings, or with its settings and its upload…
Owner approved closing 2026-12-02 16:39. Landed on master 34f51e2fa (branch review/import-columns, rebased onto ca83b676d); CI green on master f86a9389e (Fast Tests, Go Test, app build & lint, Images, Harness Selftest). Clone test renumbered 446 -> 449 at landing.
## History
- 2026-12-02T00:57 todo -> doing/active (take with dbmsxy)
- 2026-12-02T16:39 doing/active -> done (done); was doing_since: 2026-12-02T00:57; doing_with: dbmsxy
