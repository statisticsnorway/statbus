---
id: r39dqb
title: "Norway unit coordinates reach the Norway installation without entering git"
state: todo
type: feature
priority: ""
assignee: []
labels: ["pr"]
rank: "00000000000d"
created: 2026-11-18
updated: 2026-11-18
stage: "design"
design_question: "**Vet PR #326** (Erik's Norway coordinate files, about 50 MB each, 1.84 million lines), and decide where they live (check 1).\n\nSince the PR, two things have landed. dbmsxy lets an update touch only the columns given. 8p81cc's Unit Update takes legal units and establishments in one file, with latitude and longitude. So the coordinates can probably load as one Unit Update job on Norway, after a proof on a slot.\n- **A. Files outside git:** Erik's copy, or a file on rune, loaded on Norway as a Unit Update job. Close PR #326 with that comment. Its regions CSV goes to 4pj9bz.\n- **B. In the repository with Git LFS:** every installation's checkout carries 100 MB it does not use.\n- **C. As a release asset**, downloaded by Norway's getting-started.\n\nI recommend A. It keeps the repository small, and the import path now exists."
design_for: "jhf"
design_since: "2026-12-22T14:19"
design_asked_by: "hibiscus"
---

## Goal
The Norway installation gets coordinates for its legal units and establishments from Erik's data without the CSV files entering git.

## Purpose
Coordinates let units be shown on a map (z2qt08). Erik's PR https://github.com/statisticsnorway/statbus/pull/326 (rsbssbno, 2026-11-14) adds them as files under samples/norway: about 1M legal units and 792K establishments, +1,841,178 lines, about 100 MB.

## Principle
No huge data files in the repository (owner 2026-11-17). The coordinates are specific to the Norway installation and come from the register, so they travel the way Norway's other data does (an import), not inside the code.

## Relevant details
Former goal: The Norway installation gets coordinates for its legal units and establishments from Erik's data (PR #326) without the large CSV files entering the repository.

Files: samples/norway/legal_unit/statistical_units_legal_coords.csv and samples/norway/establishment/statistical_units_estab_coords.csv (tax_ident, name, physical_latitude, physical_longitude), samples/norway/regions/norway-regions-2026.csv. Erik's note: name is required today and may go once import can match on tax_ident alone. The column names assume PR #327's rename. The owner has ideas on how to handle this and expects to adapt the work.

## Depends on

- kvbebr
- dbmsxy
## Acceptance
- [ ] [Owner] Decides where the coordinate files live and how Norway loads them; the answer is recorded in the notes
- [ ] Norway's units carry the coordinates after the agreed load, shown by a count of units with physical coordinates on the Norway database
- [ ] PR #326 is closed on GitHub with a comment that links this task and says where the data went

## Questions
- 2026-12-21T17:53 question 1 by hibiscus to jhf (check 1):
  **Vet PR #326** (Erik's Norway coordinate files, about 50 MB each, 1.84 million lines), and decide where they live (check 1).
  
  Since the PR, two things have landed. dbmsxy lets an update touch only the columns given. 8p81cc's Unit Update takes legal units and establishments in one file, with latitude and longitude. So the coordinates can probably load as one Unit Update job on Norway, after a proof on a slot.
  - **A. Files outside git:** Erik's copy, or a file on rune, loaded on Norway as a Unit Update job. Close PR #326 with that comment. Its regions CSV goes to 4pj9bz.
  - **B. In the repository with Git LFS:** every installation's checkout carries 100 MB it does not use.
  - **C. As a release asset**, downloaded by Norway's getting-started.
  
  I recommend A. It keeps the repository small, and the import path now exists.
  answered 2026-12-22T14:19 by hibiscus:
    Asked again below, word for word, by hibiscus: hug tui lists questions by when they were asked, and this puts them in review order.
