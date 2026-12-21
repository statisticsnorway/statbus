---
id: 4txe0g
title: "Import rows warn on data source nlr although it exists"
state: todo
type: feature
priority: ""
assignee: []
labels: ["half-done","import-bugs"]
rank: "zzzzzzzzzzzq"
created: 2026-12-21
updated: 2026-12-21
design_question: "**Next release?** 4txe0g: import rows warn about data source nlr although it exists (seen on slot b).\n\nNot started yet.\n- **A. Yes, tag next-release:** a worker on slot a finds the cause and fixes it, with a SQL test red then green. Probably small.\n- **B. Wait:** the warning is wrong, but it does not stop an import.\n\nI recommend A, because every import naming that data source shows a false warning."
design_for: "jhf"
design_since: "2026-12-21T17:48"
design_asked_by: "hibiscus"
stage: "design"
---

## Goal
An import row whose job names an existing data source carries no data-source warning.

## Purpose
fox's 8p81cc review on slot b (2026-12-21): every row of Legal Unit, Establishment and Unit Update jobs with data source nlr carried a data-source warning, so warnings stop meaning something.

## Principle
Diagnose first (slot data, definition snapshot, or the data_source step); fix the cause, not the message.

## Details
Seen on slot b at master be8bd1731, jobs 22-24 (8p81cc shots-1, 05). The data source code nlr exists on slot b. Unknown whether other slots or the demo data show it.

## Depends on

## Acceptance
- [ ] The cause is recorded with a reproduction (SQL test or slot steps)
- [ ] A SQL test with a job naming an existing data source shows no data-source warning on its rows, red before the fix

## Questions
- 2026-12-21T17:48 question 1 by hibiscus to jhf:
  **Next release?** 4txe0g: import rows warn about data source nlr although it exists (seen on slot b).
  
  Not started yet.
  - **A. Yes, tag next-release:** a worker on slot a finds the cause and fixes it, with a SQL test red then green. Probably small.
  - **B. Wait:** the warning is wrong, but it does not stop an import.
  
  I recommend A, because every import naming that data source shows a false warning.

## Notes


## History
- 2026-12-21T17:48 todo -> todo/design (ask)
