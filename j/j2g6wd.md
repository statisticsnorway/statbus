---
id: j2g6wd
title: "Lint every open task once hug stops linting done tasks"
state: "done"
type: chore
priority: "low"
assignee: ["snail"]
labels: []
rank: "00000000001h"
created: 2026-11-18
updated: 2026-11-18
model: "claude-opus-5-5"
branch: "feat/k8s-prototype"
worktree: "/Users/jhf/ssb/statbus_c"
done_at: "2026-12-18T01:49"
---

## Goal
hug task lint reports no findings on any open task, except tasks another agent has taken, which are named in the notes.

## Purpose
Lint findings on open tasks hide the ones that matter: a task missing its goal or acceptance cannot be worked or checked.

## Principle
Fix the open tasks one by one, with the owner where a task needs his design. Tasks another agent has taken are theirs to fix. Done tasks are left as they are.

## Relevant details
Installed: hug v0.7.84; hug upgrade reports nothing pending (applied 2026-11-19), hug setup is all green, and the owner upgrades hug continuously, so each release's lint rules apply to the open board. Since v0.7.53 hug lints open tasks only. Open tasks with findings 2026-11-19: 43 (82 missing-section, 30 long-title, 4 missing-goal, 2 no-acceptance, 1 wait-on-person, 1 doing-idle). Check with: hug task lint, hug task lint <id>, hug task lint --code CODE. Order (owner 2026-11-19): after the feature tickets m6mnnw, e1z8va, 64ae2w, z2qt08, 2gpcs7 and xhxnsy.

## Depends on

## Acceptance
- [x] [Owner] Decides whether to run hug upgrade --apply; the answer is recorded in the notes. Yes: run it, which moves the waits of yq5tr6, ezp3h0, mtw92d and hmgadt to asked and changes the memory hooks in the other projects' .jcode/config.toml, then re-lint. No: fix yq5tr6's old-layout field by hand and leave Rabbit's tasks to him.
- [x] With hug v0.7.53 or later installed, hug task lint reports no findings on done or dropped tasks
- [x] hug task lint reports no findings on any open task, except tasks another agent has taken, which are named in the notes

## Requests
- 2026-11-19T16:28 request 1 by jhf:
  Please, we upgrade continuously. Run the upgrade for the love of all that is good, right?
  resolved 2026-11-19T16:30 by hibiscus:
    Ran it: hug upgrade --apply (v0.7.84; hooks and MCP entries everywhere now run hug, nothing left pending), and AGENTS.md/CLAUDE.md took this hug's Tasks section (68973051e), so hug setup is all green. From now on I apply hug upgrades as they come, without asking. Check 3 (lint every open task: 43 tasks with findings) is still open and queued after the feature tickets.

## Notes


