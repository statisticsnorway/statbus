---
id: kfmrs6
title: "Country and region boundaries in PostGIS give a location its country"
state: todo
type: feature
priority: ""
assignee: []
labels: []
group: ""
rank: "zzzzzzzzzzz5"
created: 2026-12-01
updated: 2026-12-01
---

## Goal
An import derives a location's country and region from its point, using country and region boundaries stored in PostGIS.

## Purpose
A file of coordinates for units without a location fails today (dbmsxy rule: coordinates need a country from the region, the country code or an existing location). With boundaries, the point itself says which country and region it lies in, so such a file imports, and maps and quality checks can test that a unit's point lies in its region.

## Principle
The point decides only through stored boundaries: a point inside exactly one country boundary gives that country (and inside one region boundary, that region); a point inside none or on an ambiguous edge stays a row error naming the columns to add. Never a silent default to the installation's country. Explicit region or country columns win over the derived ones; a conflict between them and the point is a warning, not a silent override.

## Details
Not in the dbmsxy pass (owner 2026-12-01 12:42). Today: no PostGIS in the postgres image (only cube and earthdistance available); public.country and public.region hold a centre point only; MapLibre draws borders from tiles client-side. Needed: (1) PostGIS in the postgres image, released through install/upgrade on every slot (doc/install-upgrade-testing.md); (2) public.country_boundary (country_id, geom) from a public-domain source such as Natural Earth 1:10m (coastal precision is a known limit, e.g. the Norwegian coast and islands); (3) region boundaries per installation (Norway: kommune/fylke polygons from Kartverket), versioned with region_version; (4) import.analyse_location derives country and region from the point when the file gives neither and the unit has no location; (5) tests for inside, outside, sea, border, and conflict with given codes. Relates to dbmsxy (rule 2, owner 2026-12-01 12:32), r39dqb (Norway coordinates), the region kind task.

## Depends on

## Acceptance
- [ ] PostGIS is in the postgres image and an upgraded slot runs it (observed on a real guest)
- [ ] A SQL test: a coordinates-only row for a unit without a location takes the country and region whose boundaries contain the point; a point at sea or outside every boundary is a row error naming physical_region_code or physical_country_iso_2
- [ ] A SQL test: a row whose given region or country disagrees with its point imports with the given codes and a warning naming the disagreement

## Notes
