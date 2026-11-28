---
id: 2gpcs7
title: "Workflow: pick the primary unit by a chosen variable"
state: todo
type: feature
priority: "high"
assignee: ["hibiscus"]
labels: []
group: ""
rank: "000000000002"
created: 2026-11-18
updated: 2026-11-18
---

## Goal
A workflow picks each enterprise's primary legal unit, and each legal unit's primary establishment, by a chosen variable such as employees.

## Purpose
How the primary legal unit is chosen is not settled. The owner's idea (2026-11-18): after last year's employees are calculated and analysed, pick the biggest; the enterprise's primary activity then comes from that unit. Calculated dynamically, applied reviewably.

## Principle
A separate step that generates a change file (an import job), never a silent update. Picking the primary is this workflow's job; checks that use the primary (xz3jej) take it as given and do not re-pick it.

## Relevant details
Former goal: A workflow picks, for each enterprise, its primary legal unit (and for each legal unit, its primary establishment) as the one that scores highest on a chosen statistical variable such as employees, and produces an import job that sets the primary, so the enterprise's primary activity follows.

Owner notes 2026-11-18: add support to calculate the primary activity for an enterprise based on the most important unit, with respect to a variable, say employees, and then pick the winner. This could be used for selecting the primary legal_unit, with dynamic calculation. Existing flags: legal_unit.primary_for_enterprise (one per enterprise and period, EXCLUDE constraint), establishment.primary_for_legal_unit.

## Depends on
- xhxnsy

## Acceptance
- [ ] [Owner] Decides the configuration (the variable, the frame's period, how ties are broken) and whether the same workflow covers legal units within enterprises and establishments within legal units; the answer is recorded in the notes
- [ ] A SQL test asserts which unit the workflow picks, including a tie and a unit missing the variable
- [ ] Running the workflow produces an import job that changes the primary flags only where the pick differs from today, and after applying it the enterprise's primary activity is the picked unit's
- [ ] Running the workflow for a period proposes a primary for every legal unit with no existing primary establishment in it (and every enterprise with no existing primary legal unit), e.g. jo's legal unit 89 in 2023

## Notes

2026-11-18 14:54 Erik Søberg's rule from PR #328 (https://github.com/statisticsnorway/statbus/pull/328, closed today, his comment 12:16): for each legal unit, the most significant establishment is the one with the most employees valid today; on a tie, any of the tied ones; a legal unit passes when its primary activity equals that of the most significant establishment, or of one of the tied ones. Scope: all active, countable legal units. That rule has two steps: picking the establishment (this workflow, with employees as the variable and Erik's tie rule as a candidate for check 1), and comparing activities (the quality check xz3jej, merged to master 8aaf0262b, which compares with the recorded primary). Once this workflow moves primary_for_legal_unit to the largest establishment, xz3jej answers Erik's question; his example: Equinor's legal unit filed as green energy while its biggest establishment is oil. Measured on the Norway restore with his rule (tmp/hug/328-reference.sql): 10,129 legal units with more than one establishment, 1,826 whose top establishment has another activity, 1,911 with tied top establishments (750 where the tie decides), 1,749 whose top establishment has 0 employees. Owner 14:52: fix the primary first (this workflow), then the check is right.

2026-11-27 20:33 owner (with rabbit, y0wqg9): a primary, once set, is settled; changing it is a separate, deliberate step: by hand (Set as primary) or in bulk by this workflow (analysis for a frame -> import job to review and apply), never by a later import. The workflow's pick must respect existence: only units that exist (unit_existence_from/until: birth_date or valid_from, death_date or valid_until) in the frame are candidates, and the import job it produces sets primary_for_legal_unit / primary_for_enterprise with valid ranges that start no earlier than the picked unit's birth date. Example from jo: legal unit 89's stored primary, establishment 86, is born 2024-11-01 but primary from 2023-01-01; a 2023 frame must propose establishment 89 (born 2023-11-01) from its birth date.

2026-11-27 20:43 owner: existing wrong primaries are left as they are (no migration, no report); this workflow settles them. For the chosen period it also finds legal units with NO existing primary establishment (and enterprises with no existing primary legal unit), e.g. jo's legal unit 89 in 2023, where the stored primary 86 is not yet born, and proposes one, so after a first run every unit has a primary for that period. Origin: y0wqg9.

2026-11-28 15:13 rabbit's open questions for the owner (check 1), parked by the owner 15:16 until the import work below lands: (0) build the Workflows page (xhxnsy) first, or 2gpcs7 now as a SQL function that writes an import job, folded into the page later; proposal: function now. (1) variable: employees, configurable (turnover). (2) period: one frame per run; candidates exist in the frame (unit_existence_from/until), value as of the frame's date; new flag from the frame start, never before the pick's birth. (3) ties: most of the variable, then earliest existing (birth else valid_from, as the import since y0wqg9), then lowest id; no value ranks below 0; no candidate with a value: earliest existing wins. (4) scope: both levels in one run, establishments within legal units first, then legal units within enterprises; propose where none exists (jo LU 89 2023); change only where the pick differs. Owner 15:16: first improve imports (failing jobs on dev and demo), and the workflow needs partial updates, which imports do not properly support yet.
