---
id: 8yxcg3
title: "Morocco sample: an R script that plants known conflicts"
state: "doing"
type: feature
priority: ""
assignee: ["rabbit"]
labels: []
group: ""
rank: "zzzzzzzzzzzq"
created: 2026-12-01
updated: 2026-12-01
doing_since: "2026-12-01T16:20"
stage: "active"
model: "claude-opus-5-5"
branch: "review/quoted-csv-header"
worktree: "/Users/jhf/ssb/statbus_test"
---

## Goal
One short R script the client runs on Windows plants random but reproducible identifier problems and lists them in plain French.

## Purpose
The client's sample mixed accidental and deliberate conflicts, so nobody can tell whether StatBus flagged the right rows; a known answer lets the client check StatBus's review page himself.

## Principle
Act as the client: know only the CSV format and that each identifier column identifies one unit, not StatBus internals. Start from the conflict-free corrected sample, plant few problems, record every one, keep the script readable; nothing in StatBus changes.

## Details
Owner brief of 2026-12-01 16:30 replaced the first brief (StatBus-informed kinds, slot upload). Inputs in ~/Downloads/statbus-maroc/: corrected CSV (99,365 rows, unique tax/cnss/hcp/ice idents). Script uses set.seed; kinds: same value (tax, ice), leading zeros (cnss, hcp), empty (tax, ice). Outputs UTF-8, every value quoted, NA as "". Answer list: row, column, value, problem, clashing row, French explanation. Deliverables in ~/Downloads/statbus-maroc/conflits-connus/ with LISEZMOI.md. No slot upload needed (test slots are Norway, lack the ident types). Earlier slot-b run (first brief) found StatBus import row_id not following file order: evidence tmp/8yxcg3/.

## Depends on

## Acceptance
- [x] Run under LC_ALL=fr_FR.ISO8859-1 and fr_FR.UTF-8, the script writes byte-identical CSV and answer list; the cmp result is saved in tmp/8yxcg3/
- [x] An independent reading of the CSV (not the R script) finds exactly the rows and columns in the answer list, no other column changed, every value quoted; saved in tmp/8yxcg3/
- [x] Script, CSV, answer list and French LISEZMOI.md (what is planted, how to run, how to compare with StatBus's review page) are in ~/Downloads/statbus-maroc/conflits-connus/
- [ ] [Owner] jhf reads the script and the French explanation and accepts them; recorded in a task note; outcome: sent to the client, or revised as he says

## Notes


check 1: Rscript in LC_ALL=fr_FR.UTF-8 and fr_FR.ISO8859-1: both CSVs byte-identical (cmp), sha1 csv d7a21b3c, answers a0af36bd
check 2: slot b (country MA, +cnss/hcp/ice ident types), idents+name copy, job maroc_conflits2 finished 99345/99365: exactly 20 error rows = the 20 planted file rows, each with the expected Duplicate identifier type=value. Bug: row_id != file row order (97,207 of 99,365 rows shifted, e.g. file 20000 -> row_id 20005), so messages' row numbers differ for 12 of 20. Evidence tmp/8yxcg3/
Files in ~/Downloads/statbus-maroc/conflits-connus/. StatBus bug: import data row_id does not follow file line order on a 99k upload; reported, not fixed.
check 1: tmp/8yxcg3/locale_cmp.txt: both files identical under ISO8859-1 vs UTF-8
check 2: tmp/8yxcg3/independent_check.txt (python csv): found 18 = answers 18, match True, other cols changed 0, all quoted True
check 3: planter_conflits.R, legal_units_conflits_connus.csv, reponses_attendues.csv, LISEZMOI.md present
hibiscus reviewed 17:20: 54-line script, French intent comments, set.seed(2026), 10 planted problems on 18 rows (5 same value tax/ice, 3 leading-zero cnss/hcp, 2 empty tax/ice), answer list of 18 rows. Spot-checked rows 79/66595 (cnss 3286141 vs 003286141), 1647/77694 (tax 72486410), 29284 (empty ice) against the CSV: match. Ready for jhf.
## History
- 2026-12-01T16:20 todo -> doing/active (take)
- 2026-12-01T18:13 handed to rabbit: spider's session ended (closed 2026-12-01 17:08)
