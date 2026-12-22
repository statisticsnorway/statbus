---
id: "yq5tr6"
title: 'Retire the db-seed branch: the seed ships as the statbus-seed image'
state: "doing"
assignee: []
updated_date: '2026-11-07T16:39:00Z'
labels: []
rank: "00000000002h"
dependencies: []
type: "chore"
origin: "backlog:STATBUS-553"
aliases: ["STATBUS-553"]
backlog_type: "chore"
created: "2026-10-30T23:21:00Z"
updated: "2026-11-07T16:39:00Z"
stage: "asked"
doing_since: "2026-11-18T00:28"
asked_what: "**Which StatBus version does Albania run?**\n\nSSB cannot reach their installation, so only you can find out. Two things wait for it: deleting the retired db-seed branch (this ticket) and dropping the recovery for servers wedged by a very old version (5g93bt, next question).\n- **A. v2026.11.0 or later:** I delete origin/db-seed, the local branch and the statbus-db-seed worktree.\n- **B. An older version:** the branch stays until they upgrade.\n- **C. Not known yet:** give a date, and I ask again then."
asked_for: "jhf"
asked_since: "2026-12-22T14:19"
asked_by: "hibiscus"
asked_check: "3"
---

## Goal
Nothing points at the retired db-seed branch, so the statbus-seed image is the seed's only delivery path.

## Purpose
A retired branch still named in a box's fetch configuration breaks that box's upgrade check once the branch is deleted, so every reference goes before the branch does.

## Principle
Drop the reference first, release it so every box normalizes, and only then delete the branch: a box still carrying the db-seed line would stop discovering upgrades if the branch went first.

## Relevant details
The seed ships as ghcr.io/.../statbus-seed:<commit> (doc/DEVELOPMENT.md:347), which replaced the db-seed branch; origin/db-seed was last updated 2026-05-26. 14ecf9e42 removed the branch from CanonicalRefspecs (check 1). Still left over: the branch itself, local and on origin, and the worktree /Users/jhf/ssb/statbus-db-seed. Installed boxes carry the old line in remote.origin.fetch until NormalizeRefspecs rewrites it on install or upgrade. Every box SSB can reach runs a release containing 14ecf9e42 (./cloud.sh status 2026-11-17); Albania runs a private installation SSB cannot reach, so its version comes from the owner (asked via Erik 2026-11-19).

## Acceptance
- [x] CanonicalRefspecs is the branch wildcard only, and NormalizeRefspecs rewrites a box carrying the old db-seed line to that wildcard (TestNormalizeRemovesRetiredSeedBranchRefspec)
- [x] No code, CI or doc reads the db-seed branch; only tests name it, as old state to remove
- [ ] [Owner] Confirms in the notes that every box runs a stable release containing 14ecf9e42 (v2026.11.0 or later): SSB's boxes as ./cloud.sh status reports them, and Albania's private installation by its own answer. v2026.11.0 or later lets check 4 go ahead; an older version keeps the branch until it upgrades
- [ ] Then origin/db-seed, the local db-seed branch and the /Users/jhf/ssb/statbus-db-seed worktree are deleted, and a fetch on a box afterwards succeeds

## Requests
- 2026-11-20T13:21 request 1 by jhf:
  I think this task is actually waiting for a condition and it should maybe be an ask me and I think there's support for saying wait until a date and then ask me in HugNow so that would be the way to set it and also fix the linting on this task.
  resolved 2026-11-20T13:22 by hibiscus:
    Done: the task now asks you on 2026-11-27 (hug task ask --after) whether Albania runs v2026.11.0 or later (check 3, now an [Owner] check); until then it waits on that date and is out of everyone's lists. Lint fixed (goal is one sentence; details and purpose tidied); hug task lint yq5tr6 reports no findings.

## Questions
- 2026-12-22T14:19 question 1 by hibiscus to jhf (check 3):
  **Which StatBus version does Albania run?**
  
  SSB cannot reach their installation, so only you can find out. Two things wait for it: deleting the retired db-seed branch (this ticket) and dropping the recovery for servers wedged by a very old version (5g93bt, next question).
  - **A. v2026.11.0 or later:** I delete origin/db-seed, the local branch and the statbus-db-seed worktree.
  - **B. An older version:** the branch stays until they upgrade.
  - **C. Not known yet:** give a date, and I ask again then.

