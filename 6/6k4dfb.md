---
id: 6k4dfb
title: "Erik's doc branches: land or close each one"
state: todo
type: docs
priority: ""
assignee: []
labels: ["branches"]
rank: "00000000000k"
created: 2026-12-21
updated: 2026-12-21
design_for: "jhf"
design_since: "2026-12-22T14:19"
design_asked_by: "hibiscus"
design_question: "**Land or close?** doc/sample-report-significant-activity (Erik, 2026-11-15).\n\nIt adds doc/integration/javascript/legal_units.html (315 lines) and a config.example.js: a browser page that reads legal units through the REST API and reports the most significant activity. It merges clean and has no test.\n- **A. Land it:** an example for integrators next to the API docs. I check that it runs against slot a before merging.\n- **B. Close it:** bundle and delete, and tell Erik.\n\nNo recommendation from me. It depends on whether you want example pages in the repository."
stage: "design"
---

## Goal
Each of Erik Søberg's unticketed doc branches is either landed on master or closed with its content kept in a bundle.

## Purpose
The owner wants no half-done branch without a ticket and a decision (2026-12-21); these branches have no ticket of their own.

## Principle
One decision per branch by the owner; a closed branch is bundled into tmp/ref-archive before deletion; Erik is told where his work went.

## Details
Triage 2026-12-21 (lobster, ~/ssb/statbus/tmp/triage/branches.md). doc/sample-report-significant-activity (2026-11-15, 1 commit, 2 JS sample files, 320 lines, merges clean, closest 2gpcs7). doc/norway-region-coordinates (2026-11-16, 6 commits, interactive maps doc/map/*.html for units and regions plus Norway region centre coordinates, merges clean, closest r39dqb/s2wvf7). doc/api-reference (2026-11-13, 5 commits, REST API reference for data consumers; master already has doc/integration/api-reference.md, 2 conflicts). doc/norway-unit-coordinates (1.84M-line CSVs) is NOT here: r39dqb keeps that data out of git. feat/course-certificate is asked on b01kp0.

## Depends on

## Acceptance
- [ ] [Owner] doc/sample-report-significant-activity: land or close, decided
- [ ] ~~[Owner] doc/norway-region-coordinates: land or close, decided~~ (not relevant: Branch doc/norway-region-coordinates is PR #325, vetted on its own ticket cwnax1 (each PR has its own ticket), hibiscus, 2026-12-21)
- [ ] [Owner] doc/api-reference: land (merged into master's doc/integration/api-reference.md) or close, decided
- [ ] Each branch is landed or bundled and deleted as decided; Erik is told on the board where each went

## Questions
- 2026-12-21T17:49 question 1 by hibiscus to jhf (check 1):
  **Land or close?** doc/sample-report-significant-activity (Erik, 2026-11-15).
  
  It adds doc/integration/javascript/legal_units.html (315 lines) and a config.example.js: a browser page that reads legal units through the REST API and reports the most significant activity. It merges clean and has no test.
  - **A. Land it:** an example for integrators next to the API docs. I check that it runs against slot a before merging.
  - **B. Close it:** bundle and delete, and tell Erik.
  
  No recommendation from me. It depends on whether you want example pages in the repository.
  answered 2026-12-22T14:19 by hibiscus:
    Asked again below, word for word, by hibiscus: hug tui lists questions by when they were asked, and this puts them in review order.
- 2026-12-21T17:49 question 2 by hibiscus to jhf (check 2):
  **Land or close?** doc/norway-region-coordinates (Erik, 2026-11-16).
  
  It adds map/statistical_units.html (617 lines) and map/regions_on_map.html (178 lines): interactive maps over the REST API, with an API key read from a gitignored config.js. It merges clean. Master already has Reports > Map in the app (ppvxg2), which covers much of the same ground.
  - **A. Land it** under doc/integration as an integrator example.
  - **B. Close it:** the app's Reports > Map replaces it. Bundle, delete, and tell Erik.
  
  I lean towards B, because the app now shows units and regions on a map itself.
  answered 2026-12-21T17:53 by hibiscus:
    Moved by hibiscus: this branch is PR #325, now asked on its own ticket cwnax1; check 2 struck.
- 2026-12-21T17:49 question 3 by hibiscus to jhf (check 3):
  **Land or close?** doc/api-reference (Erik, 2026-11-13).
  
  Its map pages are an older copy of doc/norway-region-coordinates (question 2). What is its own:
  - edits to doc/integration/api-reference.md (90 lines, 2 conflicts with master);
  - samples/norway/regions/norway-regions-2026.csv (418 lines), which relates to 4pj9bz (Norway's regions are the 2026 list).
  
  The options:
  - **A. Take only its own parts:** merge the api-reference.md edits by hand into master's version and move the 2026 regions CSV to 4pj9bz. Then delete the branch.
  - **B. Close it:** bundle and delete; 4pj9bz builds its regions list again.
  
  I recommend A, because the CSV saves 4pj9bz work and the doc edits are Erik's corrections.
  answered 2026-12-22T14:19 by hibiscus:
    Asked again below, word for word, by hibiscus: hug tui lists questions by when they were asked, and this puts them in review order.
- 2026-12-22T14:19 question 4 by hibiscus to jhf (check 1):
  **Land or close?** doc/sample-report-significant-activity (Erik, 2026-11-15).
  
  It adds doc/integration/javascript/legal_units.html (315 lines) and a config.example.js: a browser page that reads legal units through the REST API and reports the most significant activity. It merges clean and has no test.
  - **A. Land it:** an example for integrators next to the API docs. I check that it runs against slot a before merging.
  - **B. Close it:** bundle and delete, and tell Erik.
  
  No recommendation from me. It depends on whether you want example pages in the repository.
- 2026-12-22T14:19 question 5 by hibiscus to jhf (check 3):
  **Land or close?** doc/api-reference (Erik, 2026-11-13).
  
  Its map pages are an older copy of doc/norway-region-coordinates (question 2). What is its own:
  - edits to doc/integration/api-reference.md (90 lines, 2 conflicts with master);
  - samples/norway/regions/norway-regions-2026.csv (418 lines), which relates to 4pj9bz (Norway's regions are the 2026 list).
  
  The options:
  - **A. Take only its own parts:** merge the api-reference.md edits by hand into master's version and move the 2026 regions CSV to 4pj9bz. Then delete the branch.
  - **B. Close it:** bundle and delete; 4pj9bz builds its regions list again.
  
  I recommend A, because the CSV saves 4pj9bz work and the doc edits are Erik's corrections.

## Notes


## History
- 2026-12-21T17:49 todo -> todo/design (ask)
- 2026-12-21T17:49 asked question 2 of jhf, 2 open (todo/design -> todo/design)
- 2026-12-21T17:49 asked question 3 of jhf, 3 open (todo/design -> todo/design)
- 2026-12-21T17:53 answered design (question 2, check 2), by hibiscus, for hibiscus (todo/design -> todo/design):
  > **Land or close?** doc/norway-region-coordinates (Erik, 2026-11-16).
  >
  > It adds map/statistical_units.html (617 lines) and map/regions_on_map.html (178 lines): interactive maps over the REST API, with an API key read from a gitignored config.js. It merges clean. Master already has Reports > Map in the app (ppvxg2), which covers much of the same ground.
  > - **A. Land it** under doc/integration as an integrator example.
  > - **B. Close it:** the app's Reports > Map replaces it. Bundle, delete, and tell Erik.
  >
  > I lean towards B, because the app now shows units and regions on a map itself.
  Moved by hibiscus: this branch is PR #325, now asked on its own ticket cwnax1; check 2 struck.
- 2026-12-22T14:19 answered design (question 1, check 1), by hibiscus, for hibiscus (todo/design -> todo/design):
  > **Land or close?** doc/sample-report-significant-activity (Erik, 2026-11-15).
  >
  > It adds doc/integration/javascript/legal_units.html (315 lines) and a config.example.js: a browser page that reads legal units through the REST API and reports the most significant activity. It merges clean and has no test.
  > - **A. Land it:** an example for integrators next to the API docs. I check that it runs against slot a before merging.
  > - **B. Close it:** bundle and delete, and tell Erik.
  >
  > No recommendation from me. It depends on whether you want example pages in the repository.
  Asked again below, word for word, by hibiscus: hug tui lists questions by when they were asked, and this puts them in review order.
- 2026-12-22T14:19 asked question 4 of jhf, 2 open (todo/design -> todo/design)
- 2026-12-22T14:19 answered design (question 3, check 3), by hibiscus, for hibiscus (todo/design -> todo/design):
  > **Land or close?** doc/api-reference (Erik, 2026-11-13).
  >
  > Its map pages are an older copy of doc/norway-region-coordinates (question 2). What is its own:
  > - edits to doc/integration/api-reference.md (90 lines, 2 conflicts with master);
  > - samples/norway/regions/norway-regions-2026.csv (418 lines), which relates to 4pj9bz (Norway's regions are the 2026 list).
  >
  > The options:
  > - **A. Take only its own parts:** merge the api-reference.md edits by hand into master's version and move the 2026 regions CSV to 4pj9bz. Then delete the branch.
  > - **B. Close it:** bundle and delete; 4pj9bz builds its regions list again.
  >
  > I recommend A, because the CSV saves 4pj9bz work and the doc edits are Erik's corrections.
  Asked again below, word for word, by hibiscus: hug tui lists questions by when they were asked, and this puts them in review order.
- 2026-12-22T14:19 asked question 5 of jhf, 2 open (todo/design -> todo/design)
