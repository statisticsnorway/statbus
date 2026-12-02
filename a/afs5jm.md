---
id: afs5jm
title: "Search Download can give only a chosen subset of columns"
state: "done"
type: feature
priority: "medium"
assignee: ["rabbit"]
labels: []
group: ""
rank: "00000000000n"
created: 2026-11-23
updated: 2026-11-23
model: "claude-opus-5-5"
branch: "review/upload-page"
worktree: "/Users/jhf/ssb/statbus"
done_at: "2026-11-30T06:56"
done_release: "v2026.12.0"
---

## Goal
From /search a user downloads either every column, as today, or only a chosen subset of columns, in CSV or Excel.

## Purpose
Owner 2026-11-22: a user often wants a file with only some columns; today every download has all columns in a fixed order, whatever the table shows.

## Principle
The full download stays the default; a subset keeps the export's column order and the same rows as the full download of the same filter.

## Details
Decided with jhf (2026-11-23 design B; 2026-11-29 23:21 presets and behaviour). The Download menu on /search: All columns first (today's file, the default); then presets that download at once in CSV or Excel: Identification (identifiers, name, unit_type, valid_from, valid_to), Address (Identification + physical and postal address, region, country), Contact (Identification + web, e-mail, phones), Classification (Identification + activity codes and names, sector, legal form, status, size), Statistics (Identification + every statistical variable); then Customize columns…, a dialog of column groups (Identifiers; Dates and name; Activity; Sector and legal form; Physical address; Coordinates; Postal address; Contact; Status and size; Statistics) with All and None, starting from the last choice, remembered in this browser's local storage. Identifiers and name stay ticked unless unticked on purpose. The request carries columns=...; exportColumns keeps its one ordered list and filters it to the names asked for, refusing an unknown name, so order and rows are those of the full download. Code: app/src/app/search/export (export-sql.ts exportColumns, export-copy-stream.ts CSV, xlsx-stream.ts Excel). Sketch attached: afs5jm-sketch.md.

## Depends on

## Acceptance
- [x] [Owner] Agrees the presets and what choosing one does, after the sketch (attached afs5jm-sketch.md; owner chose (B), a Customize columns dialog with presets, on 2026-11-23); the answer is recorded on question 1. Agreed: a local prototype on a review branch shows the presets and dialog in Firefox before anything goes to master. Changed: the sketch is revised and shown again first
- [x] For each agreed preset and for a custom choice, a CSV and an Excel download contain exactly those columns in export order and the same rows as the full download of the same filter; a test asserts header and row count for both formats
- [x] The full download is unchanged; the existing export tests pass
- [x] A preset in the Download menu downloads at once in the format picked (CSV or Excel), with no dialog; Customize columns… opens the dialog starting from the last choice; seen in Firefox on a review branch
- [x] [Owner] jhf reviews the menu and dialog on the test slot and gives the go to land; recorded in a task note; outcome: land on master, or revise as he says

## Questions
- 2026-11-29T01:25 question 1 by rabbit to jhf:
  Are the presets in tmp/afs5jm-sketch.md right (All, Identification, Address, Contact, Classification, Statistics), and should choosing a preset download at once or open the Customize dialog with its columns ticked?
  answered 2026-11-30T00:21 by hibiscus:
    jhf 2026-11-29 23:21: the five presets are right (Identification, Address, Contact, Classification, Statistics, each with the identifiers, plus All columns first as the default), and a preset downloads at once (then CSV or Excel); Customize columns… opens the dialog, starting from the last choice. (relayed by hibiscus)

## Notes

2026-11-23 (Rabbit) Checked the code: the download never follows the table (exportColumns always writes the same ~45 columns). Options are in check 1; Rabbit proposed (A).

2026-11-23 (Rabbit) The Download label is done: 8aaf0262b (xz3jej), on master, not yet released.

2026-11-23 owner: (B) a Customize columns dialog, made easy rather than ticking every column: presets such as All, a minimal subset, or Custom. How it works is to be discussed, likely with a local prototype first.

2026-11-29 00:26 rabbit, the design sketch for (B) is in tmp/afs5jm-sketch.md: presets in the Download menu, plus a Customize columns dialog with groups, a columns= request parameter, and exportColumns filtering its ordered list (so order and rows stay those of the full download). Nothing is built; it waits for the owner's corrections.


file:afs5jm-sketch.md (2279 bytes, sha256:3c7fe841) design sketch for (B): presets and a Customize columns dialog
check 1: jhf 23:21 agreed the sketch: presets as listed, a preset downloads at once; recorded on question 1
2026-11-29 23:22 rabbit, acting on jhf's answer to question 1 (relayed by hibiscus): the five presets are right (Identification, Address, Contact, Classification, Statistics, each with the identifiers), with All columns first as the default; a preset downloads at once (then CSV or Excel); 'Customize columns…' opens the dialog, starting from the last choice. The sketch (attached afs5jm-sketch.md) holds otherwise. Next step: a prototype on a review branch shown in Firefox (check 1's 'Agreed' path). Not started tonight: rabbit is on dbmsxy; the task is free for whoever takes it.
check 2: ca9b8d90e on review/afs5jm-download-columns: e2e search-download-columns downloads each of the five presets and a custom choice in CSV and Excel (the workbook written by the app's own createCsvToXlsxConverter) through the real /api/search/export. Header in export order, data rows equal to the full download of the same filter (legal units of region 46.29). Red on master's route (400 'Unsupported export filter or order column: columns', tmp/afs5jm-e2e-red.log), green on the change (tmp/afs5jm-e2e-green.log).
check 3: No columns= gives today's file: jest exportColumns order tests unchanged and green, 'gives every column without columns=' and e2e 'the full download is unchanged'; all jest 714/714 pass.
check 4: Tab 165 on review/afs5jm-download-columns: Download shows 114 rows, CSV and Excel (all columns), then Only some columns with Identification, Address, Contact, Classification, Statistics (each a CSV/Excel submenu) and Customize columns…. The dialog shows the ten groups with their columns, All/None, Download CSV/Excel. e2e search-download-menu: a preset downloads at once with no dialog and the file is saved; Customize starts from the last choice after a reload; All columns sends no columns=.
02:54 rabbit: built and checked (checks 2-4 ticked), waiting only on the owner's look (check 5). Tab 165 is on /search served from this branch. Meanwhile taking z06znz.
check 5: Owner 2026-11-30 05:12-05:19 in Firefox: asked for the row count line to open the column choice so the first menu stays simple, and for the menu to reopen after Customize closes; both done (c76823a39); owner: 'I approve, the interaction works, and the simplicity is preserved for the regular case.' Landed on master c76823a39 (fast-forward).
landed ca9b8d9 on master 2026-11-30: app: Search Download gives all columns, a preset, or Customize columns… (afs5jm…
landed c76823a on master 2026-11-30: app: the Download menu's row count line chooses the columns; CSV or Excel…
landed c4e2e4b on master 2026-11-30: test(e2e): search-download-menu imports Page from Playwright (afs5jm)
05:56 rabbit: on master as c76823a39 (owner-approved menu) plus c4e2e4b28 (e2e type fix: c76823a39's app build & lint and Images failed on TS2459 in search-download-menu.spec.ts). CI for c4e2e4b28 all green: Fast Tests @ exercised-sha=c4e2e4b28, app build & lint, Images, Go Test, Harness Selftest. Follow-up for the command palette filed as cb03d4.
Reflection (open, 2026-11-30, rabbit): AGENTS.md 'Frontend checks run from app/: pnpm run lint, ... pnpm run tsc' guided me well, but I piped tsc's output through a filter that hid the e2e spec errors, so c76823a39 failed in CI. The gap was mine, not the instruction's. Separately, I landed with a merge commit; the linear-master rule lives in memory, not in AGENTS.md's Git section, which would have caught it.
shipped in v2026.12.0 (ca9b8d9)
## History
- 2026-11-29T01:25 todo -> todo/design (ask)
- 2026-11-30T00:21 answered design, by hibiscus, for rabbit (todo/design -> todo/ready):
  > Are the presets in tmp/afs5jm-sketch.md right (All, Identification, Address, Contact, Classification, Statistics), and should choosing a preset download at once or open the Customize dialog with its columns ticked?
  jhf 2026-11-29 23:21: the five presets are right (Identification, Address, Contact, Classification, Statistics, each with the identifiers, plus All columns first as the default), and a preset downloads at once (then CSV or Excel); Customize columns… opens the dialog, starting from the last choice. (relayed by hibiscus)
- 2026-11-30T00:21 answer 1 delivered to rabbit (session_rabbit_1788255452439_e2c96135756f0328)
- 2026-11-30T00:22 answer 1 acknowledged by rabbit
- 2026-11-30T02:57 todo/ready -> doing/active (take)
- 2026-11-30T02:57 rabbit read the answer: hug task take afs5jm
- 2026-11-30T06:56 doing/active -> done (done); was doing_since: 2026-11-30T02:57
