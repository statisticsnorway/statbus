---
id: 4ecmkz
title: "Upload fails when a file's valid_from meets a job dated by its time frame"
state: "done"
type: feature
priority: ""
assignee: ["rabbit"]
labels: []
group: ""
rank: "zzzzzzzzzztx"
created: 2026-11-30
updated: 2026-11-30
model: "claude-opus-5-5"
branch: "master"
worktree: "/Users/jhf/ssb/statbus"
done_at: "2026-12-01T23:14"
done_release: "v2026.12.0"
---

## Goal
A file with its own valid_from or valid_to uploads into a job dated by its time frame, and the job's dates are used.

## Purpose
A person must be able to upload their file as it is and see which of its columns the job uses, and an upload must never fail on a column the job does not read.

## Principle
A column the definition does not read is kept in the upload table and never written; keeping it must not collide with a data column the job already has.

## Details
Cause: admin.import_job_keep_ignored_columns added <col>_raw to the data table for every header column the definition does not name. A job_provided definition already has valid_from_raw/valid_to_raw (filled from the job), so ADD COLUMN failed with 500. Repro: tmp/keep-ignored-repro.sql. Stopgap on master 7759d1fc6 (migration 20261130064034): add the data column only when missing. Owner 2026-11-30 07:00 settled the lasting design under dbmsxy: the file's date columns, like any unused file column, stay in the upload table only and are recorded once in the job's column list (import_job_column). The e2e check runs on review/import-columns.

## Acceptance
- [x] A SQL test (test/sql/437_upload_keeps_a_file_date_the_job_does_not_read): a job dated by its time frame accepts a file with valid_from, valid_to and an unknown column; those columns remain only in the upload table, the job lists each as not used with its reason, and the stored dates are the job's; the test passes
- [x] The dbmsxy e2e uploads a file with valid_from, valid_to and an unknown column (sample 2-unknown-and-date-columns.csv) into a job dated by its time frame, after ticking 'Upload without them', and gets 200

## Notes


check 1: test/sql/437 red before (tmp/4ecmkz-437-red.out: valid_from_raw already exists), green after; job stores its own dates 2026-01-01..infinity, file's 2020 dates kept in upload table only
landed 7759d1f on master 2026-11-30: fix(import): an upload keeps a file column the job already fills, such as…
Owner 2026-11-30 06:53-07:00: 7759d1fc6 fixes the 500 but hides the file's valid_from (kept in the upload table, shown nowhere), unlike my_notes which shows as my_notes_raw with a warning. Inconsistent with the declarative data table principle. Superseded by the dbmsxy design note of 07:00 (unused file columns stay in the upload table only, recorded once in the job's column list).
check 1 reset 14:20: it was ticked for the stopgap (red before in tmp/4ecmkz-437-red.out, green on 7759d1fc6). It now states the settled design and is ticked when 437 passes on review/import-columns.
check 1: test/sql/438 (66f565131, review/import-columns): a job dated by its time frame accepts valid_from, valid_to and unknown columns; they stay in the upload table only, listed filled_by_job with reason 'The job takes its dates from its time frame live'; stored dates 2026-01-01..infinity. 437 folded into 438.
check 2: import-upload-states-file-columns.spec.ts (66f565131): uploads a file with valid_from, valid_to and my_notes into a job dated by its time frame after ticking 'Upload without them', gets 200, and import_job_column lists valid_from/valid_to filled_by_job and my_notes unknown
Both checks hold on review/import-columns (66f565131). Done when that branch lands on master after owner review.
shipped in v2026.12.0 (7759d1f)
Landed on master in 96c1526f7.
## History
- 2026-11-30T07:39 todo -> doing/active (take)
- 2026-12-01T23:14 doing/active -> done (done, by release v2026.12.0: every check holds); was doing_since: 2026-11-30T07:39
