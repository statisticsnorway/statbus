---
id: 74hgkb
title: "Drilldown function takes several legal forms, statuses and countries, as Search"
state: "dropped"
type: feature
priority: ""
assignee: []
labels: []
group: ""
rank: "zzzzzzzzzztd"
created: 2026-11-28
updated: 2026-11-28
dropped_reason: "Owner 2026-11-28 21:24: not this round. Reports pages link to Reports Map and back with one value per filter, and every page links to Search, the advanced page; Search gets no link to the Map for now, so nothing sends several values. If a subset from Search is wanted later, it is designed then, a different way."
dropped_at: "2026-11-28T22:24"
---

## Goal
statistical_unit_facet_drilldown takes lists for legal form, status and country, so Reports Map and Search filter the same units.

## Purpose
Search filters by several legal forms, statuses or countries; the drilldown function takes one of each, so a link from Search to Reports Map loses all but the first (owner 2026-11-28 21:22: same filters here and there, with fidelity, rather than a made-up rule).

## Principle
A hard cut: status_id, legal_form_id and country_id become status_ids, legal_form_ids and country_ids (integer[]), NULL meaning no filter, as today. Same answer for one value as the current function gives. No slower: measure before and after. One canonical sum, jsonb_stats_merge_agg, unchanged. Grants, SECURITY DEFINER and search_path kept.

## Details
Current signature (after 4mbvvw): statistical_unit_facet_drilldown(unit_type, region_path, activity_category_path, sector_path, status_id integer, legal_form_id integer, country_id integer, valid_on date, facets text[]). New: the three ids as arrays, matched with = ANY. Callers: the Drilldown app passes none of the three (unaffected); Reports Map (ppvxg2, uncommitted) will pass lists; tests 008, 106, 353, 423, 425 call the function; app/src/lib/database.types.ts is regenerated with ./sb types generate. The migration replaces the function and its comment; doc/db regenerated.

## Depends on

## Acceptance
- [ ] A SQL test asserts: no lists equals today's call; a one-element list equals the old single-id call for each of the three; a two-element list equals the merge of the two single calls' units (count and sums); 008, 106, 353, 423, 425 pass
- [ ] Timing on the test slot (read-only prototype or after install), Norway top, enterprise, facets {region}: no filter, one legal form, two legal forms, two statuses; each no slower than today's single-id call, numbers noted here
- [ ] CI green on the pushed SHA, database types regenerated

## Notes


## History
- 2026-11-28T22:24 todo -> dropped (drop)
