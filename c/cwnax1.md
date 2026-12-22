---
id: cwnax1
title: "PR #325: Erik's interactive map pages, now that the app has Units on a map"
state: todo
type: docs
priority: ""
assignee: []
labels: ["pr"]
rank: "00000000000a"
created: 2026-12-21
updated: 2026-12-21
stage: "design"
design_question: "**Vet PR #325** (Erik's standalone map pages: units with clustering and a stat toggle, and regions on a map).\n\nOn the PR you wrote that it stays open as reference until the app map replaces it (z2qt08). z2qt08, Units on a map, is now done.\n- **A. Close it now:** the app covers it. I comment on the PR with where each part lives in the app, and bundle the branch.\n- **B. Keep it open for the parts the app lacks:** name them (e.g. clustering, the stat variable toggle, legend sums), and each becomes its own ticket.\n\nI recommend that you open Reports \u003e Map and a unit's map once, then choose. I have not compared feature by feature."
design_for: "jhf"
design_since: "2026-12-22T14:19"
design_asked_by: "hibiscus"
---

## Goal
PR #325's standalone map pages are closed or kept for a stated reason, now that the app shows units and regions on a map.

## Purpose
Every PR gets its own ticket and the owner vets it here (2026-12-21). On the PR the owner wrote it stays open as reference until the app map replaces it; z2qt08 (Units on a map) is done.

## Principle
Close a PR only once the app covers what it offered, saying on the PR where each part went; keep the branch in a bundle.

## Details
PR https://github.com/statisticsnorway/statbus/pull/325, branch doc/norway-region-coordinates (Erik Søberg), +801: map/statistical_units.html (MapLibre, clustering, stat variable toggle, popups with region, activity and stats, per-type sums in the legend), map/regions_on_map.html (any instance via /rest/region), map/config.example.js, .gitignore for config.js. Owner's PR comment: tracked in z2qt08, stays open as reference until the app map replaces it. z2qt08 'Units on a map: unit, report, search, region list and the location edit form' is done. Older copy of the same pages: branch doc/api-reference (6k4dfb).

## Depends on

## Acceptance
- [ ] [Owner] Decides whether the app's map covers PR #325 (clustering, stat toggle, popups, legend sums), or which parts are still missing; recorded here
- [ ] PR #325 is closed on GitHub with a comment linking this ticket and naming where each part lives in the app, or kept open with the missing parts as their own tickets; the branch is bundled before deletion

## Questions
- 2026-12-21T17:53 question 1 by hibiscus to jhf (check 1):
  **Vet PR #325** (Erik's standalone map pages: units with clustering and a stat toggle, and regions on a map).
  
  On the PR you wrote that it stays open as reference until the app map replaces it (z2qt08). z2qt08, Units on a map, is now done.
  - **A. Close it now:** the app covers it. I comment on the PR with where each part lives in the app, and bundle the branch.
  - **B. Keep it open for the parts the app lacks:** name them (e.g. clustering, the stat variable toggle, legend sums), and each becomes its own ticket.
  
  I recommend that you open Reports > Map and a unit's map once, then choose. I have not compared feature by feature.
  answered 2026-12-22T14:19 by hibiscus:
    Asked again below, word for word, by hibiscus: hug tui lists questions by when they were asked, and this puts them in review order.
- 2026-12-22T14:19 question 2 by hibiscus to jhf (check 1):
  **Vet PR #325** (Erik's standalone map pages: units with clustering and a stat toggle, and regions on a map).
  
  On the PR you wrote that it stays open as reference until the app map replaces it (z2qt08). z2qt08, Units on a map, is now done.
  - **A. Close it now:** the app covers it. I comment on the PR with where each part lives in the app, and bundle the branch.
  - **B. Keep it open for the parts the app lacks:** name them (e.g. clustering, the stat variable toggle, legend sums), and each becomes its own ticket.
  
  I recommend that you open Reports > Map and a unit's map once, then choose. I have not compared feature by feature.

## Notes


## History
- 2026-12-21T17:53 todo -> todo/design (ask)
- 2026-12-22T14:19 answered design (check 1), by hibiscus, for hibiscus (todo/design -> todo/ready):
  > **Vet PR #325** (Erik's standalone map pages: units with clustering and a stat toggle, and regions on a map).
  >
  > On the PR you wrote that it stays open as reference until the app map replaces it (z2qt08). z2qt08, Units on a map, is now done.
  > - **A. Close it now:** the app covers it. I comment on the PR with where each part lives in the app, and bundle the branch.
  > - **B. Keep it open for the parts the app lacks:** name them (e.g. clustering, the stat variable toggle, legend sums), and each becomes its own ticket.
  >
  > I recommend that you open Reports > Map and a unit's map once, then choose. I have not compared feature by feature.
  Asked again below, word for word, by hibiscus: hug tui lists questions by when they were asked, and this puts them in review order.
- 2026-12-22T14:19 todo/ready -> todo/design (ask)
