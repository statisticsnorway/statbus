---
id: wpsk1k
title: "Import dates: say why a date is rejected, and stop reading 01/02 as month first"
state: "dropped"
type: feature
priority: ""
assignee: []
labels: []
rank: "zzzzzzzzzzzp"
created: 2026-12-17
updated: 2026-12-17
dropped_reason: "Replaced by vtz970: the owner's design is one strict format per job and a hard job failure, not better per-row warnings."
dropped_at: "2026-12-17T16:31"
---

## Goal
Import date warnings say why and what to write, and a day-first date like 01/02/1999 is never stored as 2 January.

## Purpose
Owner saw warnings like {"birth_date_raw": "17/08/2010"} in import_job_16-warnings.xlsx: they name the cell, not the problem. The same file's dates such as 01/02/1999 were accepted as 1999-01-02, a wrong birth date stored without any warning.

## Principle
The warning carries the reason; the raw value is already in the row. No guessing of ambiguous day/month order: read only forms that cannot be misread, or a form the job states.

## Details
import.analyse_legal_unit (and establishment) put the raw value under birth_date_raw/death_date_raw and drop t_resolved_dates.p_error_message from import.safe_cast_to_date. The database runs DateStyle ISO, MDY: safe_cast_to_date('01/02/1999') = 1999-01-02, '12/31/2010' = 2010-12-31, '17/08/2010' and '17.08.2010' fail with 'date/time field value out of range'.

## Depends on

## Acceptance
- [ ] A row with birth date 17/08/2010 gets a warning text that names the date and the form to write
- [ ] A row with birth date 01/02/1999 is not stored as 1999-01-02 without a word
- [ ] SQL test red before, green after

## Notes


## History
- 2026-12-17T16:31 todo -> dropped (drop)