- 2026-12-22T14:19 question 2 by hibiscus to jhf (check 1):
  **Vet PR #326** (Erik's Norway coordinate files, about 50 MB each, 1.84 million lines), and decide where they live (check 1).
  
  Since the PR, two things have landed. dbmsxy lets an update touch only the columns given. 8p81cc's Unit Update takes legal units and establishments in one file, with latitude and longitude. So the coordinates can probably load as one Unit Update job on Norway, after a proof on a slot.
  - **A. Files outside git:** Erik's copy, or a file on rune, loaded on Norway as a Unit Update job. Close PR #326 with that comment. Its regions CSV goes to 4pj9bz.
  - **B. In the repository with Git LFS:** every installation's checkout carries 100 MB it does not use.
  - **C. As a release asset**, downloaded by Norway's getting-started.
  
  I recommend A. It keeps the repository small, and the import path now exists.

## Notes

2026-11-21 (Rabbit) Slack context: Erik could not load his coordinate files on no.statbus (2026-11-11 to 18). Cause and the fix direction are in dbmsxy (update only given columns: PATCH_FOR_PORTION_OF) and 2tsdqp (analysis must refuse rows processing would fail). Loading the coordinates waits on dbmsxy.

2026-11-21 21:45 hibiscus checked PR #326's files (copies in tmp/hug/z2qt08-data/pr326/): (1) legal_unit/statistical_units_legal_coords.csv has exactly 1,048,575 data rows, Excel's sheet limit, and stops at 'WORKS ON MY MACHINE AS'; Norway has 1,134,475 current legal units, 8,612 sorting after that name (W-Z, Æ, Ø, Å) are missing: the file was cut by Excel. (2) establishment/statistical_units_estab_coords.csv: 770,040 rows, 4,711 without a longitude (409 rows of 2 fields, 4,302 of 3: a name with a comma or line break broke the CSV quoting), 10 outside Norway's box (lat 57-81, lon -10-35). No duplicate tax_ident in either. A fresh export from Erik's source (not through Excel) fixes both.

2026-11-23 (Rabbit) Coordinate names: jbc5bs (hibiscus, after z2qt08) renames them to latitude, longitude, altitude everywhere (regions drop center_, units drop physical_, postal locations carry none). Use today's names until jbc5bs lands; whichever lands later uses the new names.

PR #326 (https://github.com/statisticsnorway/statbus/pull/326, Erik, 2026-11-14, +1,841,178): samples/norway legal unit and establishment coordinate CSVs (tax_ident,name,physical_latitude,physical_longitude, about 50 MB each) plus samples/norway/regions/norway-regions-2026.csv. Since then: dbmsxy (update only given columns) is done, and 8p81cc's Unit Update (migration 20261221172223) carries physical latitude and longitude for legal units and establishments in one file. hibiscus, 2026-12-21


## History
- 2026-12-21T17:53 todo -> todo/design (ask)
- 2026-12-22T14:19 answered design (check 1), by hibiscus, for hibiscus (todo/design -> todo/ready):
  > **Vet PR #326** (Erik's Norway coordinate files, about 50 MB each, 1.84 million lines), and decide where they live (check 1).
  >
  > Since the PR, two things have landed. dbmsxy lets an update touch only the columns given. 8p81cc's Unit Update takes legal units and establishments in one file, with latitude and longitude. So the coordinates can probably load as one Unit Update job on Norway, after a proof on a slot.
  > - **A. Files outside git:** Erik's copy, or a file on rune, loaded on Norway as a Unit Update job. Close PR #326 with that comment. Its regions CSV goes to 4pj9bz.
  > - **B. In the repository with Git LFS:** every installation's checkout carries 100 MB it does not use.
  > - **C. As a release asset**, downloaded by Norway's getting-started.
  >
  > I recommend A. It keeps the repository small, and the import path now exists.
  Asked again below, word for word, by hibiscus: hug tui lists questions by when they were asked, and this puts them in review order.
- 2026-12-22T14:19 todo/ready -> todo/design (ask)
