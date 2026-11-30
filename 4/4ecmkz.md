---
id: 4ecmkz
title: "Upload fails when a file's valid_from meets a job dated by its time frame"
state: "doing"
type: feature
priority: ""
assignee: ["rabbit"]
labels: []
group: ""
rank: "zzzzzzzzzzzz"
created: 2026-11-30
updated: 2026-11-30
doing_since: "2026-11-30T07:39"
stage: "active"
model: "claude-opus-5-5"
branch: "master"
worktree: "/Users/jhf/ssb/statbus"
---

## Goal
A file carrying valid_from or valid_to uploads into a job whose dates come from its time frame; those columns are kept and not read.

## Purpose
Erik's file (owner 2026-11-30) has valid_from/valid_to; on a job_provided definition the upload fails with 500 'column "valid_from_raw" of relation ..._data already exists'. Found by the dbmsxy e2e at 06:38.

## Principle
A column the definition does not read is kept in the upload table and never written; keeping it must not collide with a data column the job already has.

## Details
admin.import_job_keep_ignored_columns adds <col>_raw to the data table for each header column the definition's source columns do not name. A job_provided definition fills valid_from_raw/valid_to_raw from the job (source_expression default), so the data table has them and ADD COLUMN fails. Reproduced rolled back: tmp/keep-ignored-repro.sql. Fix: add the data column only when it is missing (ADD COLUMN IF NOT EXISTS), so the kept upload column stays unread; the snapshot's ignored entry for it is added only when the column was added.

## Depends on

## Acceptance
- [x] A SQL test (test/sql/437_upload_keeps_a_file_date_the_job_does_not_read): a job_provided job accepts a header with valid_from, valid_to and an unknown column; upload and data tables have them; red before the fix
- [ ] The dbmsxy e2e uploads a file with valid_from, valid_to and an unknown column (sample 2-unknown-and-date-columns.csv) into a job dated by its time frame, after ticking 'Upload without them', and gets 200

## Notes


check 1: test/sql/437 red before (tmp/4ecmkz-437-red.out: valid_from_raw already exists), green after; job stores its own dates 2026-01-01..infinity, file's 2020 dates kept in upload table only
landed 7759d1f on master 2026-11-30: fix(import): an upload keeps a file column the job already fills, such as…
Owner 2026-11-30 06:53-07:00: 7759d1fc6 fixes the 500 but hides the file's valid_from (kept in the upload table, shown nowhere), unlike my_notes which shows as my_notes_raw with a warning. Inconsistent with the declarative data table principle. Superseded by the dbmsxy design note of 07:00 (unused file columns stay in the upload table only, recorded once in the job's column list).
## History
- 2026-11-30T07:39 todo -> doing/active (take)
