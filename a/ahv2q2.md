---
id: ahv2q2
title: "An import's row numbers follow the file's line order"
state: "done"
type: bug
priority: ""
assignee: ["hibiscus"]
labels: []
group: ""
rank: "zzzzzzzzzzzh"
created: 2026-12-01
updated: 2026-12-01
model: "claude-opus-5-5"
branch: "master"
worktree: "/Users/jhf/ssb/statbus_test"
done_at: "2026-12-01T21:19"
done_release: "v2026.12.0"
---

## Goal
Row N of an import job, in the review page, the download and every error message, is line N of the uploaded file.

## Purpose
People find a refused row by its number in their file; on a 99,365-row upload, rows from 20,000 on were numbered up to 14 higher than their file line, so the review points at the wrong lines.

## Principle
The upload records each row's file line once, and every later step numbers rows by it; nothing reorders rows after the upload.

## Details
Found 2026-12-01 by a known-answer test on slot b: 20 planted rows in error, all found, but row_id 20005 was file line 20000, 50008 was 50000, 61014 was 61000 (tmp/8yxcg3/8yxcg3_compare.txt). Cause: COPY into an upload table created in an earlier transaction stores later lines in free space on earlier pages, so the upload table's physical order is not the file's; admin.import_job_prepare copied it in physical order into the data table, whose identity row_id then followed that order. Fix (migration 20261201184705): the upload table gets row_id GENERATED ALWAYS AS IDENTITY, numbered as COPY reads each line; prepare copies it into the data table (OVERRIDING SYSTEM VALUE); import_job_clone copies file columns ORDER BY row_id; existing upload tables are given row_id in their current physical order, which is how their data rows are numbered, so existing jobs keep their numbers. Loaders and tests that ran \copy without a column list now name the file's columns.

## Depends on

## Acceptance
- [x] SQL test test/sql/439_import_rows_are_numbered_in_file_order.sql uploads a file large enough that COPY stores its lines out of order, and shows each row's row_id equals its file line; red on master, green after
- [x] Duplicate-identifier messages ('appears in N rows: a, b') name file lines; shown by the same test
- [x] E2E app/tests/e2e/import-quoted-header.spec.ts uploads a file through the import page and shows each row numbered by its line, in Chromium and Firefox

## Notes


jhf 18:28: fix it; a row id assigned at upload and copied to the data table is sensible, as long as nothing relies on the upload table's exact column set (the file has no row id). Land when all tests pass.
check 1: test/sql/439_import_rows_are_numbered_in_file_order.sql (database-per-test, job committed before a \copy of a 3,000-line file, as production): red on master 2564/3000 data rows numbered by file line (tmp/test-439-red.log); green with migration 20261201184705: 3000/3000 in the data and the upload table (tmp/test-439-green.log).
check 2: test 439 (same file, lines 7, 2000, 2900 share tax_ident 900000007): each of the three rows' error reads 'Duplicate identifier: tax_ident=900000007 appears in 3 rows: 7, 2000, 2900' (row_id 7, 2000, 2900 = their file lines).
check 3: app/tests/e2e/import-quoted-header.spec.ts 'an uploaded file's rows are numbered by their lines': uploads test/data/439 (3,000 lines) through /import/legal-units; all 3,000 upload rows have row_id = phone_number = line; passes in Chromium and Firefox on :3031 against the migrated DB
landed d784091 on master 2026-12-01 (rebased on 64d7f4fbe). Full suite (tmp/test-ahv2q2-all.log): all pass except 401's ES timing status, SLOW under load 25-34; the A/B with master's functions (down migration) measured the same (ES 788 s, SLOW, 100 analytics tasks), so not this change; expected keeps OK. E2E 4 import specs pass in Chromium and Firefox.
Reflection (open, 2026-12-01, hibiscus): The AGENTS.md line 'Run the relevant regression suite' left a gap: the 4xx import tests are not in the fast suite, so the 1zpg7g default-review change had already landed with 402 stalling at waiting_for_review; only the full suite (dev.sh test all) found it. Also, 401's ES status column reports machine load, so its expected file can fail on a loaded machine with no regression; an A/B with the down migration was needed to tell.
shipped in v2026.12.0 (d784091)
## History
- 2026-12-01T18:29 todo -> doing/active (take with n89cmm)
- 2026-12-01T18:58 doing/active -> doing/review (review: hibiscus ticked the last own check)
- 2026-12-01T18:58 review 1 delivered to rabbit (session_rabbit_1788255452439_e2c96135756f0328)
- 2026-12-01T18:58 review 1 acknowledged by rabbit
- 2026-12-01T21:19 doing/review -> done (done); was doing_since: 2026-12-01T18:29; doing_with: n89cmm; review_by: rabbit; review_since: 2026-12-01T18:58
