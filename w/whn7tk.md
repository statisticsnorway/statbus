---
id: whn7tk
title: "Disabling a statistical variable fails on no.statbus.org"
state: todo
type: bug
priority: "medium"
assignee: []
labels: []
rank: "zzzzzq"
created: 2026-11-21
updated: 2026-11-21
---

## Goal
An administrator on Norway can disable turnover or stat_ident in Admin, Statistical variables, as works on demo.

## Purpose
Erik (Slack 2026-11-11 13:38): on no.statbus.org only, saving Enabled off for Turnover (and stat_ident) in the edit dialog does not take; on demo it works. Norway has about 3M statistical units.

## Principle
Every failure is diagnosed: a save that does not take shows its error to the user.

## Relevant details
Likely the regeneration a variable change triggers is too slow on Norway's size and times out (yq9mws: the change should return at once and the worker regenerates). Not reproduced yet; the error the dialog got is unknown.

## Depends on

## Acceptance
- [ ] ~~[Owner] Reproduces on Norway or allows a read-only check of its logs; the error and its cause are recorded here~~ (not relevant: Owner 2026-12-19: the save most likely did take, slowly, with no sign it was running; admin dialogs show Saving… and the server's error since 5fe1d9118 (2026-11-11, in v2026.11.4), so no separate reproduction is needed, hibiscus, 2026-12-19)
- [ ] After the fix, disabling turnover on Norway takes effect and the dialog shows it; the result is recorded here

## Requests
- 2026-12-19T14:01 request 1 by jhf:
  I'm guessing the problem here was that we didn't have the spinner and thus, someone believed it didn't save, but it was actually saving and suddenly updated. So I think the spinner we have done. We have implemented has resolved this issue.
  resolved 2026-12-19T14:02 by hibiscus:
    Agreed. Admin dialogs show Saving… and the server's error since 5fe1d9118 (2026-11-11, in v2026.11.4), the day of Erik's report. Check 1 (reproduce on Norway) is struck with that reason; the save's slowness itself stays with yq9mws. Left is check 2, yours: disable turnover on Norway, see Saving…, then the change; ticking it closes the task.

## Notes


Owner 2026-12-19 (request 1): the cause was a slow save with no visible progress, which looked like it did not take. Fixed by 5fe1d9118 (admin dialogs show Saving… while a save runs, and the server's error when it fails), released in v2026.11.4. The slowness itself (8.6-13.3 s per save on Norway) is yq9mws. Left: check 2, the owner disabling turnover on Norway and seeing it take.
## History
- 2026-12-19T14:01 request 1 by jhf
- 2026-12-19T14:01 request 1 delivered to hibiscus (session_hibiscus_1793348926173_ffff8733f4ad20e1): jcode daemon 87753 at /Users/jhf/ssb/.jcode/runtime/jcode.sock
- 2026-12-19T14:02 request 1 acknowledged by hibiscus
- 2026-12-19T14:02 request 1 in progress by hibiscus: hug task strike whn7tk 1
- 2026-12-19T14:02 resolved request 1 by hibiscus
