---
id: 5necw2
title: "Region kinds: regular, auxiliary, and missing (stored as no region)"
state: "done"
type: feature
priority: ""
assignee: ["hibiscus"]
labels: []
rank: "00000000000q"
created: 2026-11-23
updated: 2026-11-23
model: "claude-opus-5-5"
branch: "master"
worktree: "/Users/jhf/ssb/statbus_test"
done_at: "2026-12-17T17:23"
---

## Goal
Each region code says what it is to a unit: regular, auxiliary (outside any region), or missing (stored as no region).

## Purpose
Official lists hold codes outside any region (Norway 21-28) and a code for no region (99 Uoppgitt). Stored as a region, 99 hides units from Units Missing Region and from a search for no region; stored as no region, every reader sees one meaning.

## Principle
The region file says each code's kind; nothing is hard-coded per country. A unit with no region is region IS NULL everywhere; no reader has a rule for missing codes.

## Details
Owner 2026-12-17: names regular, auxiliary, missing; import maps missing to no region; display 'No region' with a note naming the missing codes; Regions page explains the kinds; Excel download has a kind dropdown; hibiscus sets Norway's kinds and checks them with the owner code by code. Migration 20261217164611 renames the 5necw2 enum (cf3331525, place/no_place/unknown).

## Depends on
- 5yxn4w
## Acceptance
- [x] The region upload accepts a kind per region and stores it; a SQL test asserts place, no_place and unknown rows
- [x] /regions shows 'No place' for a no_place region and offers Place on map only for a place without a centre; a Playwright test asserts both
- [x] A unit on an unknown region counts in Units Missing Region and in the Regions map's units without a region; a test asserts the count
- [x] The region upload stores regular, auxiliary and missing and refuses another word (SQL 469.1-469.4)
- [x] The import stores a missing code as no region in the domestic country with the missing-region warning; an auxiliary code is the unit's region; Empty keeps keeps the stored region, Empty clears clears it (SQL 469.5-469.8, red with the old analyse_location)
- [x] No location names a region of kind missing, and a region in use can't become missing (SQL 469.9-469.10)
- [x] /regions shows each region's kind and explains the three kinds, naming the codes of kind missing (Playwright)
- [x] A unit with no region shows 'No region' with a note naming the codes stored as no region, and the edit form's region list leaves those codes out (Playwright)
- [x] The Excel regions download offers the three kinds as a dropdown in the kind column (jest)
- [x] Norway's region list sets the kinds, confirmed with the owner code by code

