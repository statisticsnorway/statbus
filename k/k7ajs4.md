---
id: k7ajs4
title: "Rollback runs a migration of the target on the restored source database"
state: "done"
type: feature
priority: ""
assignee: ["hibiscus"]
labels: []
rank: "zzzzzzzzzzxb"
created: 2026-12-17
updated: 2026-12-17
model: "claude-opus-5-5"
branch: "master"
worktree: "/Users/jhf/ssb/statbus_test"
done_at: "2026-12-18T08:08"
---

## Goal
A rollback from a failed V18 to V14 restores V14's database and starts V14 without running any V18 migration

## Purpose
Two ways out only, forward to V18 or back to V14; today the floor replay runs V18's migration on V14's database and wedges the rollback

## Principle
The restored snapshot is V14's database; a mismatch with V14's migrations fails loudly, never is patched up with migrations

## Details
Owner rule 2026-12-17: an upgrade V14 -> V18 has two ways out, forward to V18 or back to V14, each consistent; nothing of V18 runs on the way back.
Seen 2026-12-17 16:38 on the flux k8s box (feat/k8s-prototype 24f5e1d6): V18's new migration failed (forward impossible), the rollback restored V14's snapshot, then 'Re-applying rollback daemon schema floor through db.migration: 20261216183000' ran migrate up --to the floor with V18's migration files still on disk. V18's migration, numbered 20261202235000 (below the floor), was absent from the restored db, so it ran again on V14's database and failed: ROLLBACK_SCHEMA_FLOOR_FAILED, site read-only, './sb install' guidance. Code: 66c9d61b6 (servers too).
The restored snapshot is V14's database, which holds every V14 migration by construction, so the replay either applies nothing or applies V18 migrations to V14: the step has no consistent use. Fix direction: remove the replay; after the restore, the database's db.migration must equal V14's migration set, else fail loudly naming the difference. Then V14's code, ./sb and services start.
Logs: statbus_c tmp/k8s-gate/walk-1qdkwf-flux.pod.log.

## Depends on

## Acceptance
- [x] An arc (server) whose target adds a failing migration versioned below the source's newest ends rolled_back with data as before: red before the fix, green after
- [x] [Owner] jhf decides in a note on this task: replay only the source checkout's migrations (then check 2 applies), or refuse a target whose new migration sorts below the source's newest (then check 2 becomes: install refuses that target before the upgrade starts, site unchanged)
- [x] An arc (server) whose target adds a failing migration versioned below the source's newest ends rolled_back with data as before: red before the fix, green after
- [x] After a rollback's restore, db.migration equals the source's migration set, checked before V14 starts; a mismatch fails naming it

## Questions
- 2026-12-18T07:39 question 1 by hibiscus to jhf:
  The rollback now requires the restored migration list to equal the source version's exactly. A server whose list still records a migration later deleted from the code would hold on rollback, naming that version. Dev and demo are clean (536 each, all in the code). Keep it strict? And shall I check Norway's list read only?
  answered 2026-12-18T08:07 by hibiscus:
    From jhf's request 1 (2026-12-18): 'So this is sensible.' Strict stays. Norway check: not possible from here (ssh key refused); never seen on dev or demo. Recorded by hibiscus.

## Requests
- 2026-12-18T08:06 request 1 by jhf:
  So this is sensible. I presume this is tested in our source code and will become part of our gating. But I don't understand this. Dev and debo are clean you can check Norway's list read-only for sure, but we don't I'm pretty sure this error has not happened anywhere, right? It could only happen in dev as we were developing. So this is tested and finished and reviewed and ready to merge, right?
  resolved 2026-12-18T08:07 by hibiscus:
    Yes: merged to master with CI green, and gated by the server arc rollback-target-migration-below-source in every release ladder (red before, green after; full ladder green). Never seen in the wild: dev and demo have no rollback in their history and clean migration lists. Strict stays. Norway could not be checked: my ssh key is refused for statbus_no@niue. Ticket closed again.

## Notes

hibiscus: queued for the owner's decision (replay only the source's migrations, or refuse a target whose new migration sorts below the source's newest); snail confirms the fixture fix 8552fb07f on flux.

snail 17:00: flux rerun with the fixture's migration versioned above the floor (20261217164922) PASS: rolled back with the data of before, floor replay through 20261216183000 clean, db stop 2 s; argo killed-during-rollback PASS 17:02. So only a target migration versioned below the source's newest wedges the rollback.


