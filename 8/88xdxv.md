---
id: 88xdxv
title: "Import identifier conflict errors say which units and wrap"
state: "done"
type: feature
priority: ""
assignee: ["ident-editor"]
labels: []
group: ""
rank: "zzzzzzzzzzzv"
created: 2026-12-03
updated: 2026-12-03
model: "claude-opus-5-5"
branch: "master"
worktree: "/Users/jhf/ssb/statbus"
done_at: "2026-12-03T11:17"
---

## Goal
Identifier conflict errors name each identifier's value and the legal unit it found, and long import errors wrap on the data page.

## Purpose
Owner, urgent: a row whose identifiers point at two legal units gets the same bare message on each identifier, so nobody can see which value belongs to which unit. The other error is clear but runs off screen as one line.

## Principle
Reproduce first, red then green. An error names the facts needed to act: per identifier, its value and the unit (name, id) it resolves to. Set-based SQL. Error text wraps; jsonb values may show monospace. Same for Establishments and the link step.

## Details
Messages: import_analyse_external_idents (doc/db/function/import_analyse_external_idents(integer, integer, text).md ~895-923, last changed in migration 20261202212929) and import_analyse_link_establishment_to_legal_unit (~208). Owner's case: hcp_ident 100000027, ice_ident 002083123000062, tax_ident 25274263, cnss_ident 1e+06 (Excel turned 1000000 into 1e+06); one row matched two legal units, another matched one unit but changed cnss_ident ('Input {...} matches existing unit {...} but attempts to change cnss_ident from 1000000 to 1e+06'). Data page error cell: app/src/app/import/jobs/[jobSlug]/data.

## Depends on

## Acceptance
- [x] A SQL test with a row whose identifiers resolve to two legal units shows the bare message before the fix and, after, each identifier's value with the legal unit (name, id) it resolves to
- [x] On the job data page both errors wrap within the cell at 1366 px with no horizontal overflow, in Chromium and Firefox (screenshots)

## Notes


check 1: 109c54dca: test/sql/462 red before migration (/Users/jhf/ssb/statbus_d/tmp/88xdxv/462-red.out: 'Provided identifiers resolve to different Legal Units' / '... Establishments' / '... Legal Units.' bare, and tax_ident got a misleading 'matches existing unit' message) and green after (/Users/jhf/ssb/statbus_d/tmp/88xdxv/462-green.out: 'Identifiers point at different legal units: tax_ident 462000001 is legal unit ALFA AS (id ✓); stat_ident S-BETA is legal unit BETA AS (id ✓)', same for establishments and the link). ./dev.sh test fast: only 300 changed, the intended text; accepted. doc/db regenerated.
check 2: Data page at 1366 in Chromium and Firefox: expanded error ended at x=1470 (off screen) before, 823 after, page scrollWidth 1366, for the conflict, the identifier change (1e+06) and link errors. /Users/jhf/ssb/statbus_d/tmp/88xdxv/88xdxv-{before,after}-{chromium,firefox}-*.png; tsc/lint/test 770 pass
landed 109c54d on master 2026-12-03: import: identifier conflicts name each identifier's unit; errors wrap on the…
## History
- 2026-12-03T11:03 todo -> doing/active (take)
- 2026-12-03T11:17 doing/active -> done (done); was doing_since: 2026-12-03T11:03
