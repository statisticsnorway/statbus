---
id: n3qshe
title: "Hierarchical identifier types validate values by allowed prefixes (delivery 3)"
state: todo
type: feature
priority: ""
assignee: []
labels: []
group: ""
rank: "zzzzzzzzzzzk"
created: 2026-12-02
updated: 2026-12-02
---

## Goal
A hierarchical identifier value's top levels must match an entry in its type's list of allowed prefixes, when the type has one.

## Purpose
Owner 2026-12-02: keep rubbish out of hierarchical identifiers (e.g. region.district.seq) with a value table, not a tree of regular expressions. Delivery 3 of identifier validation.

## Principle
Under discussion with the owner. Proposal: the type states how many top levels its list covers; the list is a plain table, one column per covered level, edited on the admin page or uploaded/downloaded as CSV with the import's column names; a value is allowed when its covered levels equal an entry (indexed equality lookup); the error lands in the first level column without a match; levels below stay free (checked by the full-value expression or function). Open: one fixed depth per type, or branches of different depth.

## Details
Storage today: external_ident_type.labels ltree (surveyor_ident = region.district.seq); values in external_ident.idents ltree (NORTH.KAMPALA.001); import columns surveyor_ident_region/_district/_seq; existing errors per level (missing component, invalid characters) and duplicate path (test 342). Example list covering 2 levels: NORTH KAMPALA, NORTH GULU, EAST JINJA. NORTH.KAMPALA.001 ok; WEST.MBARARA.001 error in region; EAST.KAMPALA.001 error in district.

## Depends on

- mfsh20
## Acceptance
- [ ] SQL test: with a prefix list, values matching, failing at the first level and failing at a lower level give the expected per-level errors; red before
- [ ] The admin page edits the list as a table and round-trips it as CSV; checked in Chromium and Firefox

## Notes