2026-11-18 02:55 hug v0.7.53 is installed now. hug task lint: g71vzm, q8604t, 89f3jm, ma6jcm, sdxbdr, xz3jej have no findings; yq5tr6 and ezp3h0 report old-layout waiting_for (ezp3h0 also branch-gone, it is Rabbit's). hug upgrade (preview) would move 4 waits to asked (yq5tr6, ezp3h0, mtw92d, hmgadt) and drop j2g6wd's own waiting_for, and would also change the memory hooks in other projects' .jcode/config.toml (GenderedGames, Brovs, seid, truth_tribe_and_treasure, ssb). Not applied overnight because it rewrites Rabbit's tasks and other repos' config; the owner decides whether to run hug upgrade --apply.
2026-11-18 02:56 tasks another agent has taken, left to them: Rabbit's 00rnq5, nst6hb, hmgadt, senzch, ezp3h0, 89f3jm (hmgadt and ezp3h0 are in hug upgrade's list). The tap name veridit/tap/hug is right (brew info: stable 0.7.54, newer than the 0.7.53 installed).
2026-11-18 02:57 check 2 observed with hug v0.7.53: hug task lint reports 143 findings on 50 tasks, every one of them open (64 tasks are todo or doing); none of the done or dropped tasks is among them (tmp/hug/linted-ids.txt compared with every file whose state is done or dropped). The board-wide findings to work through: 8 missing-goal, 5 old-layout, 3 branch-gone, 94 missing-section, 31 long-title, 2 no-acceptance.
2026-11-19 16:29 owner (request 1): upgrade continuously, without asking. Done: hug upgrade --apply --machine (hug v0.7.84; hooks and MCP entries in ~/.jcode, ~/.claude and five project .jcode/config.toml now run hug, backups *.bak-hug-upgrade; board layout and tasks had nothing to do); hug upgrade now reports nothing to do. hug setup's last open step, the agent instructions, done in 68973051e (AGENTS.md and CLAUDE.md take v0.7.84's Tasks section verbatim). Coordinator set to hibiscus earlier today. Check 3 (lint every open task) remains: 43 open tasks, findings 82 missing-section, 30 long-title, 4 missing-goal, 2 no-acceptance, 1 wait-on-person, 1 doing-idle.
2026-11-19 16:30 back to todo: queued after the feature tickets the owner asked to land first (m6mnnw is doing); the upgrade wait is over.
2026-11-22 22:25 resumed (z2qt08 waits on the owner's approvals). Board 166 findings on 52 open tasks. Not mine to fix: senzch (rabbit), k5q120 and qtx2xm (rabbit), 5g93bt (architect). Fixed so far, each with no findings after: 2gpcs7, xhxnsy (mine), 52ja31, 217dx5, 6d20t9, kvbebr, r39dqb, rws25b: goals shortened to one sentence, the former goal kept at the top of Details (tmp/hug/j2g6wd-goal.sh, which checks the old text survives). 5vxfjm's doing-idle cleared by a real note (parked behind z2qt08). Next: the tasks also missing Purpose/Principle, written from each task's own text.
2026-11-22 22:31 lint pass: board findings 166 -> 23 (hug task lint). Fixed (no findings now, each via tmp/hug/j2g6wd-split.sh or -goal.sh, which keep the former Goal verbatim at the top of Details and fail if it is lost): 2gpcs7, xhxnsy, 52ja31, 217dx5, 6d20t9, kvbebr, r39dqb, rws25b, 08n010, 10wcf9, 44rnw3, 5g6zan, 5hgwtd, 5k9m79, 6vdf1a, 7fycbk, 9vpx9v, b01kp0, d7emh9, d96y7q, e334k3, f18vee, fct728, g5dte8, h5rmvt, htk7ze, jkx64j, jz84kz, m56t1p, nqdn7e, n5m4d5, pt0g17, yq9mws, q7a2dg, rd9kpg, sf7ghq, w0sg6y, xc0qyq, xnep55, yregpz, yrp486, yrwba5, zm58yb, zykxb7; 5vxfjm's doing-idle cleared. Left by rule: another agent's tasks qtx2xm, k5q120, senzch (rabbit), 5g93bt (architect). Left for the owner (asked, one question each): y9jbvp (rc.03, likely obsolete), rkfa4j and wn4xaa (no acceptance: await his ruling). Not touched: acceptance checks the reviewer suggested rewriting (their meaning is each task owner's); pt0g17's checks still ask for concurrency the owner rejected (noted on pt0g17).
2026-11-28 23:04 lint with hug v0.7.118: 26 findings on 18 tasks. Most are stale-owner on doing tasks (15): hug sees no live harness session for jcode agents (hibiscus, rabbit), so every task a jcode agent has taken is flagged; retaking ppvxg2 did not clear it. That is hug's session detection, not the tasks. Others' tasks: qtx2xm (rabbit, missing Goal/Purpose/Principle), 5g93bt (architect: long title and Goal, missing Purpose/Principle), f2gx3m (rabbit), qjy2eg and 1tx1ed (opus-a: branch gone). Mine: 5necw2 shipped-not-done is a false lead (the shipped commit e52d181 was the UN centre side job; checks 1-3 are the task's real work, still open).
check 3: hug task lint 2026-12-18 06:49: 2 findings on the whole board, both on tasks another agent has taken: whejy4 and xf3v06 (kestrel, branch-gone: pipeline-fixes is deleted while both are doing). They are kestrel's to close or move. Every other open task has no findings.
Reflection (open, 2026-12-18, snail): nothing: the open board was already clean except two of another agent's tasks, which the principle leaves to that agent.
## History
- 2026-11-18T00:40 todo -> doing/active (take)
- 2026-11-18T00:40 doing/active -> doing/waiting (wait)
- 2026-11-18T11:39 waiting_for jhf removed by hug upgrade (it asks nothing: no '?', no check named, no request such as approve; the wait stays, 41hhgn)
- 2026-11-19T16:28 request 1 by jhf
- 2026-11-19T16:28 request 1 delivered to hibiscus (session_hibiscus_1793348926173_ffff8733f4ad20e1)
- 2026-11-19T16:28 request 1 acknowledged by hibiscus
- 2026-11-19T16:30 request 1 in progress by hibiscus: hug task note j2g6wd "2026-11-19 16:29 owner (request 1): upgrade continuously, without asking. Done: hug upgrade --apply --machine (hug v0.7…"
- 2026-11-19T16:30 resolved request 1 by hibiscus
- 2026-11-19T16:30 doing/waiting -> todo/ready (give back; was assignee: hibiscus); was doing_since: 2026-11-18T00:40; waiting_asked_by: hibiscus; waiting_on: the owner's decision on hug upgrade --apply (hug v0.7.53 is installed); waiting_since: 2026-11-18T00:40
- 2026-11-22T23:23 todo/ready -> doing/active (take with 5vxfjm)
- 2026-11-27T17:04 doing/active -> doing/waiting (wait)
- 2026-12-16T16:10 doing/waiting -> todo/ready (give back; was assignee: hibiscus); was doing_since: 2026-11-22T23:23; doing_with: 5vxfjm; waiting_asked_by: hibiscus; waiting_on: hug still lints done tasks; the owner's walkthrough of today's items comes first (ppvxg2 now); waiting_since: 2026-11-27T17:04
- 2026-12-18T01:49 todo/ready -> doing/active (take)
- 2026-12-18T01:49 doing/active -> doing/review (review: snail ticked the last own check)
- 2026-12-18T01:49 review 1 not delivered to hibiscus: no jcode session named hibiscus works in /Users/jhf/ssb/statbus_c; hibiscus's session session_hibiscus_1793348926173_ffff8733f4ad20e1 in /Users/jhf/ssb/statbus works in another repository, which never gets the board's items
- 2026-12-18T01:49 doing/review -> done (done); was doing_since: 2026-12-18T01:49; review_by: hibiscus; review_since: 2026-12-18T01:49
