---
id: bqqcqd
title: "Search filters keep the code first where the list is ordered by code"
state: "doing"
type: feature
priority: ""
assignee: ["ident-editor"]
labels: []
group: ""
rank: "zzzzzzzzzzzx"
created: 2026-12-03
updated: 2026-12-03
doing_since: "2026-12-03T09:09"
stage: "active"
model: "claude-opus-5-5"
branch: "master"
worktree: "/Users/jhf/ssb/statbus"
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
- [ ] On /search, activity category, legal form, region and sector options read 'CODE Name' in code order; data source and country read 'Name (CODE)'
- [ ] filter-option-labels test asserts both forms; pnpm run tsc, lint, test pass; screenshots in Chromium and Firefox

## Notes


## History
- 2026-12-03T09:09 todo -> doing/active (take)
