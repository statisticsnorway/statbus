---
id: cpmwx2
title: "The palette's clone carries less of its source than import_job_clone"
state: todo
type: feature
priority: ""
assignee: []
labels: []
group: ""
rank: "zzzzzzzzzzzx"
created: 2026-12-01
updated: 2026-12-01
---

## Goal
A job cloned from the command palette carries what public.import_job_clone carries, or the difference is named and intended.

## Purpose
Two clone paths give different jobs: the palette (command-palette.tsx handleClone) drops the source's edit comment, data source, note and stated file columns; the SQL clone keeps them (test 433).

## Principle
One concept, one name: a clone means the same in the app and the database; decide which, then make the app call it.

## Details
Found 2026-12-01 20:49 while validating gt3ag0: palette clones left e2e jobs behind because they lack the source's comment (fixed in the spec, 55129c741). handleClone builds a new job with doCreateJob from definition, description, time frame, dates, review and empty_cells. public.import_job_clone(p_source_job_id, p_slug) also copies note, default_data_source_code, edit_comment, batch sizes and the source's file columns and rows, and takes review from the source rather than asking. Journal tmp/journal.md 2026-12-01 20:49.

## Depends on

## Acceptance
- [ ] [Owner] Decides whether the palette's 'Clone job for re-upload' is import_job_clone (same file again) or a new job for the same settings (upload a new file), and what it carries
- [ ] The palette clone carries what was decided; a Playwright test asserts the clone's comment, data source and review

## Notes
