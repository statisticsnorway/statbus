---
id: e4wpqz
title: "Manual VM recovery runner fails hardening: SERVER_FQDN unset"
state: "done"
type: feature
priority: ""
assignee: ["snail"]
labels: []
group: ""
rank: "zzzzzzzzzzv8"
created: 2026-12-02
updated: 2026-12-02
model: "claude-opus-5-5"
branch: "feat/k8s-prototype"
worktree: "/Users/jhf/ssb/statbus_c"
done_at: "2026-12-02T05:12"
---

## Goal
./dev.sh test-install-recovery provisions a VM that passes hardening and reaches the scenario.

## Purpose
The manual runner is the way to run one recovery scenario against a branch; it stops before StatBus is touched.

## Principle
The harness writes the setup answers the setup script requires; the setup script's refusal stays.

## Details
Seen 2026-12-02 (snail, task 3rpv14) on scenario 5-install-seed-on-populated: setup-ubuntu refuses 'This server does not know its own full name ... SERVER_FQDN is not set' (b89b0782f added the requirement). test/install-recovery/lib/vm-bootstrap.sh:937 writes /root/.setup-ubuntu.env with ADMIN_EMAIL and GITHUB_USERS only. Log: tmp/install-recovery-seed-on-populated-branch.log in ../statbus_c.

## Depends on

## Acceptance
- [x] ./dev.sh test-install-recovery 5-install-seed-on-populated passes hardening on a fresh VM (log shows the scenario's install stage)

## Notes


check 1: Rerun 04:39 on a fresh VM passed hardening (SERVER_FQDN from HARNESS_SITE_DOMAIN, d5f9614): log tmp/install-recovery-seed-on-populated-branch.log reaches '── initial install at v2026.12.0 ──' and the populate stage
Moved to master as bb6eae09d (owner 19:15; same diff as d5f9614). For hibiscus: master's manual VM runner passes hardening again.
landed bb6eae0 on master 2026-12-02: test/install-recovery: the manual VM runner gives hardening SERVER_FQDN (e4wpqz)
## History
- 2026-12-02T04:38 todo -> doing/active (take)
- 2026-12-02T04:56 doing/active -> doing/review (review: snail ticked the last own check)
- 2026-12-02T04:56 review 1 delivered to rabbit (session_rabbit_1788255452439_e2c96135756f0328)
- 2026-12-02T04:56 review 1 acknowledged by rabbit
- 2026-12-02T05:12 doing/review -> done (done); was doing_since: 2026-12-02T04:38; review_by: rabbit; review_since: 2026-12-02T04:56
