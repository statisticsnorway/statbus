---
id: 8yxcg3
title: "R guide: write CSV files that import correctly into StatBus"
state: "done"
type: feature
priority: ""
assignee: ["hibiscus"]
labels: []
group: ""
rank: "zzzzzzzzzzws"
created: 2026-12-01
updated: 2026-12-01
model: "claude-opus-5-5"
branch: "review/quoted-csv-header"
worktree: "/Users/jhf/ssb/statbus_test"
done_at: "2026-12-01T18:22"
done_release: "v2026.12.0"
---

## Goal
The R integration guide shows how to write a CSV that StatBus imports as meant: UTF-8, identifiers as text, every value quoted.

## Purpose
Files written from R on Windows commonly arrive garbled (Latin-1 read of UTF-8), with identifiers that lost leading zeros or became 1e+07, and the guide said nothing about writing files for import.

## Principle
General guidance in doc/integration/r/README.md, naming no installation or client; short; every recommendation tested in R in a UTF-8 and a Latin-1 session.

## Details
Owner 2026-12-01 18:17: no client-specific tasks; make it the general R integration section on UTF-8 and encoding. Also fix the broken links in doc/INTEGRATE.md (r/README.md and python/README.md live under doc/integration/). The earlier client-specific deliverables stay outside the repo.

## Depends on

## Acceptance
- [x] doc/integration/r/README.md has a section on writing CSV for import: UTF-8 read and write, identifiers kept as text, every value quoted with empty for missing, no re-save in Excel, and the one-time UTF-8 setting for R on Windows
- [x] Each recommended R snippet, run in R under LC_ALL=fr_FR.ISO8859-1 and fr_FR.UTF-8, writes the same bytes, keeps accents and leading zeros and quotes every value; evidence in tmp/8yxcg3/
- [x] The links from doc/INTEGRATE.md to the R and Python guides open the guides (doc/integration/...)

## Notes

Earlier scope (until 2026-12-01 18:17): a client-specific script planting known identifier conflicts, built by spider; its files live outside the repo. Its proof run on slot b found every planted conflict flagged as a duplicate, and found a StatBus bug: on a 99k-row upload the import data's row_id does not follow the file's line order (filed separately).
check 1: doc/integration/r/README.md section 'Writing a CSV for import' (commit on master): base-R and readr snippets (UTF-8 read/write, colClasses character, quoted, missing as ""), why each part matters, no Excel re-save, Make UTF-8 the default once on Windows.
check 2: tmp/8yxcg3/guide-results.txt: R 4.6.0/readr 2.2.0, both snippets byte-identical under fr_FR.ISO8859-1 and fr_FR.UTF-8 and equal to each other; zeros and accents kept, every value quoted, missing written ""; the described failures reproduced (12345, 9e+09, NA; nchar 13; CafÃ©; .Rprofile fixes plain read.csv).
check 3: doc/INTEGRATE.md links now integration/r/README.md and integration/python/README.md (both files exist), and its setup commands cd doc/integration/python and doc/integration/r.
landed aba0eb1 on master 2026-12-01: doc: the R guide shows how to write a CSV that imports correctly (8yxcg3)
shipped in v2026.12.0 (aba0eb1)
## History
- 2026-12-01T16:20 todo -> doing/active (take)
- 2026-12-01T18:13 handed to rabbit: spider's session ended (closed 2026-12-01 17:08)
- 2026-12-01T18:22 doing/active -> doing/review (review: hibiscus ticked the last own check)
- 2026-12-01T18:22 review 1 delivered to rabbit (session_rabbit_1788255452439_e2c96135756f0328)
- 2026-12-01T18:22 doing/review -> done (done); was doing_since: 2026-12-01T16:20; review_by: rabbit; review_since: 2026-12-01T18:22
- 2026-12-01T18:22 review 1 acknowledged by rabbit
