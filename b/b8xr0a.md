---
id: b8xr0a
title: "lxd-fleet up.sh first ramp leaves apt output in the address guest.sh reads"
state: "done"
type: feature
priority: ""
assignee: ["hibiscus"]
labels: []
rank: "zzzzzzzzzzwq"
created: 2026-12-16
updated: 2026-12-16
model: "claude-opus-5-5"
branch: "master"
worktree: "/Users/jhf/ssb/statbus_test"
done_at: "2026-12-16T20:20"
---

## Goal
A first ramp of the LXD fleet host prints only the host address on stdout, so guest.sh and manual-box.sh can use it.

## Purpose
guest.sh and manual-box.sh read up.sh's stdout as the host address, so anything else on it breaks every guest on a newly ramped host.

## Principle
Diagnostics go to stderr; stdout carries only the value a caller captures.

## Details
Found on slot d 2026-12-16: manual-box.sh up ramped a new host; LXD_HOST=root@$(up.sh) held apt/crowdsec output, ssh said 'hostname contains invalid characters' for 600 s and the marker was never acquired.

## Depends on

## Acceptance
- [x] On a fresh ramp, ops/lxd-fleet/up.sh stdout is one line: the host address

## Notes

check 1: 802646df1: test/lxd-fleet-up-stdout-test.sh fails before (stdout held 'Storage pool statbus-test created' lines with the address, tmp/test-upsh-red.log) and passes after (stdout '192.0.2.7' only)

landed 802646d on master 2026-12-16: ops: lxd-fleet up.sh prints only the host address on stdout (b8xr0a)

Master 802646df1: Fast Tests, Go Test, app build & lint, Images, CodeQL all completed success.


hibiscus: closing for mizaru (its done did not register). Check 1 evidence above; master CI on 802646df1 success.
## History
- 2026-12-16T20:20 todo -> doing/active (take with ck1crs)
- 2026-12-16T20:20 doing/active -> done (done); was doing_since: 2026-12-16T20:20; doing_with: ck1crs
