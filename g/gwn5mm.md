---
id: gwn5mm
title: "Same legal-unit file failed 3 times then imported on dev and demo"
state: todo
type: feature
priority: ""
assignee: []
labels: []
rank: "zzzzzzzzzzzx"
created: 2026-12-17
updated: 2026-12-17
---

## Goal
The co-worker's legal_unit_source_dates file imports on a fresh database with row errors only, never a job-wide system error.

## Purpose
Release gate (owner 2026-12-17): before the next RC, every failing import on dev and demo is understood and handled. hhz@ssb.no's 2026-12-08 uploads failed with database constraint errors instead of row errors: dev jobs 24-26 and demo jobs 96-99 failed, dev 27-28 (same 76-row file, minutes later) finished.

## Principle
Reproduce before fixing: replay the exact uploads on a fresh database at the code the servers ran, then at master. A file problem is a row error with a plain message; a job-wide crash or a failed job that leaves partial data is a defect.

## Details
Evidence in statbus_test tmp/rc-imports/ (read-only from niue): dev-job24..28-upload.csv are identical (76 rows); demo-job99-upload.csv is an edited 66-row version. Errors: dev 24 and demo 96 {process_contact_error: contact check 'One and only one statistical unit id must be set'}; dev 25-26, demo 97-99 error_in_processing_batch 'conflicting key value violates exclusion constraint location_type_establishment_id_valid' in import.process_location via sql_saga.temporal_merge (founding INSERT). The import queue runs one job at a time (worker.queue_registry import concurrency 1), so the same file failing 3 times then passing suggests failed jobs left data behind (committed batches) that changed the next run, or a state-dependent path. Dev 28's row errors are real file problems and are handled: duplicate tax_ident 2212760166 in rows 58-61; row 74 region with country 'UN' (not domestic) and its dependents 75-76; row 1 warning: unknown region 22562. The file mixes dates (birth_date DD.MM.YYYY, valid_from ISO): after vtz970 (4f36c3ed8) it fails the whole job on dates first, so the replay must convert dates to one format to reach the crash.

## Depends on

## Acceptance
- [ ] Replaying dev job 24's file on a fresh database at dev's code of 2026-12-08 reproduces the crash, or the ticket records why it does not
- [ ] The cause is named, with a SQL test red before and green after the fix
- [ ] A failed job leaves no partial data, or the ticket records that it does and why that is fine
- [ ] The file, dates made one format, imports on master with row errors only: duplicate tax_ident, non-domestic region

## Notes
