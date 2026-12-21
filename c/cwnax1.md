---
id: cwnax1
title: "PR #325: Erik's interactive map pages, now that the app has Units on a map"
state: todo
type: docs
priority: ""
assignee: []
labels: []
rank: "zzzzzzzzzzzx"
created: 2026-12-21
updated: 2026-12-21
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

## Notes