## Notes
Grounding 2026-10-31: the branch has been retired since 9ee422652 (2026-06-02, 'the image is the sole seed source'). It was still named in CanonicalRefspecs, which every install and upgrade writes to remote.origin.fetch; the upgrade check runs git fetch with that config. Reproduced in a scratch repo: with the line present and the branch absent, fetch fails with 'couldn't find remote ref refs/heads/db-seed' (exit 128); with the wildcard only, fetch succeeds. So the order is fixed, the same as STATBUS-248: (1) drop the line (done), (2) release it so boxes normalize, (3) only then delete the branch. Done in 14ecf9e42: red tmp/553-red.log (the new test fails on the old list), green tmp/553-green.log (go test ./internal/upgrade ok, go test ./cmd refspec ok, go build ok). Stale comments corrected in .gitignore, install.sh, cli/cmd/seed.go and install-recovery scenario 5; rg check in tmp/553-rg.log. REMAINING, after release: once the stable release that includes 14ecf9e42 is installed on every box, delete the branch and the worktree (AC #3, #4). Do not delete earlier, because boxes still carrying the line would stop discovering upgrades.

CI: Go Test 41150713984 success on 14ecf9e42. rabbit confirmed: goes into rc.04; rabbit pings when a stable containing it is on every box, then AC #3/#4.

14ecf9e42 is in v2026.10.6-rc.04 (tag at bdfbfe1f5). AC #3 waits for the stable release built from it to be installed on every box.

rc.04 failed its gate (STATBUS-382, unrelated). 14ecf9e42 is in v2026.10.6-rc.05 (tag at b6164e846). AC #3 waits for the stable release built from that line to be installed on every box.

2026-11-02 owner: parked until the next stable release has propagated to every box; then delete origin/db-seed, the local branch and the statbus-db-seed worktree (AC 3, 4).

2026-11-07: v2026.11.1 stable published (contains 14ecf9e42). dev took rc.22 (same commit); no (rune) upgraded to rc.22 = 3282c0af7 at 16:35 UTC. AC3 waits for gh, et, jo, ua (./cloud.sh install, needs owner OK) and the stable followers (demo, ug, ma, mw) to report v2026.11.1.

2026-11-17: stable releases v2026.11.0 through v2026.11.3 all contain 14ecf9e42; origin/db-seed and the statbus-db-seed worktree still exist (920523262).

2026-11-17 13:39 owner: Albania runs a private installation with no SSB access, outside cloud.sh. Check 3 also needs its version; the owner has asked them. Branch deletion (check 4) waits for their answer.

2026-11-17 23:27 WAITING FOR ALBANIA'S VERSION. Status: check 3 is met for every box SSB can see (./cloud.sh status 2026-11-17 11:48: dev, demo, et, jo, ma, ug, no on v2026.11.4; mw, ua, gh on v2026.11.3; both contain 14ecf9e42). Albania runs a private installation SSB cannot reach; the owner asked them for their version and will ping again on 2026-11-18. Next: if Albania runs v2026.11.0 or later, tick check 3, then delete origin/db-seed, the local db-seed branch and the /Users/jhf/ssb/statbus-db-seed worktree, and confirm a fetch on a box (check 4). If older, keep the branch until they upgrade. Once telemetry (6d20t9) ships, this kind of check reads from the receiver instead.


Jørgen H. Fjeld set asked_since 2026-11-27T00:05 here at 2026-11-27T00:05:28+01:00 (commit a48d3174c28a "hug task wake: yq5tr6 (the date came)"); the board had 2026-11-27T00:00; kept 2026-11-27T00:00
Jørgen H. Fjeld set asked_since 2026-11-27T00:40 here at 2026-11-27T00:40:11+01:00 (commit 5b97faf0ba51 "hug task wake: yq5tr6 (the date came)"); the board had 2026-11-27T00:00; kept 2026-11-27T00:00
Jørgen H. Fjeld set asked_since 2026-11-27T10:12 here at 2026-11-27T10:12:44+01:00 (commit 720ec5ac4ee0 "hug task wake: yq5tr6 (the date came)"); the board had 2026-11-27T00:00; kept 2026-11-27T00:00
## History
- 2026-11-18T00:27 doing -> todo/ready (give back)
- 2026-11-18T00:28 todo/ready -> doing/active (take)
- 2026-11-18T00:28 doing/active -> doing/waiting (wait)
- 2026-11-18T11:39 doing/waiting -> doing/asked (hug upgrade, 41hhgn: a question to a person is its own stage)
- 2026-11-18T17:51 answered asked, by jhf, for hibiscus (doing/asked -> doing/active):
  > Albania's StatBus version: the owner asks them (again 2026-11-18); v2026.11.0 or later lets check 3 be ticked and the branch go
  Albania has not upgraded yet. I've asked via my boss Erik If they can do it, and I'm waiting for that, maybe during the next days