## Questions
- 2026-11-27T14:47 question 1 by hibiscus to jhf:
  The United Nations country (UN, a demo installation's country) has its centre at 0,0 in dbseed/country/country_centres.csv, which puts it in the Gulf of Guinea on the world map. Should it have no centre, so it is listed as not on the map, as a region that is no place would be?
  answered 2026-11-27T15:37 by jhf:
    Why don't we put it at the UN headquarters?

## Notes


2026-11-27 14:37 (hibiscus) Owner's answer to the UN centre question (relayed by rabbit): put the United Nations at UN Headquarters in New York (about 40.7489, -73.9680), not at 0,0 and not without a centre. Hibiscus does it: dbseed/country/country_centres.csv plus a forward migration for installed data, test 408 updated.


2026-11-27 16:18 (hibiscus) UN centre done as the owner answered: e52d18107 puts UN at 40.7489, -73.9680 (seed file + forward migration 20261127161436, data only). Test 408 red (0,0, tmp/5necw2-408-red.log) then green (tmp/5necw2-408-green.log); migrate down gives 0,0, up gives HQ. The task's region-kind work (checks 1-3) is unchanged and still open.
landed e52d181 on master 2026-11-27: db: the United Nations country sits at UN Headquarters (5necw2)
landed 866d8e3 on master 2026-11-27: test 109, 111: the UN country's centre is UN Headquarters in these outputs too…
shipped in v2026.11.7 (e52d181)
2026-11-28 23:04: lint says shipped-not-done because v2026.11.7 contains e52d181. That commit was only the UN centre side job noted above; checks 1-3 (region kind in the upload, /regions 'No place', unknown counts as missing region) are this task's work and are not started.
Branch review/5necw2-region-kinds at 2bcd44ba8 (not master). public.region_kind + region.kind default place; region_upload takes optional kind; timeline_{legal_unit,establishment}_def_for give a location on an unknown region no physical region, so missing_region (quality_check_ids 1), the card and the map count it; log_region_change re-derives on a kind change. /regions: 'No place' / 'Not stated', Place on map only for a place without a centre. Red/green: tmp/test-5necw2-sql-{red,green}.log, tmp/test-5necw2-jest-{red,green}.log, tmp/test-5necw2-e2e-{red,green}.log (red against the old app container). Fast suite 147/147 green (tmp/test-5necw2-fast.log); region 4xx tests green except 404/406, which fail identically at master (filed facjtn). Live slot c: tmp/5necw2-regions-with-kind.csv via the upload page, missing_region 0 -> 1, screenshots tmp/5necw2-*.png. CI on branch: app build & lint success. Map's without-a-region number shows '…' because its HEAD asks for quality_finding (400), pre-existing, filed 0jx3vj.
check 1: test/sql/433 (green tmp/test-5necw2-sql-green.log, red before): a file without kind stores place; place, no_place, unknown stored from a kind column; empty keeps; 'sea' refused. Live upload on slot c stored 8 no_place, 9 unknown.
check 2: app/tests/e2e/regions-kind.spec.ts: 82 shows 'No place' and no buttons, 83 'Not stated', 81 (place, no centre) has Place on map; red against old app (tmp/test-5necw2-e2e-red.log), green tmp/test-5necw2-e2e-green.log; screenshot tmp/5necw2-regions-no-place.png
Check 3 left unticked: Units Missing Region holds (433.5/433.6 assert quality_check_ids 1 and quality_check_count +1; live dashboard card 1, tmp/5necw2-dashboard-missing-region.png), and the map's facets hold the unit with no region, but the map row's number shows '…' since its count request is refused (400, 0jx3vj, pre-existing on master). Tick after 0jx3vj.
2026-11-29 00:52 hibiscus verified frog's branch review/5necw2-region-kinds at 2bcd44ba8 (not master): migration 20261128233900 adds enum region_kind with COMMENT, region.kind default place, region_upload kind column (empty keeps stored, unknown word refused), timeline_*_def_for join the region only when kind <> unknown so the missing_region check counts such units, log_region_change re-derives on kind change. Read the up migration myself. Branch CI 'app build & lint' completed/success; fast suite 150 ok / 0 not ok in statbus_c/tmp/test-5necw2-fast.log. Before merge: rebase on master (a 20261128225443 migration and database.types.ts moved since). For the owner: a unit on an unknown region has no physical region, so a region search won't find it by 99 Uoppgitt; confirm that's wanted. Follow-ups filed by frog: 0jx3vj (map's 'without a region' count 400s on master), facjtn (tests 404, 406 fail at master).
2026-11-29 01:04: master 6606d8625 (rabbit) adds test/sql/433_* and migration 20261129003626. The branch's test 433_region_kind_place_no_place_unknown must be renumbered after master's highest on rebase, and its migration 20261128233900 sorts before master's newer ones, so give it a new timestamp after 20261129003626 when rebasing (released migrations are immutable, but this one is unreleased).
hibiscus 2026-12-16 (owner's go, item 6): rebased review/5necw2-region-kinds onto master as cf3331525. Master had changed timeline_legal_unit_def_for, timeline_establishment_def_for and log_region_change since the branch, so the migration was rebuilt from master's \sf with only the kind lines as 20261216165558; test renumbered 433 -> 468. SQL 468 red without the migration (column kind does not exist, tmp/test-5necw2-468-red.log), green with it; touched tests 002 016 100 107 109 110 111 115 416 303 re-run, outputs differ only by kind (reviewed); down then up verified locally. Jest upload-regions 7/7, tsc clean, lint no errors. New Playwright spec regions-kind-unknown-counts-missing: makes a region with legal units unknown via region_upload, missing_region count rises, the dashboard card and the map's 'Units in <country> without a region' row show the new count, then puts it back; passes in Chromium and Firefox on slot a with demo data. regions-kind.spec passes in both browsers too.
check 3: SQL 468.5/468.6 assert missing_region lists the unit and quality_check_count rises; e2e regions-kind-unknown-counts-missing shows the card and the map row with the same count in Chromium and Firefox (slot a, cf3331525).
landed cf33315 on master 2026-12-16: db, app: regions say whether they are a place, no place or unknown (5necw2)
hibiscus 2026-12-16: master CI on cf3331525 all green (Fast Tests 49859525421 success, Go Test, Images, app build, Harness Selftest). Open point for the owner, unchanged by this landing: a unit on an unknown region has no physical region, so a region search does not find it under 99 Uoppgitt.
hibiscus 2026-12-17: reopened at the owner's word: closed too early, details still to discuss with him (what 'unknown' means at import and in search, display of the stored code, and the related questions he raises). Code on master cf3331525 is unchanged.
Owner 2026-12-17 (discussion): (1) kinds renamed regular / auxiliary / missing (was place / no_place / unknown); auxiliary = real codes outside any region (Norway 21-28: continental shelf, sea areas, air space, abroad), missing = marker for no region (Norway 99, 99.99 Uoppgitt). (2) Import maps a region of kind missing to region IS NULL, so search, map and quality checks need no special case; drop the unknown handling in timeline_*_def_for. (3) Display: a unit with no region shows 'No region' with a note naming the region codes of kind missing. (4) Hibiscus sets Norway's kinds; other countries set their own; the Regions page explains the kinds and the downloaded Excel region file has a kind column with a dropdown. (5) Migration renames the kinds; no stored unit uses 99 today.
SQL: migration 20261217164611 (rename to regular/auxiliary/missing; import.analyse_location stores a missing code as no region with the domestic country and the missing-region warning, not an unknown-code warning; timeline_*_def_for and log_region_change drop the kind rule; triggers location_region_is_not_missing and region_missing_is_unused). Test 469: red before the migration (statbus_a tmp/5necw2/469-red-before-migration.out: kind 'regular' refused); green after; mutation with the old analyse_location fails 469.5-469.8 (tmp/5necw2/469-mutation-old-analyse.out: the batch is refused by the location trigger). Redo (down+up) ran on slot a's dev DB.
c-worker's session has ended; hibiscus takes the reopened redesign.
check 4: SQL 469.1-469.4 (landed 0b752dca9): no kind column stores regular; regular/auxiliary/missing stored; empty keeps; 'place' refused 'not one of regular, auxiliary, missing'. Red before the migration (statbus_a tmp/5necw2/469-red-before-migration.out).
check 5: SQL 469.5-469.8: 99 and 9999 rows store no region, country NO, warning {physical_region_code_raw: null}; 2399 stored as region; XX keeps its unknown-code warning; Empty keeps keeps 0301, Empty clears clears it with country NO. Mutation with the old analyse_location fails these (tmp/5necw2/469-mutation-old-analyse.out). Playwright regions-kind-missing-is-no-region asserts the same through the import page.
check 6: SQL 469.9 (UPDATE to region 99 refused by admin.location_region_is_not_missing) and 469.10 (2399 in use can't become missing; unused 91 can).
check 7: Playwright regions-kind.spec passes on slot a (tmp/5necw2/e2e-1.log): Kind column Regular/Auxiliary/Missing, explanation names '83 (Kindcheck5necw2 not given)', coordinates 'Outside any region' / 'Stored as no region'. Screenshot tmp/5necw2/shots/02-regions-page.png.
check 8: Playwright regions-kind-missing-is-no-region passes on slot a (tmp/5necw2/e2e-2.log): unit page Region 'No region' with note naming 84; edit list has 'No region' and no 84; search Region filter Missing names 84. Screenshots 05, 06, 09, 10 in statbus_a tmp/5necw2/shots/.
check 9: Jest regions-excel.test (red: module missing, tmp/5necw2/jest-excel-red.log; green after): kind column F2..F(rows+1000) list 'regular,auxiliary,missing', other columns none. The real download from slot a (tmp/5necw2/regions.xlsx) read back with exceljs carries the list on F2.
Checks 1-3 are the superseded first design (place/no_place/unknown, cf3331525); checks 4-10 are the owner's 2026-12-17 design, landed 0b752dca9. Check 10 waits for the owner to confirm Norway's kinds code by code.
master CI on 0b752dca9 all success: Fast Tests, Go Test, app build & lint, Images, Harness Selftest. Visual inspection guide for the owner: statbus_a tmp/5necw2/README-for-owner.md (URLs on https://a.statbus.org:3041, screenshots in tmp/5necw2/shots/, Excel file tmp/5necw2/regions-5necw2.xlsx). Open: check 10, the owner confirms Norway's kinds code by code.
dc9e94095: the Excel download marks its cells numberStoredAsText (ignoredErrors), so Excel and GridCraft stop flagging codes such as 11.06; jest red then green; owner asked 2026-12-17 21:04.
landed 0b752dc on master 2026-12-17: db, app: region kinds are regular, auxiliary and missing; a missing code is…
911367114: regions Excel ignoredErrors now also carries twoDigitTextYear (Excel flagged 11.19 as a text date with a two-digit year; owner's own Ignore+save showed the attribute). Owner confirmed in Excel on regions-5necw2-v3.xlsx: no warnings. GridCraft still flags Number Stored as Text and offers no Ignore; owner: leave it, Excel is what people use.
SSB check (KLASS API, 2024-06-01): county list 104 = 03..56 plus 99 Uoppgitt; codes 21 Svalbard, 22 Jan Mayen, 23 Kontinentalsokkelen, 24 Luftrommet, 25 Utlandet, 26 Havområder, 27 Norske biland, 28 Ekstrafylke are in KLASS 4 'Standard for regionale spesialkoder', not in the county list. So 21-28 auxiliary and 99/99.99 missing match SSB. Awaiting owner's confirmation for check 10.
landed dc9e940 on master 2026-12-17: app: the regions Excel download tells Excel its code cells are text on purpose…
check 10: Owner 2026-12-17: kinds follow whether a code can go on a map. SSB KLASS 104 (counties) + KLASS 4 (regional special codes) checked. da1ec44ae: 21 Svalbard and 22 Jan Mayen with sub-areas regular (25 codes); 23-28 with sub-codes auxiliary (18); 99, 99.99 missing. Loaded on slot a: regular 397, auxiliary 18, missing 2. Tests 003, 469 pass.
check 10: Owner 2026-12-17: kinds follow whether a code can go on a map. SSB KLASS 104 (counties) + KLASS 4 (regional special codes) checked. da1ec44ae: 21 Svalbard and 22 Jan Mayen with sub-areas regular (25 codes); 23-28 with sub-codes auxiliary (18); 99, 99.99 missing. Loaded on slot a: regular 397, auxiliary 18, missing 2. Tests 003, 469 pass.
check 10: Owner 2026-12-17: kinds follow whether a code can go on a map. SSB KLASS 104 (counties) + KLASS 4 (regional special codes) checked. da1ec44ae: 21 Svalbard and 22 Jan Mayen with sub-areas regular (25 codes); 23-28 with sub-codes auxiliary (18); 99, 99.99 missing. Loaded on slot a: regular 397, auxiliary 18, missing 2. Tests 003, 469 pass.
check 10: Owner 2026-12-17: kinds follow whether a code can go on a map. SSB KLASS 104 (counties) + KLASS 4 (regional special codes) checked. da1ec44ae: 21 Svalbard and 22 Jan Mayen with sub-areas regular (25 codes); 23-28 with sub-codes auxiliary (18); 99, 99.99 missing. Loaded on slot a: regular 397, auxiliary 18, missing 2. Tests 003, 469 pass.
Owner 2026-12-17: Upload regions is simple (path, name) until Advanced adds kind and coordinates; f927e5b3c (switch, regions_advanced_demo.csv, region examples' Excel via regionsExcelBlob; upload-regions-advanced.spec red before, green after). 36fbffdfc map wording on /regions ('No place on the map'). Screenshots 12-18 in statbus_a/tmp/5necw2/shots, guide README-tour2.md. Owner approved shots 01-11.
c50233f96 download columns path,name,kind,coords (matches the advanced example; regions-download-columns.spec red then green). 4b6933d6a Excel columns as wide as their longest cell (jest red then green). Owner's Excel screenshots of v6 and the advanced example: same column order, names whole, no text warnings.
Owner's Excel screenshots 2026-12-17 on regions-5necw2-v6.xlsx: C2 shows the prompt 'Kind: regular: a place on the map. auxiliary: a real code that is no place on the map (shelf, sea, abroad). missing: the code for an unknown region, stored as no region.'; the dropdown offers regular, auxiliary, missing; column A has no warnings; names show whole.
landed da1ec44 on master 2026-12-17: samples: Norway's Svalbard and Jan Mayen codes are regular regions (5necw2)
landed f927e5b on master 2026-12-17: app: Upload regions is simple until Advanced adds the kind and coordinates…
landed 36fbffd on master 2026-12-17: app: the Regions page words the kinds as on the map (5necw2)
landed c50233f on master 2026-12-17: app: the regions download lists path, name, kind, then the coordinates (5necw2)
landed 4b6933d on master 2026-12-17: app: regions Excel columns are as wide as their longest cell (5necw2)
470670e35 /regions Advanced switch (Kind, kinds explanation, coordinates only when on; starts on with a centre or non-regular kind) and 'Place on map' in words. Owner approved screenshots round 3 (shots-3) 2026-12-17. CI master 470670e35: app build & lint, Images, Go Test success; Fast Tests success through 4b6933d6a.
landed 470670e on master 2026-12-17: app: /regions is simple until Advanced shows the kind and coordinates; Place on…
Reflection (open, 2026-12-17, hibiscus): nothing: the owner's screenshot reviews drove the changes; one gap was mine, screenshots taken mid-animation, fixed by waiting for the switch to settle and using a fresh folder per round
Browser Specs 50548044281 (abf7064aa) failed regions-download-columns: CSV item 'outside of the viewport' 224 times while the open menu locked scrolling; the page was at its top with Download below the fold. Spec now waits for network idle and the results line before opening the menu (5f3577202). Open question for a real user: a menu opened during a layout change can end up off screen with scrolling locked.
Green after the spec fix: master 5f3577202 Browser Specs 50551469348 and PG Tests 50551469401 passed.
landed 5f35772 on master 2026-12-19: test(e2e): the regions download spec opens the menu once the page has settled…
## History
- 2026-11-27T14:47 todo -> todo/design (ask)
- 2026-11-27T15:37 answered design, by jhf, for hibiscus (todo/design -> todo/ready):
  > The United Nations country (UN, a demo installation's country) has its centre at 0,0 in dbseed/country/country_centres.csv, which puts it in the Gulf of Guinea on the world map. Should it have no centre, so it is listed as not on the map, as a region that is no place would be?
  Why don't we put it at the UN headquarters?
- 2026-11-27T15:37 answer 1 delivered to rabbit (session_rabbit_1788255452439_e2c96135756f0328)
- 2026-11-27T15:37 answer 1 acknowledged by rabbit
- 2026-11-27T17:18 hibiscus read the answer: hug task note 5necw2 "2026-11-27 16:18 (hibiscus) UN centre done as the owner answered: e52d18107 puts UN at 40.7489, -73.9680 (seed file + f…"
- 2026-11-27T17:18 outcome 1 delivered to rabbit (session_rabbit_1788255452439_e2c96135756f0328)
- 2026-11-27T17:18 outcome 1 acknowledged by rabbit
- 2026-11-29T00:32 todo/ready -> doing/active (take)
- 2026-12-16T17:49 doing/active -> done (done); was doing_since: 2026-11-29T00:32
- 2026-12-17T11:25 done -> todo/ready (reopen); was done_at: 2026-12-16T17:49
- 2026-12-17T17:23 todo/ready -> doing/active (take)
- 2026-12-17T17:23 doing/active -> done (done); was doing_since: 2026-12-17T17:23
