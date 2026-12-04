---
id: 42ffhx
title: "Date error messages name their column and value, not the row"
state: "done"
type: feature
priority: ""
assignee: ["date-errors"]
labels: []
group: ""
rank: "zzzzzzzzzzzl"
created: 2026-12-03
updated: 2026-12-03
model: "claude-opus-5-5"
branch: "master"
worktree: "/Users/jhf/ssb/statbus_test"
done_at: "2026-12-04T18:34"
---

## Goal
Each date error reads as one sentence that starts with its own column and value, as the code and identifier errors do.

## Purpose
The owner found the date errors repeat what the row already shows (row number, unit name, identifier) and repeat the same text in both cells. He approved this wording on 2026-12-03.

## Principle
Same style as '<code> is not a region in use. Fix the code…': column and value first, then the reason, then the fix. No row number, name or identifier. Red then green; migration from \sf dumps.

## Details
Approved wording: birth_date cell 'birth_date 2025-06-01 is on or after death_date 2025-03-01, so the unit never exists. Correct birth_date or death_date.' death_date cell 'death_date 2025-03-01 is on or before birth_date 2025-06-01, so the unit never exists. Correct birth_date or death_date.' future birth 'birth_date 2026-12-03 is after 2026-12-02, the day this import was analysed, so the birth has not happened yet. Correct birth_date.' death after period: death_date cell 'death_date 2026-12-31 is after this row's period, 2025-01-01 to 2025-12-31. A death belongs in the row whose period ends at it. Correct death_date or the period.'; valid_to cell 'valid_to 2025-12-31 ends before death_date 2026-12-31. A death belongs in the row whose period ends at it. Correct death_date or the period.' Current text: import_analyse_date_consistency (doc/db/function). Example data: test slot jobs 46 (legal units) and 47 (establishments), rows 1, 2, 4, 6.

## Depends on

## Acceptance
- [x] A SQL test shows each of the five messages exactly as worded above for legal units and establishments, failing before the change
- [x] The job data page shows them in their cells in Chromium and Firefox (screenshots read)

## Notes


check 1: test 458 expected updated to the five approved messages for LU and ES: failed before (tmp/test-458-red.log in statbus_h, 14 lines differ), passes after migration 20261203125301; fast suite 148/148 after accepting 350's combined message (commit 793d6672c on date-error-wording)
check 2: Job data page, jobs import_d1jd65_lu/es on slot h, rows 1,2,4,7 show each message under its column in Chromium and Firefox: ~/ssb/statbus_h/tmp/shot-{chromium,firefox}-import_d1jd65_{lu,es}.png (read)
Owner reports Firefox approval of wording and triangles, retaining red border. Landed frontend 7582ceeb6. CI checked 2026-12-03 15:36 UTC: app build/lint, Go Test, Images, Harness Selftest still in_progress. Upgrade Arc Harness 47140003234 failed, not yet diagnosed. Task remains open pending CI review. Preserve statbus_h tmp logs and screenshots, do not remove worktree.
landed 234fb09 on master 2026-12-03: import: date errors name their column and value, not the row (42ffhx)
landed 3aab260 on master 2026-12-03: import: birth/death-outside-period and later-year date errors name their column…
landed 7582cee on master 2026-12-03: app: a cell an import error is about shows a red triangle with its message…
Correction to my 15:36 note: owner asked for slot h to be removed completely; ~/ssb/statbus_h (with its tmp logs and screenshots) was removed 2026-12-03 15:43. Example rows: the slot h jobs import_d1jd65_lu/es used rows 1,2,4,7; details' 1,2,4,6 refer to test-slot jobs 46/47. CI at 7582ceeb6: Go Test, app build & lint, Images, Harness Selftest success. Upgrade Arc Harness 47140003234 was a mis-dispatch (TO 9ac27ea79 at ref 7582ceeb6, refused by ladder-candidate.sh before any test), unrelated to 42ffhx. Master tip e6f8ad5d3: all of these plus Fast Tests success.
Reflection (open, 2026-12-04, hibiscus): The coordinator wrote 'preserve statbus_h' on the task while the owner wanted slots freed; worker-local evidence (logs, screenshots) in a slot worktree is lost when the slot is removed, so evidence meant to outlive the slot belongs on the task or in the shared tmp/.
## History
- 2026-12-03T12:51 todo -> doing/active (take)
- 2026-12-04T18:34 doing/active -> done (done); was doing_since: 2026-12-03T12:51
