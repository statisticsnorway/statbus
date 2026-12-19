---
id: eqhs2j
title: "k8s: first start's db switch times out on a slow first boot"
state: "done"
type: feature
priority: ""
assignee: ["snail"]
labels: []
rank: "zzzzzzzzzzwh"
created: 2026-12-05
updated: 2026-12-05
parent: "3rpv14"
model: "claude-opus-5-5"
branch: "feat/k8s-prototype"
worktree: "/Users/jhf/ssb/statbus_c"
done_at: "2026-12-18T04:12"
---

## Goal
The pod's first start gives a fresh db the server install's budget (2 min start + 2 min health), so it never fails mid-install

## Purpose
A first start that fails restarts the upgrader container and runs ./sb install again; a site from nothing crash-loops through partial installs before it serves, and a slower node could exhaust the supervisor's restart budget.

## Principle
Mirror the server's budgets for starting a fresh database (Details names both). Find the cause on a box before changing a budget; a longer budget only if the boot is legitimately slower.

## Details
Seen 2026-12-05 on the flux box 62.238.61.46 (cpx42, k3s), site from nothing at 45c2029e5 (the gates' failed-migration site-up, gates.sh e167dcd0). The statbus-upgrader container restarted twice; the previous log ends: 'first-start[15]: Error: start the database: docker compose up -d db: switch db on at 45c2029e: not applied within 2m0s (last: db: 0/1 ready <nil>): context deadline exceeded ()' then 'First start failed: ./sb install: 1/FAILURE'. db-0 had been 0/1 ready from 16:53:34 to 16:55:06. The third try installed and the gate passed. Saved: tmp/k8s-walk-0wf7wx/flux-upgrader-restart-previous-1700.log. Code: cli/internal/upgrade/exec.go EnsureDBUp (Apply Start db Recreate Timeout 2m, then waitForDBHealth 60s); cli/internal/k8s/runtime.go await. db.yaml: waits for ~/statbus/sb, then start-postgres; startupProbe pg_isready 10s x 90. Retries: one site from nothing on each box (17:14) and a 4-run flux loop (tmp/k8s-walk-0wf7wx/diag-loop-flux-*) to catch db-0's log when it happens.

## Depends on

## Acceptance
- [x] A site from nothing whose db-0 stays not ready past the 2 min start Timeout but is ready within the 4 min total (simulated in a Go test of the k8s install's db start) installs without the upgrader container restarting
- [x] db-0's boot is recorded in 4 sites from nothing on a box: the timeout did not reproduce, and its cause is recorded as unobserved

## Notes

check 2: 2026-12-05 17:14-17:31 on the boxes: 1 site from nothing on argo and 1 + 4 on flux at 45c2029e, all with 0 upgrader restarts; db-0 went not-ready to ready in 25-28 s each flux loop run (tmp/k8s-walk-0wf7wx/diag-loop-flux-{1..4}.pods.log, diag-firststart-*). The 16:53 timeout did not reproduce, so its cause is not observed; the only record is the previous container log tmp/k8s-walk-0wf7wx/flux-upgrader-restart-previous-1700.log (db-0 0/1 ready for 92 s inside the 2 min budget). Acceptance 1 (budget parity with the server's compose-up + 60 s health) stands on its own.


check 1: 7b1f2732a: Desired.HealthyWithin; Kubernetes's start waits Timeout+HealthyWithin, the server's up -d plus health wait. The pod's install calls EnsureDBUpWithin(servicesDBHealthyBudget=2m), the server install's fresh-db budget, so a db-0 not ready past the 2 min start Timeout still installs (4 min total). TestGitRuntimeStartWaitsHealthyWithinForASlowBoot (scaled: db held not ready 1 s, Timeout 300 ms, HealthyWithin 3 s): red without the sum with the box's own text 'switch db on at aaaa1111: not applied within 300ms (last: db: 0/1 ready)' (tmp/eqhs2j-red.log), green with it; TestStartAndPullCallersKeepTheirErrors pins EnsureDBUp 60 s and the install's 2 min. go test ./... green.
Jørgen H. Fjeld set review_by hibiscus here at 2026-12-18T02:38:51-05:00 (commit c2370e1c32b2 "hug task review eqhs2j"); the board had (nothing); kept (nothing)
Jørgen H. Fjeld set review_since 2026-12-18T02:38 here at 2026-12-18T02:38:51-05:00 (commit c2370e1c32b2 "hug task review eqhs2j"); the board had (nothing); kept (nothing)
Reflection (open, 2026-12-18, snail): The hug rule that requests reach the coordinator's live session left a gap: rabbit's review request went undelivered, and so did hibiscus's answer, for 15 hours, because rabbit's session was closed and my live session sits in another checkout. Nothing told me to check hug task show for undelivered answers after a session change. hibiscus's DM is what surfaced it.
## History
- 2026-12-17T19:43 todo -> doing/active (take)
- 2026-12-17T19:43 doing/active -> doing/review (review: snail ticked the last own check)
- 2026-12-17T19:43 review 1 not delivered to rabbit: no jcode session named rabbit works in /Users/jhf/ssb/statbus_c
- 2026-12-18T02:34 answered review, by hibiscus, for snail (doing/review -> doing/active):
  > review by rabbit
  looks right: Go test red then green with the box's own text, the 2 min fresh-db budget matches the server install, and 4 sites from nothing did not reproduce it, recorded as unobserved (hibiscus, for rabbit, whose session is closed)
- 2026-12-18T02:34 answer 1 not delivered to snail: snail's jcode session session_snail_1793046945395_62cadaf04c13733c is closed; snail's session session_snail_1796121180416_df38626c810eae9b in /Users/jhf/ssb/statbus works in another repository, which never gets the board's items
- 2026-12-18T04:12 snail read the answer: hug task set eqhs2j
- 2026-12-18T04:12 outcome 1 not delivered to hibiscus: no jcode session named hibiscus works in /Users/jhf/ssb/statbus_c; hibiscus's session session_hibiscus_1793348926173_ffff8733f4ad20e1 in /Users/jhf/ssb/statbus works in another repository, which never gets the board's items
- 2026-12-18T04:12 doing/active -> done (done); was doing_since: 2026-12-17T19:43
