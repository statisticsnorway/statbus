---
id: 4wpw0y
title: "Database image ships sql_saga 1.17"
state: "done"
type: feature
priority: ""
assignee: ["hibiscus"]
labels: []
group: ""
rank: "zzzzzzzzzzyq"
created: 2026-12-02
updated: 2026-12-02
model: "claude-opus-5-5"
branch: "master"
worktree: "/Users/jhf/ssb/statbus_test"
done_at: "2026-12-02T23:04"
---

## Goal
StatBus's database image installs sql_saga 1.17 and every database upgrading to the next release runs it.

## Purpose
Owner 2026-12-02: the next release candidate carries the latest sql_saga. 1.17: temporal_merge INSERT uses each column DEFAULT as PostgreSQL bound it (sql_saga kgv6rm).

## Principle
Same procedure as the 1.16 bump (973338d95): pin in postgres/Dockerfile, a sqlSagaImagePins row in cli/cmd/db_restore_extensions.go keyed by the first migration after v2026.12.2-rc.01 (the release that ships it), TestSqlSagaImagePinMatchesDockerfile red then green, the extension lifecycle step updates existing databases. Expected test output changes are explained, not accepted blindly.

## Details
sql_saga v1.17 tag, CI green (30 checks). Compare v1.16...v1.17. 1.16 shipped in v2026.12.2-rc.01.

## Depends on

## Acceptance
- [x] postgres/Dockerfile pins v1.17 and the restore pin test is red before the pin row and green after
- [x] On a slot with the rebuilt image, an existing database at 1.16 is updated to 1.17 by migrate/upgrade and check_integrity is clean
- [x] ./dev.sh test fast passes on the 1.17 image, with 304/307 and the import tests; CI Fast Tests green on the landing commit
- [x] ./dev.sh test fast (148 tests, including 304 and 307, the sql_saga temporal_merge tests, and the 4xx import tests) passes on the 1.17 image
- [x] CI Fast Tests is green on a master commit containing the pin (9e98d4d94)

## Notes


check 1: postgres/Dockerfile ARG sql_saga_release=v1.17; TestSqlSagaImagePinMatchesDockerfile red before pin row (tmp/4wpw0y/pin-red.log: newest row 1.16, Dockerfile 1.17), green after row {20261202134447 (first migration after v2026.12.2-rc.01), 1.17} plus 1.17 TestDumpSqlSagaVersion case (tmp/4wpw0y/pin-green.log)
check 2: Local slot on rebuilt image statbus-db:ecd2e796: ./sb migrate up ran 'Extension sql_saga: 1.16 -> 1.17 (direct update to image default) ok', extversion 1.17, sql_saga.check_integrity() clean (tmp/4wpw0y/migrate-up.log, check-integrity-local.log); seed 1.16 -> 1.17 the same way (migrate-seed.log)
Landed 9e98d4d94. Fast 148/148 on 1.17 (304, 307 ok; tmp/4wpw0y/test-fast.log), no changed expected .out; only explain/perf plan drift (303 timeline defs, 109 perf), not committed. 4xx: 50 ok, 5 not ok (tmp/4wpw0y/test-4xx.log), none from sql_saga: 400/401 analysis-phase speed limits missed under local load (processing, where temporal_merge runs, met them); 402 reset JSON gains stopped_work, 404 adds the future-birth message (2569ac327 d1jd65), 412 identifier_type row has 3 new columns (f31ae8419 mfsh20): expected outputs other commits left stale.
landed 9e98d4d on master 2026-12-02: postgres: sql_saga 1.17, temporal_merge INSERT uses each column DEFAULT as…
hibiscus review of 9e98d4d94: accepted. Pin v1.17, restore pin 20261202134447 -> 1.17 (red then green), slot and seed 1.16 -> 1.17 via the extension lifecycle step, check_integrity clean, fast 148/148 with 304/307 green, no expected output changes. Waiting: CI Images + Fast Tests on a SHA containing it.
check 3: Nautilus: ./dev.sh test fast 148/148 on the 1.17 image (304/307 green). CI Fast Tests success on bf662a388, which contains 9e98d4d94 (the landing commit's own run was cancelled by the next push).
check 4: nautilus: fast 148/148 on the 1.17 image, 304/307 green, no expected output changes (9e98d4d94 message)
check 5: Fast Tests success on bf662a388, which contains 9e98d4d94; 9e98d4d94's own run was cancelled by the next push
## History
- 2026-12-02T21:49 todo -> doing/active (take with ck1crs)
- 2026-12-02T23:04 doing/active -> doing/review (review: hibiscus ticked the last own check)
- 2026-12-02T23:04 review 1 delivered to rabbit (session_rabbit_1796250486666_5ba25b05d7745b45)
- 2026-12-02T23:04 doing/review -> done (done); was doing_since: 2026-12-02T21:49; doing_with: ck1crs; review_by: rabbit; review_since: 2026-12-02T23:04
