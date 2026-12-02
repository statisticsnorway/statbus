---
id: bsxvn7
title: "An import without a data source column uses the job's data source"
state: "done"
type: bug
priority: "high"
assignee: ["rabbit"]
labels: []
group: ""
rank: "00000000000o"
created: 2026-11-22
updated: 2026-11-22
model: "claude-opus-5-5"
branch: "review/import-columns"
worktree: "/Users/jhf/ssb/statbus"
done_at: "2026-12-02T16:41"
---

## Goal
Each row of an import job gets a data source: the job's chosen one or the file's own column, by the owner's rule.

## Purpose
Norway (rune) job 13 (owner 2026-11-22; Erik, legal_unit_job_provided, 2026-11-13): the job's data source nlr is on none of its 5 rows nor on the 5 legal_unit rows it wrote (checked read-only 2026-11-23). Units imported without a data source cannot be traced to where their data came from.

## Principle
The fix is for later jobs: a failed or wrong job stays as it was, and the user clones it after the release to see the new behaviour.

## Details
Mechanism: the job stores its choice in import_job.default_data_source_code, but the six unit definitions map data_source_code_raw only from a file column, never from the job. admin.import_job_prepare already turns source_expression 'default' on data_source_code_raw into the job's default_data_source_code; no definition uses it for data source. Dates already work this way (valid_from_raw falls back to default_valid_from).

## Depends on

## Acceptance
- [x] [Owner] Decides two things: (a) is question 2, (b) is question 1. (a) Which wins per row when the file has a data source column and the job has one chosen: the file's value (the job's choice fills only empty cells) or the job's choice (the file column is ignored). (b) When the file gives no data source for an existing unit: the job's choice replaces the stored data source (every unit the job writes carries it), or the stored one stays (only new units and new versions carry the job's choice, as with any other column the file does not give)
- [x] A legal unit import whose file has no data source column, with a data source chosen for the job, stores that data source on every data row, and on the units check 1 (b) says; a SQL test asserts new and existing units
- [x] With a data source column in the file and a data source chosen for the job, each row stores the value check 1 (a) decided wins; a SQL test with one filled and one empty cell asserts both rows
- [x] On the Norway copy (or no.statbus.org after the release), a clone of job 13 with an enabled data source chosen (brreg; nlr is disabled there) stores it on its data rows, and on its legal units as check 1 (b) decided; the result is recorded here

## Questions
- 2026-11-29T01:35 question 1 by rabbit to jhf:
  When a file gives no data source, should the job's chosen data source also replace the data source stored on an existing unit, or only be given to new units and new versions? (Prototype: tmp/bsxvn7-prototype-brreg.log)
  answered 2026-12-01T22:53 by rabbit:
    Owner in chat 2026-12-01 22:53: (a). An empty or absent data source cell is filled from the job's choice, so the row has a data source and writes it like any other value, replacing the stored one for the row's period. Only rows of the job's data table that are processed take effect: units the file does not name, and rows in error or skipped, keep their stored data source.
- 2026-11-29T01:36 question 2 by rabbit to jhf:
  When the file has a data source column and a data source is also chosen for the job, which wins per row: the file's value (the job's choice fills only empty cells) or the job's choice (the file column is ignored)?
  answered 2026-12-01T22:37 by rabbit:
    Owner in chat 2026-12-01 22:37: (a) the file's value wins; the job's chosen data source fills only empty cells, as the job's dates fill an empty valid_from. So under Empty clears a data source is not cleared while the job has one chosen.

## Notes

2026-11-29 00:35 rabbit, prototype on the Norway copy, rolled back (tmp/bsxvn7-prototype-run*.sql, .log, journal 00:29).
(1) nlr is disabled on the Norway copy (data_source id 2, enabled false); the enabled ones are annet, brreg, mi, nav, skatt, spør. So the job's chosen nlr could never resolve there, whatever the mapping.
(2) With brreg as the job's data source, a patched import.analyse_data_source (row code = COALESCE(file cell, job default_data_source_code)) gives all 5 rows data_source_id brreg (unpatched: 0 of 5).
(3) The legal units still keep their stored data source (0 of 5): since dbmsxy (e9896588e), process_legal_unit writes data_source_id to an existing unit only when the file's data_source_code cell is filled (import.patch_source_column). Job 13's units exist already. So the fix also needs a rule for existing units: does the job's chosen data source replace an existing unit's stored one when the file gives none? This joins check 1's question.
Also found: public.import_job_clone fails on master since e9896588e (not released): the clone never states upload_columns. Fix in progress as its own commit (dbmsxy).


