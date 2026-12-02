---
id: h3sywx
title: "A CSV with quoted column names uploads"
state: "done"
type: bug
priority: ""
assignee: ["hibiscus"]
labels: []
group: ""
rank: "zzzzzzzzzzz9"
created: 2026-12-01
updated: 2026-12-01
model: "claude-opus-5-5"
branch: "review/quoted-csv-header"
worktree: "/Users/jhf/ssb/statbus_test"
done_at: "2026-12-01T16:24"
done_release: "v2026.12.0"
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
- [x] [Owner] jhf uploads a quoted-header CSV on the test slot in his Firefox and gives the go to land; recorded in a task note; outcome: landed, or revised as he says

## Notes

check 1: Red on the old route (git show HEAD:route.ts): 'Expected: not waiting_for_upload' (tmp/test-quoted-header-red.log); green with the fix in Chromium (tmp/test-quoted-header-green.log) and Firefox (1 passed). Unit: src/lib/csv-header.test.ts 4/4.


check 1: Red on the old route (git show HEAD:route.ts): 'Expected: not waiting_for_upload' (tmp/test-quoted-header-red.log); green with the fix in Chromium (tmp/test-quoted-header-green.log) and Firefox. Unit src/lib/csv-header.test.ts 4/4. Commit 6f19edbc1 on review/quoted-csv-header.
jhf 2026-12-01 15:17: the corrected Morocco file, written by R with quoted headers, passed the page's checks but the upload failed: column ""tax_ident"" of relation import_job_N_upload does not exist.
check 2: jhf 2026-12-01 16:13-16:22 uploaded the quoted file on :3031 in Firefox: it went through the upload to analysis (its rows then refused only because the test slot's country is Norway, expected); 16:23 'land the quoted-header fix'. Landed 22cdc1f63 (rebased on 7a2e2325b).
landed 22cdc1f on master 2026-12-01: fix(import): a CSV with quoted column names uploads its rows (h3sywx)
rabbit review 16:24 (task already done when read): looks right. The route reads the header with the same CSV parser as the preview, so quoted names, commas and doubled quotes inside quotes, a BOM and CR give the names the file means; COPY gets quoted identifiers; unit tests cover each case; the e2e is red on the old route and green in both browsers. dbmsxy's review/import-columns rewrites the same route block; rabbit keeps csvHeaderNames when rebasing it.
shipped in v2026.12.0 (22cdc1f)
## History
- 2026-12-01T15:29 todo -> doing/active (take with n89cmm)
- 2026-12-01T16:23 doing/active -> doing/review (review: hibiscus ticked the last own check)
- 2026-12-01T16:23 review 1 delivered to rabbit (session_rabbit_1788255452439_e2c96135756f0328)
- 2026-12-01T16:23 review 1 acknowledged by rabbit
- 2026-12-01T16:24 doing/review -> done (done); was doing_since: 2026-12-01T15:29; doing_with: n89cmm; review_by: rabbit; review_since: 2026-12-01T16:23
