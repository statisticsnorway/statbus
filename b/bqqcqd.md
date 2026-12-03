---
id: bqqcqd
title: "Search filters keep the code first where the list is ordered by code"
state: "done"
type: feature
priority: ""
assignee: ["ident-editor"]
labels: []
group: ""
rank: "zzzzzzzzzzzx"
created: 2026-12-03
updated: 2026-12-03
model: "claude-opus-5-5"
branch: "master"
worktree: "/Users/jhf/ssb/statbus"
done_at: "2026-12-03T09:14"
---

## Goal
Activity category, legal form, region and sector filters read 'CODE Name' again, matching their code order; others keep 'Name (CODE)'.

## Purpose
Owner review of rc.04 (2026-12-03): me90tg (d6256d0e8) changed every search filter option to 'Name (CODE)'. Where the list was already shown code first and is ordered by its code (activity categories, legal forms, regions, sectors), the code is how people scan the list, so it belongs first. Data source (name only before) and Country (already 'Name (ISO)') keep the new form.

## Principle
An option label leads with what the list is ordered by. The current-name lookup from me90tg stays; only the label order changes. One helper decides the form per filter, no per-filter string building.

## Details
app/src/app/search/filters/filter-options.ts filterOptionLabel; callers in activity-category/, legal-form/, region/, sector/ filters; test app/src/app/search/__tests__/filter-option-labels.test.tsx. Before d6256d0e8: activity category and legal form , region and sector  .

## Depends on

## Acceptance
- [x] On /search, activity category, legal form, region and sector options read 'CODE Name' in code order; data source and country read 'Name (CODE)'
- [x] filter-option-labels test asserts both forms; pnpm run tsc, lint, test pass; screenshots in Chromium and Firefox

## Notes


check 1: e763ca8de, /search on test DB, both browsers: '01 Jordbruk og tjenester…', 'AS Aksjeselskap', '03 Oslo', '1110 Statens forretningsdrift'; Country 'Norway (NO)'. Data source hidden there (no data_source_used rows), its 'Name (CODE)' asserted in the unit test. /Users/jhf/ssb/statbus_d/tmp/bqqcqd-{before,after}-{chromium,firefox}-*.png
check 2: filter-option-labels.test.tsx asserts CODE Name for legal form/sector/region/activity and Name (CODE) for data source/country; tsc 0 errors, lint ok, test 770/770; screenshots as check 1
landed e763ca8 on master 2026-12-03: app: search filters ordered by code read 'CODE Name' again (bqqcqd)
## History
- 2026-12-03T09:09 todo -> doing/active (take)
- 2026-12-03T09:14 doing/active -> done (done); was doing_since: 2026-12-03T09:09
