---
id: ahv2q2
title: "An import's row numbers follow the file's line order"
state: todo
type: bug
priority: ""
assignee: []
labels: []
group: ""
rank: "zzzzzzzzzzzx"
created: 2026-12-01
updated: 2026-12-01
---

## Goal
Row N of an import job, in the review page, the download and every error message, is line N of the uploaded file.

## Purpose
People find a refused row by its number in their file; on a 99,365-row upload, rows from 20,000 on were numbered up to 14 higher than their file line, so the review points at the wrong lines.

## Principle
The upload records each row's file line once, and every later step numbers rows by it; nothing reorders rows after the upload.

## Details
Found 2026-12-01 by a known-answer test on slot b: 20 planted rows in error, all found, but row_id 20005 was file line 20000, 50008 was 50000, 61014 was 61000, 99000 was 99000 (tmp/8yxcg3/8yxcg3_compare.txt, rowmap in tmp/8yxcg3/8yxcg3_rowmap.csv). Likely cause: admin.import_job_prepare copies the upload table with INSERT INTO data SELECT ... FROM upload, no ORDER BY (doc/db/function/admin_import_job_prepare(import_job).md line 117), so row_id (GENERATED ALWAYS AS IDENTITY in the data table) follows heap scan order, which a large COPY need not keep. The upload table has no line number column today.

## Depends on

## Acceptance
- [ ] A SQL test uploads a file large enough to reorder the scan (or forces it) and shows each row's row_id equals its file line; red on master, green after
- [ ] Duplicate-identifier messages ('appears in N rows: a, b') name file lines; shown by the same test

## Notes
