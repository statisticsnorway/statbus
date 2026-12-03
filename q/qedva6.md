---
id: qedva6
title: "Manual guests on the LXD fleet host are stopped between steps"
state: "done"
type: feature
priority: ""
assignee: ["kestrel"]
labels: []
group: ""
rank: "zzzzzzzzzzxq"
created: 2026-12-03
updated: 2026-12-03
model: "claude-opus-5-5"
branch: "pipeline-fixes"
worktree: "/Users/jhf/ssb/statbus_k"
done_at: "2026-12-03T14:43"
---

## Goal
Anyone running a hand-made guest on the shared LXD fleet host knows that a RUNNING guest blocks every fleet run, and stops it between steps.

## Purpose
On 2026-12-03 a running repro guest (ayq66p-initdb-0451) made fleet 47036586201 wait 20 minutes in drain and fail: ops/lxd-fleet/fleet-busy.sh counts any RUNNING guest not named for the candidate as another candidate. Nothing in the host docs said so.

## Principle
Document the rule where people read before using the host, at the definition (fleet-busy.sh comment already states it); do not loosen fleet-busy.sh, which correctly refuses to share the host.

## Details
ops/lxd-fleet/fleet-busy.sh lines 6-7 and 24-28. Stopped guests do not block; their disk still counts toward the pool floor (20 GiB). Candidate docs: test/install-recovery/README.md, ops/lxd-fleet README if any.

## Depends on

## Acceptance
- [x] The LXD fleet host guide states that a running guest not named for the candidate blocks fleet runs, and to stop or delete manual guests between steps

## Notes


check 1: 2630627b7: test/install-recovery/README.md (Cost and prerequisites, read before using the host) states running non-candidate, non-manual-* guests block fleet drain 20 min, use guest.sh, stop between steps, delete when done; stopped still count toward pool floor
landed 2630627 on master 2026-12-03: doc: a running guest not named for the candidate blocks fleet runs (qedva6)
## History
- 2026-12-03T14:43 todo -> doing/active (take with ey4h3k)
- 2026-12-03T14:43 doing/active -> done (done); was doing_since: 2026-12-03T14:43; doing_with: ey4h3k
