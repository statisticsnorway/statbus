---
id: akwj9e
title: "k8s gates: binary-swap kill scenario and a rollback db-stop check"
state: "done"
type: feature
priority: ""
assignee: ["snail"]
labels: []
rank: "zzzzzzzzzzzn"
created: 2026-12-17
updated: 2026-12-17
parent: "3rpv14"
model: "claude-opus-5-5"
branch: "feat/k8s-prototype"
worktree: "/Users/jhf/ssb/statbus_c"
done_at: "2026-12-17T18:51"
---

## Goal
The k8s gates keep checking 2rex64 and 1qdkwf: a kill during the ./sb swap ends at the source, and a rollback stops the db fast and cleanly

## Purpose
Both fixes were checked on k8s by hand once (2026-12-17); without a gate a regression returns unseen

## Principle
Assert the state the site must reach (versions, data, stop time, clean start), red on the build before each fix, green after

## Details
run.sh: scenario killed-during-binary-swap (one-shot kill at killed-by-system-during-binary-swap, the supervisor restarts the service in the pod; want rolled_back, checkout HEAD, ./sb --version and db.migration at <from>); failed-migration and killed-during-rollback assert the rollback's 'switch app worker rest db off' takes at most 30 s and db-0's start logs no 'not properly shut down'. gates.sh runs the new scenario with the happy fixture. Red: FROM 12728a9c (before 54a06c92d and 91ed1a4f1). Green: FROM at or after 24f5e1d6. Owner asked 2026-12-17 20:57.

## Depends on

## Acceptance
- [x] killed-during-binary-swap fails at FROM 12728a9c (./sb at the target) and passes at the branch tip, on a box
- [x] failed-migration fails its db-stop check at FROM 12728a9c (stop about 120 s) and passes at the branch tip, on a box
- [x] gates.sh runs seven gates, all PASS on argo and flux at the branch tip

## Notes


2527c02db: run.sh scenario killed-during-binary-swap and the rollback db-stop check (<=30 s, clean start) in failed-migration and killed-during-rollback; gates.sh runs seven. Offline: selftest 12/12 incl. red fakes db-sigkill and sb-left; stop-time parse 122 s on pre-merge logs (e827c211, 6f5fb8a8), 2 s on 514272bc. Box red/green (FROM 12728a9c vs tip) waits for the owner's go.
Red 1 on argo 21:40: killed-during-binary-swap at FROM 12728a9c (before 54a06c92d) -> 9d39778d: FAIL ./sb is 'sb version 9d39778d', want 12728a9c (tmp/k8s-gate/akwj9e-killed-during-binary-swap-12728a9c.out, argo-killed-during-binary-swap-9d39778d.log).
Owner go 2026-12-17 21:21 for one k8s box (argo, cpx42). In checks 1-2, 'a box' is that k8s box and 'the branch tip' is FROM 24f5e1d6 (the merged branch, after 54a06c92d and 91ed1a4f1); the scripts are run.sh@2527c02d.
Red 2 on argo 21:51: failed-migration at FROM 12728a9c (db image without STOPSIGNAL) -> b6c6b145: FAIL the rollback's db stop took 122s, want at most 30 (tmp/k8s-gate/akwj9e-failed-migration-12728a9c.out, argo-failed-migration-b6c6b145.log). Every other assertion of the scenario passed before it (rolled back, data, serving).
check 1: k8s box argo, run.sh@2527c02d, each on a site from nothing. Red 21:40: FROM 12728a9c (before 54a06c92d) -> 9d39778d: FAIL "./sb is 'sb version 9d39778d (commit 9d39778d)', want 12728a9c". Green 22:17: FROM 24f5e1d6 -> 45d4d0a5: PASS "the restarted upgrader rolled back: checkout, ./sb and database at 24f5e1d6". Logs statbus_c tmp/k8s-gate/akwj9e-killed-during-binary-swap-{12728a9c,24f5e1d6}.out and argo-killed-during-binary-swap-{9d39778d,45d4d0a5}.log.
check 2: k8s box argo, run.sh@2527c02d, each on a site from nothing. Red 21:51: FROM 12728a9c (db image without STOPSIGNAL) -> b6c6b145: FAIL "the rollback's db stop took 122s, want at most 30" (its other assertions passed first). Green 22:25: FROM 24f5e1d6 -> 9fca7893: "rollback switched the db off in 2s; its next start was clean", PASS rolled back with the data of before. Logs statbus_c tmp/k8s-gate/akwj9e-failed-migration-{12728a9c,24f5e1d6}.out and argo-failed-migration-{b6c6b145,9fca7893}.log.
check 3: akwj9e check 3: gates.sh@83d96db7 on a site from nothing per gate, FROM 83d96db7, fixtures happy=73a995ff failing=c07a397e noimg=43ac6d12 unsigned=141a5d6c: argo 7/7 PASS (22:53-23:43), flux 7/7 PASS (22:48-23:39): missing-images, unsigned-target, happy-upgrade, killed-after-commit, killed-during-binary-swap, failed-migration, killed-during-rollback. Summaries tmp/k8s-gate/summary-{argo,flux}.txt.
## History
- 2026-12-17T15:59 todo -> doing/active (take)
- 2026-12-17T18:44 doing/active -> doing/review (review: snail ticked the last own check)
- 2026-12-17T18:44 review 1 not delivered to rabbit: no jcode session named rabbit works in /Users/jhf/ssb/statbus_c
- 2026-12-17T18:51 doing/review -> done (done); was doing_since: 2026-12-17T15:59; review_by: rabbit; review_since: 2026-12-17T18:44
