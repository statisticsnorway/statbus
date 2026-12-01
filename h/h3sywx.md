---
id: h3sywx
title: "A CSV with quoted column names uploads"
state: "doing"
type: bug
priority: ""
assignee: ["hibiscus"]
labels: []
group: ""
rank: "zzzzzzzzzzzy"
created: 2026-12-01
updated: 2026-12-01
doing_since: "2026-12-01T15:29"
doing_with: "n89cmm"
stage: "active"
model: "claude-opus-5-5"
branch: "review/quoted-csv-header"
worktree: "/Users/jhf/ssb/statbus_test"
---

## Goal
A CSV whose header quotes its column names, as R's write.csv writes it, uploads its rows like an unquoted one.

## Purpose
Files written by R's write.csv, and by many other exports, quote every column name, so an upload that cannot read a quoted header refuses common, valid files.

## Principle
The upload reads the header line as CSV, with the same parser as the page's preview, and names those columns to COPY; nothing else about the upload changes.

## Details
Cause: app/src/app/api/import/upload/route.ts split the header on commas and quoted each name for COPY, so a quoted name reached COPY as """name""". Fix: csvHeaderNames and quotedIdentifier in app/src/lib/csv-header.ts. Repro: tmp/quoted-header-red.log (page), tmp/quoted-header-probe.ts.

## Depends on

## Acceptance
- [x] app/tests/e2e/import-quoted-header.spec.ts fails on the old route and passes on the fix, in Chromium and Firefox
- [ ] [Owner] jhf uploads a quoted-header CSV on the test slot in his Firefox and gives the go to land; recorded in a task note; outcome: landed, or revised as he says

## Notes

check 1: Red on the old route (git show HEAD:route.ts): 'Expected: not waiting_for_upload' (tmp/test-quoted-header-red.log); green with the fix in Chromium (tmp/test-quoted-header-green.log) and Firefox (1 passed). Unit: src/lib/csv-header.test.ts 4/4.


check 1: Red on the old route (git show HEAD:route.ts): 'Expected: not waiting_for_upload' (tmp/test-quoted-header-red.log); green with the fix in Chromium (tmp/test-quoted-header-green.log) and Firefox. Unit src/lib/csv-header.test.ts 4/4. Commit 6f19edbc1 on review/quoted-csv-header.
jhf 2026-12-01 15:17: the corrected Morocco file, written by R with quoted headers, passed the page's checks but the upload failed: column ""tax_ident"" of relation import_job_N_upload does not exist.
## History
- 2026-12-01T15:29 todo -> doing/active (take with n89cmm)
