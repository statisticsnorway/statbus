---
id: cpmwx2
title: "Clone settings, or settings and upload: two literal clone functions"
state: todo
type: feature
priority: ""
assignee: []
labels: []
group: ""
rank: "zzzzzzzzzzzt"
created: 2026-12-01
updated: 2026-12-01
---

## Goal
A job is cloned by import_job_clone_settings or import_job_clone_settings_and_upload, in SQL and in the palette alike.

## Purpose
Two clone paths give different jobs: the palette (command-palette.tsx handleClone) drops the source's edit comment, data source, note and stated file columns; the SQL clone keeps them (test 433).

## Principle
One concept, one name: a clone means the same in the app and the database; decide which, then make the app call it.

## Details
Owner decision 2026-12-01 22:26 (check 1). Today: palette handleClone (app/src/components/command-palette/command-palette.tsx) builds the job with doCreateJob and drops note, data source, edit comment and batch sizes; public.import_job_clone copies settings and rows. Build: migration with public.import_job_clone_settings(p_source_job_id, p_slug) holding the one list of settings (description 'Clone of job #N: ...'; keeps time_frame_ident and recomputes dates as today) and public.import_job_clone_settings_and_upload calling it, then admin.import_job_state_file_columns and the row copy. Drop public.import_job_clone (down restores it). COMMENT ON both. Move tests 305, 355, 433, 442 to clone_settings_and_upload; doc/import-system.md; doc/db; types. Palette: 'Clone settings…' (review asked? decide with existing review page: clone_settings takes the source's review; palette keeps its review step and passes it) and 'Clone settings and upload…'. The e2e palette clone spec asserts comment, data source and review of the clone and deletes it.

## Depends on

## Acceptance
- [x] [Owner] Decides whether the palette's 'Clone job for re-upload' is import_job_clone (same file again) or a new job for the same settings (upload a new file), and what it carries
- [ ] ~~The palette clone carries what was decided; a Playwright test asserts the clone's comment, data source and review~~ (not relevant: replaced by checks 5-7 naming the decided functions and labels, rabbit, 2026-12-01)
- [ ] ~~A SQL test asserts import_job_clone_settings copies every setting and leaves the job waiting_for_upload with no rows, and clone_settings_and_upload's job has the source's file columns and rows~~ (not relevant: split into checks 5 and 6, rabbit, 2026-12-01)
- [ ] A SQL test asserts public.import_job_clone_settings gives a job with the source's definition, time frame, empty_cells, review, data source, edit comment, note and batch sizes, in state waiting_for_upload with no upload rows
- [ ] A SQL test asserts public.import_job_clone_settings_and_upload gives a job with those settings plus the source's stated file columns and every upload row, and public.import_job_clone no longer exists
- [ ] The palette offers 'Clone settings…' and 'Clone settings and upload…', each calling its SQL function; a Playwright test asserts each clone's comment, data source and review (and rows for the second), then deletes the clones

## Notes

check 1: Owner 2026-12-01 22:26: two literal functions. public.import_job_clone_settings(source): a new job with every setting of the source (definition, time frame or dates, empty_cells, review, data source, edit comment, note, batch sizes), no rows, waits for an upload. public.import_job_clone_settings_and_upload(source): calls clone_settings, states the source's file columns and copies its _upload rows (today's import_job_clone). 'clone' alone and import_job_clone go away. Palette: 'Clone settings…' and 'Clone settings and upload…', calling those functions.

Check 1 answered by the owner in chat 2026-12-01 22:26: SQL public.import_job_clone_settings and public.import_job_clone_settings_and_upload; palette labels 'Clone settings…' and 'Clone settings and upload…'. 'Clone' alone and public.import_job_clone go away.