- 2026-11-18T17:51 answer 1 not delivered: no coordinator set (hug task coordinator NAME)
- 2026-11-20T13:21 request 1 by jhf
- 2026-11-20T13:21 request 1 delivered to hibiscus (session_hibiscus_1793348926173_ffff8733f4ad20e1)
- 2026-11-20T13:21 request 1 acknowledged by hibiscus
- 2026-11-20T13:22 hibiscus read the answer: hug task set yq5tr6
- 2026-11-20T13:22 request 1 in progress by hibiscus: hug task set yq5tr6
- 2026-11-20T13:22 doing/active -> doing/waiting (ask jhf after 2026-11-27)
- 2026-11-20T13:22 resolved request 1 by hibiscus
- 2026-11-27T00:00 doing/waiting -> doing/asked (woke: the date 2026-11-27 has come, asked jhf); was waiting_ask_check: 3; waiting_ask_for: jhf; waiting_ask_what: Has Albania confirmed its StatBus version? If it is v2026.11.0 or later, tick check 3 (then I delete origin/db-seed, the local branch and the statbus-db-seed worktree, check 4); if not yet, answer with when to ask again.; waiting_asked_by: hibiscus; waiting_on: the date 2026-11-27, then ask jhf; waiting_since: 2026-11-20T13:22; waiting_until: 2026-11-27
- 2026-11-27T00:05 doing/waiting -> doing/asked (woke: the date 2026-11-27 has come, asked jhf); was waiting_ask_check: 3; waiting_ask_for: jhf; waiting_ask_what: Has Albania confirmed its StatBus version? If it is v2026.11.0 or later, tick check 3 (then I delete origin/db-seed, the local branch and the statbus-db-seed worktree, check 4); if not yet, answer with when to ask again.; waiting_asked_by: hibiscus; waiting_on: the date 2026-11-27, then ask jhf; waiting_since: 2026-11-20T13:22; waiting_until: 2026-11-27
- 2026-11-27T00:40 doing/waiting -> doing/asked (woke: the date 2026-11-27 has come, asked jhf); was waiting_ask_check: 3; waiting_ask_for: jhf; waiting_ask_what: Has Albania confirmed its StatBus version? If it is v2026.11.0 or later, tick check 3 (then I delete origin/db-seed, the local branch and the statbus-db-seed worktree, check 4); if not yet, answer with when to ask again.; waiting_asked_by: hibiscus; waiting_on: the date 2026-11-27, then ask jhf; waiting_since: 2026-11-20T13:22; waiting_until: 2026-11-27
- 2026-11-27T10:12 doing/waiting -> doing/asked (woke: the date 2026-11-27 has come, asked jhf); was waiting_ask_check: 3; waiting_ask_for: jhf; waiting_ask_what: Has Albania confirmed its StatBus version? If it is v2026.11.0 or later, tick check 3 (then I delete origin/db-seed, the local branch and the statbus-db-seed worktree, check 4); if not yet, answer with when to ask again.; waiting_asked_by: hibiscus; waiting_on: the date 2026-11-27, then ask jhf; waiting_since: 2026-11-20T13:22; waiting_until: 2026-11-27
- 2026-12-22T14:19 answered asked (check 3), by hibiscus, for hibiscus (doing/asked -> doing/active):
  > Has Albania confirmed its StatBus version? If it is v2026.11.0 or later, tick check 3 (then I delete origin/db-seed, the local branch and the statbus-db-seed worktree, check 4); if not yet, answer with when to ask again.
  Asked again below by hibiscus: hug tui lists questions by when they were asked, and this puts them in review order.
- 2026-12-22T14:19 doing/active -> doing/asked (ask)
