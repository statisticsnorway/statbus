---
id: 8yxcg3
title: "Morocco sample: an R script that plants known conflicts"
state: "doing"
type: feature
priority: ""
assignee: ["maroc-worker"]
labels: []
group: ""
rank: "zzzzzzzzzzzy"
created: 2026-12-01
updated: 2026-12-01
doing_since: "2026-12-01T16:20"
stage: "active"
model: "claude-opus-5-5"
branch: "review/quoted-csv-header"
worktree: "/Users/jhf/ssb/statbus_test"
---

## Goal
A short R script, commented in French, plants a documented set of identifier conflicts and lists the rows StatBus must refuse.

## Purpose
The client's sample mixed accidental and deliberate conflicts, so nobody can tell whether StatBus flagged the right rows; a known answer shows that validation catches exactly what it should.

## Principle
The base data is the conflict-free corrected sample; conflicts are added deliberately, a few of each kind, each recorded in the answer list; the script stays as simple and succinct as possible, UTF-8 and every value quoted; nothing in StatBus changes.

## Details
Inputs in ~/Downloads/statbus-maroc/: the corrected script 'script_preparation_echantillon_2 pour chargement statbus (corrige).R' and its output 'legal_units_echantillon_fictif_2_Statbus (corrige, tout entre guillemets).csv' (99,365 rows, unique tax/cnss/hcp/ice idents). The answer list gives, per planted row: row number, identifier, kind and the expected StatBus message. StatBus behaviour to read before choosing kinds: test/sql/340_duplicate_tax_ident_small_file.sql, 341_duplicate_tax_ident_big_file.sql, 345_duplicate_idents_history_import.sql, 342_hierarchical_ident_import.sql and their expected .out ('Duplicate identifier: tax_ident=X appears in N rows').

## Depends on

## Acceptance
- [x] The script, run in R in a UTF-8 and a Latin-1 (Windows-like) session, writes the same CSV and the same answer list
- [x] Uploaded on a StatBus slot, the job's rows in error are exactly the answer list's rows, with the expected messages; the comparison is saved in tmp/
- [ ] [Owner] jhf reads the script and the French explanation and accepts them; recorded in a task note; outcome: sent to the client, or revised as he says

## Notes


check 1: Rscript in LC_ALL=fr_FR.UTF-8 and fr_FR.ISO8859-1: both CSVs byte-identical (cmp), sha1 csv d7a21b3c, answers a0af36bd
check 2: slot b (country MA, +cnss/hcp/ice ident types), idents+name copy, job maroc_conflits2 finished 99345/99365: exactly 20 error rows = the 20 planted file rows, each with the expected Duplicate identifier type=value. Bug: row_id != file row order (97,207 of 99,365 rows shifted, e.g. file 20000 -> row_id 20005), so messages' row numbers differ for 12 of 20. Evidence tmp/8yxcg3/
Files in ~/Downloads/statbus-maroc/conflits-connus/. StatBus bug: import data row_id does not follow file line order on a 99k upload; reported, not fixed.
## History
- 2026-12-01T16:20 todo -> doing/active (take)