hibiscus: reopened; the drop at 17:07 was my mistake (meant to remove the duplicated check 1). Check 1 and 3 say the same; 3 stands under the owner's answer in check 2.
check 2: Owner (jhf) 2026-12-17 20:57 to snail: "there are only two way out - rollback or continue forwards - and whichever way - it must be consistent ... we either go towards the specified version, or back to the one we started from. There is no third choice anywhere ... Start from V14 upgrade to V18 either all or nothing." So the rollback runs none of V18's migrations: the restored V14 snapshot already holds V14's set, the replay goes, and a db.migration that differs from V14's set after the restore fails loudly (check 4). Refusing out-of-order targets is not the fix.
check 4: 66814f83a verifyRestoredMigrationSet: after restore + DB-only start, before source checkout/sb/services, db.migration vs git ls-tree of pre-upgrade migrations/. Hand-driven guest manual-k7stray (stray row 19990101000000 on A, upgrade to fix prototype be4b7430): held closed, progress log 'ROLLBACK_MIGRATION_SET_MISMATCH ... recorded but not in the source [19990101000000]; in the source but not recorded []'. Green guest manual-k7green: 'Checking the restored db.migration ... ok (542 migrations, equal to source 470670e3)'. Unit: TestMigrationSetMismatch* (rollback_migration_set_test.go). Journal: statbus_b tmp/k7ajs4/journal.md
Hand-driven RED (manual-k7red, A=470670e3 -> f09c0b7a, V=20261216182959 < floor < A newest): rollback 'Re-applying rollback daemon schema floor' ran V on A's restored DB, held at ROLLBACK_SCHEMA_FLOOR_FAILED, rest 503. GREEN (manual-k7green, -> be4b7430 = A + fix + V): rolled_back, marker data present, ledger 542 rows as before, HEAD/sb 470670e3, rest 200, upgrader active. Fixture note: first V 20261216182999 was an invalid timestamp that migrate silently ignores (upgrade completed); failingbelow now uses floor minus one second. Design note: check is strict equality per owner; a box holding a ledger row of a migration later deleted from the tree (e.g. 20261108182300) would hold closed on rollback and name it.
Arc RED at pre-fix base 470670e3 (run-arcs --from 4f36c3ed8 470670e35 --arc rollback-target-migration-below-source, LXD_BASE_PREFIX=mr-base): FAILED, B stuck in_progress/ROLLBACK_SCHEMA_FLOOR_FAILED after 'Re-applying rollback daemon schema floor through db.migration: 20261216183000' (statbus_b tmp/k7ajs4/arc-red-detail.log)
landed 66814f8 on master 2026-12-17: upgrade: rollback runs no migration; it checks the restored db.migration equals…
landed 4e21f1c on master 2026-12-17: test: arc harness builds eight fixture lineages with failingbelow (k7ajs4)
check 1: Arc (server) rollback-target-migration-below-source: RED at pre-fix 470670e3 (held in_progress ROLLBACK_SCHEMA_FLOOR_FAILED after floor replay ran V 20261216182959; statbus_b tmp/k7ajs4/arc-red-detail.log); GREEN at 4e21f1cce (contains fix 66814f83a): rolled_back, V unrecorded, fingerprint identical, demo data counts match, A tree/sb restored, health OK, retry order restore<check<services<sb (tmp/k7ajs4/arc-green-detail.log)
check 3: Arc (server) rollback-target-migration-below-source: RED at pre-fix 470670e3 (held in_progress ROLLBACK_SCHEMA_FLOOR_FAILED after floor replay ran V 20261216182959; statbus_b tmp/k7ajs4/arc-red-detail.log); GREEN at 4e21f1cce (contains fix 66814f83a): rolled_back, V unrecorded, fingerprint identical, demo data counts match, A tree/sb restored, health OK, retry order restore<check<services<sb (tmp/k7ajs4/arc-green-detail.log)
SHAs: 66814f83a (fix+arc+lineage), 4e21f1cce (lineage counts 7->8 in two tests), f47141125 (live reattempt test no longer rewinds the floor in its restored snapshot; it modelled the retired replay and left the shared livedb rewound, failing 8 livedb tests at e98ac75fb/16a9b4fc7). CI at f47141125: Fast Tests, Go Test, Harness Selftest, Images, CodeQL, app all success. ghcr token / DOCKER_UP_FAILED lines in those logs are stderr of passing tests (e.g. TestInlineInterruptedReconciliationPendingConvergence's designed exit-99 docker shim), printed because the package failed; the FAIL lists of both runs are the identical 8 tests, all one cause.
Reflection (open, 2026-12-17, piglet): The instruction to prototype on a real guest first paid off: the first fixture V (20261216182999) wasn't a valid timestamp, so migrate silently ignored it and the upgrade completed. The by-hand run caught that before any arc was written. Gap: 'check that db.migration equals V14's set' doesn't say what to do with ledger rows for migrations later deleted from the tree. I kept strict equality and flagged it.
Follow-up 359663ec7: invalid migration names refused at authoring time (runtime skip+WARN kept per STATBUS-138, agreed with hibiscus). migrate.InvalidMigrationFiles; TestRepoMigrationFilesAreValid red with probe 20261216182999_k7_red_probe.up.sql ('invalid timestamp ... second out of range'), green without; pre-commit refuses (rc=1 naming the file); construct_upgrade_target refuses; upgrade git-tree listers use migrate.ParseMigrationName. Tree scan: no offenders. Journal: statbus_b tmp/journal.md.
landed f471411 on master 2026-12-17: test: live reattempt race restores the source's database as is (k7ajs4)
landed 359663e on master 2026-12-17: migrate: refuse invalid migration names where they are written (k7ajs4)
landed 9bad365 on master 2026-12-17: upgrade: name the rollback's database start for what it does now (k7ajs4)
landed a809c0a on master 2026-12-17: upgrade: a rollback whose source commit does not resolve ends in the git-corrupt…
landed de262d3 on master 2026-12-17: test: migration-set check skips when the source commit does not resolve (k7ajs4)
Owner 2026-12-18 (request 1): strict is sensible. Status: merged to master (66814f83a fix, 4e21f1cce, a809c0aa3 + unit test de262d351 for a missing source ref, 9bad36587 wording, 102182956 arc wiring), CI green. Gated: the server arc rollback-target-migration-below-source runs in the arc harness of every release ladder; red at 470670e3, green at de262d351 and 50229667619; the full ladder at snail's 99fdbf979 (master 31f9aab62 merged) passed all arcs. Never seen in the wild: dev and demo have no rollback in their upgrade history and their migration lists (536) are all in the code (statbus_test tmp/rc-imports/rollbacks-dev-demo.txt, ledger-*.txt). Norway: my ssh key is refused for statbus_no@niue (read-only check not possible from here).
Norway check still open for jhf (hibiscus has no ssh access to the Norway box): on the Norway server, in the statbus folder, run: ./sb psql and then SELECT id, version, state FROM public.upgrade WHERE state = 'rolled_back'; no rows means Norway never rolled back, so the strict migration-set check cannot surprise it.
2026-12-20: deleted origin test refs test/upgrade-arc-failingbelow-{fixed-migration,migration}-k7ajs4-manual2 (f09c0b7a0) and test/upgrade-arc-failingbelow-fixproto2-k7ajs4-manual (be4b7430c), unmerged fixtures; bundled first in statbus_b/tmp/ref-archive/k7ajs4-5y6670-test-refs-2026-12-20.bundle.
## History
- 2026-12-17T12:07 todo -> dropped (drop)
- 2026-12-17T12:07 dropped -> todo/ready (reopen); was dropped_at: 2026-12-17T12:07; dropped_reason: 1
- 2026-12-17T17:31 todo/ready -> doing/active (take)
- 2026-12-17T18:59 doing/active -> done (done); was doing_since: 2026-12-17T17:31
- 2026-12-18T07:39 done -> todo/ready (reopen); was done_at: 2026-12-17T18:59
- 2026-12-18T07:39 todo/ready -> todo/design (ask)
- 2026-12-18T08:06 request 1 by jhf
- 2026-12-18T08:06 request 1 delivered to hibiscus (session_hibiscus_1793348926173_ffff8733f4ad20e1): jcode daemon 87753 at /Users/jhf/ssb/.jcode/runtime/jcode.sock
- 2026-12-18T08:06 request 1 acknowledged by hibiscus
- 2026-12-18T08:07 request 1 in progress by hibiscus: hug task note k7ajs4 "Owner 2026-12-18 (request 1): strict is sensible. Status: merged to master (66814f83a fix, 4e21f1cce, a809c0aa3 + unit …"
- 2026-12-18T08:07 resolved request 1 by hibiscus
- 2026-12-18T08:07 answered design, by hibiscus, for hibiscus (todo/design -> todo/ready):
  > The rollback now requires the restored migration list to equal the source version's exactly. A server whose list still records a migration later deleted from the code would hold on rollback, naming that version. Dev and demo are clean (536 each, all in the code). Keep it strict? And shall I check Norway's list read only?
  From jhf's request 1 (2026-12-18): 'So this is sensible.' Strict stays. Norway check: not possible from here (ssh key refused); never seen on dev or demo. Recorded by hibiscus.
- 2026-12-18T08:08 todo/ready -> doing/active (take)
- 2026-12-18T08:08 doing/active -> done (done); was doing_since: 2026-12-18T08:08
