---
id: b37cvz
title: "A unit's page shows each identifier's code"
state: "done"
type: feature
priority: ""
assignee: ["kikazaru"]
labels: []
group: ""
rank: "zzzzzzzzzzz8"
created: 2026-12-03
updated: 2026-12-03
model: "claude-opus-5-5"
branch: "shipped-lock"
worktree: "/Users/jhf/ssb/statbus_f"
done_at: "2026-12-03T11:33"
---

## Goal
A unit's Identification tab shows each identifier's code beside its label, as the search Identifiers filter does.

## Purpose
Owner review on no.statbus.org (2026-12-03): /legal-units/314286 shows 'TAX IDENTIFIER' without the code a file needs, unlike the search filter.

## Principle
One presentation of an identifier's label and code across the app, reused, not reformatted. Code shown muted after the label. Every unit type's page.

## Details
Unit page: legal-units/[id] Identification (also establishments, enterprises, power groups). Reference rendering: the search Identifiers filter ('Tax Identifier tax_ident').

## Depends on

## Acceptance
- [x] Legal unit, establishment and enterprise pages show 'Tax Identifier tax_ident' style labels for every identifier, in Chromium and Firefox (screenshots)

## Notes


check 1: f09c1d9ea: IdentTypeName (moved to components/) labels identifiers on legal unit, establishment and enterprise Identification tabs: 'Tax Identifier tax_ident', 'Statistical Identifier stat_ident' read in Chromium and Firefox (/Users/jhf/ssb/statbus_f/tmp/shots-ident/{chromium,firefox}/{legal-unit,establishment,enterprise}.png); tsc clean, jest 772 green
landed f09c1d9 on master 2026-12-03: app: a unit's identifier labels show the code as the search filter does (b37cvz)
Power groups: app/power-groups/[id]/page.tsx shows no identifier fields at all, so there is no label to change there; every page that shows unit identifiers (legal unit, establishment, enterprise) now uses IdentTypeName. Hierarchical identifier fields use it too (editable-hierarchical-field), not seen in a browser because slot f has no hierarchical type enabled.
## History
- 2026-12-03T11:27 todo -> doing/active (take)
- 2026-12-03T11:33 doing/active -> doing/review (review: kikazaru ticked the last own check)
- 2026-12-03T11:33 review 1 delivered to rabbit (session_rabbit_1796250486666_5ba25b05d7745b45)
- 2026-12-03T11:33 doing/review -> done (done); was doing_since: 2026-12-03T11:27; review_by: rabbit; review_since: 2026-12-03T11:33
