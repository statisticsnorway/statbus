---
id: k7ajs4
title: "Rollback floor replay applies the target's out-of-order migration"
state: "todo"
type: feature
priority: ""
assignee: []
labels: []
rank: "zzzzzzzzzzzx"
created: 2026-12-17
updated: 2026-12-17
stage: "ready"
---

## Goal
A rollback completes when the failed target's new migration is versioned below the source's daemon floor

## Purpose
Today the floor replay re-runs that failing migration, so the rollback stops at ROLLBACK_SCHEMA_FLOOR_FAILED and the site stays read-only

## Principle
The source's schema floor is made of the source's migrations; no special case per version

## Details
Seen 2026-12-17 16:38 on the flux k8s box (feat/k8s-prototype 24f5e1d6, master merged at 4d6cad0bf): failed-migration to a fixture whose failing migration is versioned 20261202235000, older than the source's newest (20261216183000, the daemon floor since f8e3c4d2e). The migration failed, the snapshot was restored, then 'Re-applying rollback daemon schema floor through db.migration: 20261216183000' ran migrate up --to the floor from the target checkout, which applied 20261202235000 again (absent from db.migration, below the floor) and failed: ROLLBACK_SCHEMA_FLOOR_FAILED, site left in maintenance, read-only, './sb install' guidance. Same code on servers (66c9d61b6). With the fixture's migration versioned after the floor the rollback is expected to complete (harness fixed in 8552fb07f). Question for the owner of the floor replay: replay only the source's migrations (the source checkout's set), or refuse targets whose new migrations sort below the source's newest. Logs: statbus_c tmp/k8s-gate/walk-1qdkwf-flux.pod.log.

## Depends on

## Acceptance
- [ ] An arc (server) whose target adds a failing migration versioned below the source's newest ends rolled_back with data as before: red before the fix, green after
- [ ] [Owner] jhf decides in a note on this task: replay only the source checkout's migrations (then check 2 applies), or refuse a target whose new migration sorts below the source's newest (then check 2 becomes: install refuses that target before the upgrade starts, site unchanged)
- [ ] An arc (server) whose target adds a failing migration versioned below the source's newest ends rolled_back with data as before: red before the fix, green after

## Notes

hibiscus: queued for the owner's decision (replay only the source's migrations, or refuse a target whose new migration sorts below the source's newest); snail confirms the fixture fix 8552fb07f on flux.

snail 17:00: flux rerun with the fixture's migration versioned above the floor (20261217164922) PASS: rolled back with the data of before, floor replay through 20261216183000 clean, db stop 2 s; argo killed-during-rollback PASS 17:02. So only a target migration versioned below the source's newest wedges the rollback.


hibiscus: reopened; the drop at 17:07 was my mistake (meant to remove the duplicated check 1). Check 1 and 3 say the same; 3 stands under the owner's answer in check 2.
## History
- 2026-12-17T12:07 todo -> dropped (drop)
- 2026-12-17T12:07 dropped -> todo/ready (reopen); was dropped_at: 2026-12-17T12:07; dropped_reason: 1
