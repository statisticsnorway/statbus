---
id: e4wpqz
title: "Manual VM recovery runner fails hardening: SERVER_FQDN unset"
state: "doing"
type: feature
priority: ""
assignee: ["snail"]
labels: []
group: ""
rank: "zzzzzzzzzzzz"
created: 2026-12-02
updated: 2026-12-02
doing_since: "2026-12-02T04:38"
stage: "active"
model: "claude-opus-5-5"
branch: "feat/k8s-prototype"
worktree: "/Users/jhf/ssb/statbus_c"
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
- [ ] ./dev.sh test-install-recovery 5-install-seed-on-populated passes hardening on a fresh VM (log shows the scenario's install stage)

## Notes


## History
- 2026-12-02T04:38 todo -> doing/active (take)
