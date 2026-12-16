---
id: q2bfs4
title: "v2026.12.1 upgrade logs 'column t.queue does not exist' while stopping services"
state: "done"
type: feature
priority: ""
assignee: ["slot-d-worker"]
labels: []
group: ""
rank: "zzzzzzzzzzz8"
created: 2026-12-05
updated: 2026-12-05
model: "claude-opus-5-5"
branch: "upgrade-actor"
worktree: "/Users/jhf/ssb/statbus_d"
done_at: "2026-12-16T19:42"
---

## Goal
Stopping services during an upgrade reads the worker's running work without an error, on every release that ships the reader.

## Purpose
On a guest (manual-ua2, 2026-12-05) upgrading v2026.12.1 to e9672cc1d with ./sb upgrade apply, the v2026.12.1 service logged: 'M 00:12:02   Reading the worker's running work ... failed (continuing): ERROR: column t.queue does not exist (SQLSTATE 42703)'. The upgrade continued, but the operator loses the account of which worker tasks were running when the upgrade stopped them.

## Principle
Find which query reads t.queue and which schema it expects; fix the query or its schema, do not hide the message.

## Details
Version: v2026.12.1 (612bd8ca) binary, schema as installed by v2026.12.1 on a fresh Ubuntu 26.04 guest. Command: ./sb upgrade apply <commit> (service executes). Log line in the row log at tmp/logs (copy in duckling's statbus_d/tmp/ua-shots/run2-*-log.txt).

## Depends on

## Acceptance
- [x] An upgrade from the release that has the fix logs the worker's running work without an SQL error on a guest

## Notes


check 1: guest manual-ua3 (LXD 5.222.129.167), v2026.12.1 -> 7bc13b235 -> f1bc78f4a (probe: failing migration), 2026-12-16: before, row 2 (stopped by v2026.12.1): 'Reading the worker's running work ... failed (continuing): ERROR: column t.queue does not exist (SQLSTATE 42703)'; after, row 3 (stopped by 7bc13b235, has 1de0804d5): 'The worker was idle; the upgrade interrupts no work.', no SQL error. No worker task was processing at that moment; the processing case is covered by s7bczn's livedb test.


Landed on master f8e3c4d2e (td72fg b0eb0e069, 13jcq7 39c76d070+581df2921, ac9968 dcdb6201d+26a71caf7+3f504d0e4, shnvkb f4be9cdfb+fdb835107, re-timestamp to 20261216183000 f8e3c4d2e). Branch fast-tests 49875221449 success (after an Ubuntu mirror-sync rerun); local go test, test 467, app lint/tsc/jest 778, doc/db unchanged.
## History
- 2026-12-16T15:16 todo -> doing/active (take with 13jcq7)
- 2026-12-16T19:42 doing/active -> done (done); was doing_since: 2026-12-16T15:16; doing_with: 13jcq7