check 1: Owner answers 2026-12-01 22:37 and 22:53 (questions 2 and 1): (a) the file's value wins, the job's choice fills empty cells; (b) the filled value replaces the stored data source on the units the job's processed rows write, for the row's period.
check 2: Test 447 (447.2): a legal unit job whose file has no data source column, data source brreg chosen: both data rows get brreg; new unit 447000004 stored brreg from 2026-01-01, existing 447000001 keeps skatt to 2026-01-01 and brreg after. Red before migration 20261202015927 (tmp/r2/447-red.out: no data source on rows or units), green after.
check 3: Test 447 (447.3): file column and job choice brreg: the filled cell nav wins (row and unit nav from 2026-06-01), the empty cell takes brreg (447000003 brreg from 2026-06-01). 447.4: no choice and no column leaves stored data sources as they are.
rabbit 02:17: built in migration 20261202015927 (review/import-columns): admin.import_job_prepare fills data_source_code_raw with COALESCE(file cell, job's default_data_source_code); import.listed_raw_columns lists data_source_code_raw when the job has chosen one, so processing writes it. First build broke 105/200-204/300/304/413/426/438/441: every definition ships a data source (nlr) which admin.import_job_derive copied to every job; on an installation that replaced the shipped data sources (Norway samples: data_source_custom disables them) every row then got an unknown 'nlr' warning and stopped for review. So derive now gives a job its definition's data source only when it is enabled (public.data_source_enabled). Test 447 red before (tmp/r2/447-red.out), green after; the broken tests green again.
check 4: Local slot's Norway copy (job 13 = Erik's legal_unit_job_provided, 5 rows), rolled back (tmp/r2/bsxvn7-job13.sql/.log): import_job_clone_settings_and_upload(13) with brreg chosen (nlr disabled here), processed: job finished, 5 rows imported, 0 errors; every data row data_source brreg; the 5 legal units carry brreg from the job's date 2026-11-07 on, and keep no data source before. no.statbus.org follows the release.
rabbit 02:40: committed 60debc837 on review/import-columns (not on master: lands with the branch after the owner's review). Checks 2-4 ticked with evidence.
check 4: Owner 14:43 in Firefox (local): job with data source brreg chosen, file tax_ident,data_source_code with one empty cell and one skatt, Update only: Data Source facet shows brreg 8 and skatt 10 — the empty cell took the job's brreg, the file's skatt won. 'Nice'.
Owner 14:43 approved in Firefox: 'Nice' (Data Source facet brreg 8, skatt 10 after the demo job).
landed 3bfc85e on master 2026-12-02: db: an import job's chosen data source fills every row whose file gives none…
Owner approved closing 2026-12-02 16:41. Landed on master 34f51e2fa; CI green on f86a9389e. Test renumbered 447 -> 450 (master's 447 is f2sp06). Norway's existing job 13 rows are unchanged until re-run or cloned after the release is installed.
## History
- 2026-11-29T01:35 todo -> todo/design (ask)
- 2026-11-29T01:36 asked question 2 of jhf, 2 open (todo/design -> todo/design)
- 2026-12-01T22:37 answered design (question 2), by rabbit, for rabbit (todo/design -> todo/design):
  > When the file has a data source column and a data source is also chosen for the job, which wins per row: the file's value (the job's choice fills only empty cells) or the job's choice (the file column is ignored)?
  Owner in chat 2026-12-01 22:37: (a) the file's value wins; the job's chosen data source fills only empty cells, as the job's dates fill an empty valid_from. So under Empty clears a data source is not cleared while the job has one chosen.
- 2026-12-01T22:53 answered design (question 1), by rabbit, for rabbit (todo/design -> todo/ready):
  > When a file gives no data source, should the job's chosen data source also replace the data source stored on an existing unit, or only be given to new units and new versions? (Prototype: tmp/bsxvn7-prototype-brreg.log)
  Owner in chat 2026-12-01 22:53: (a). An empty or absent data source cell is filled from the job's choice, so the row has a data source and writes it like any other value, replacing the stored one for the row's period. Only rows of the job's data table that are processed take effect: units the file does not name, and rows in error or skipped, keep their stored data source.
- 2026-12-02T01:57 todo/ready -> doing/active (take with cpmwx2)
- 2026-12-02T16:41 doing/active -> done (done); was doing_since: 2026-12-02T01:57; doing_with: cpmwx2
