---
id: n1zaxg
title: "Record why a scheduled request the install did not run never ran"
state: todo
type: feature
priority: ""
assignee: []
labels: []
group: ""
rank: "zzzzzzzzzzzx"
created: 2026-12-02
updated: 2026-12-02
parent: "ck1crs"
---

## Goal
The upgrades page shows why a scheduled request that ./sb install completed over was never run.

## Purpose
rc.02 records this only as scheduled -> completed by ./sb install in upgrade_state_log plus install output; chk_upgrade_state_attributes forbids error on a completed row, so the page shows nothing about the unrun request.

## Principle
A reason column, not error, on the row; positive state the page renders; no reuse of statbus.actor (actor means who).

## Details
Example text: 'Not started: the scheduled recreate was superseded by the install of <ver> that ran while it waited. Schedule it again to run it.' Code: completeInstallUpgradeRow in cli/cmd/install.go (ck1crs fix), page.tsx upgrade card. Needs migration (column + COMMENT), page change, doc/db regeneration, expected outputs, 0-no-egress assertion update. Follow-up to ck1crs for rc.03.

## Depends on

## Acceptance
- [ ] An install over an unrun same-sha scheduled recreate leaves the row completed with the reason set, and the upgrades page shows it (test + 0-no-egress assertion)

## Notes
