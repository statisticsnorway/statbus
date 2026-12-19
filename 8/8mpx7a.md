---
id: 8mpx7a
title: "The test server is secured by setup.sh itself, not a copy"
state: "doing"
type: feature
priority: ""
assignee: ["maple"]
labels: []
rank: "zzzzzzzzzzzq"
created: 2026-12-19
updated: 2026-12-19
doing_since: "2026-12-19T15:57"
stage: "active"
model: "claude-opus-4"
branch: "master"
worktree: "/Users/jhf/ssb/statbus_test"
held_by: ["jcode-8mpx7a","maple"]
---

## Goal
The LXD test server gets its security from setup.sh's own stages, and harden-host.sh is deleted.

## Purpose
Owner 2026-12-19: one source of truth. harden-host.sh is a hand-copied subset of setup.sh's ssh-hardening, auto-updates and security-tools stages, so the two drift and the test server's security never exercises the script operators run.

## Principle
setup.sh gains only the options the test server truly needs, named for what they mean (no automatic reboot; extra firewall rules for the LXD bridge; a wider SSH connection limit), each documented at its definition. No second copy of any stage. Output on the test server reads like the guide's Setup step.

## Details
Today: up.sh runs harden-host.sh once per image and harden-host.sh hash (marker /root/fleet-hardened-<image>-<hash>); it refuses while a guest runs. Every test guest already runs setup.sh --non-interactive in full (ops/lxd-fleet/base.sh), so setup.sh is tested on guests, but not on the host. Host-only needs in harden-host.sh: PermitRootLogin prohibit-password for root key login (setup.sh has the same), MaxStartups 30:30:100 (many CI forks polling), Automatic-Reboot false (forks must not lose their host), ufw allow in on lxdbr0 and route lxdbr0 to egress, only SSH open (setup.sh opens 80, 443, 5432), egress check from a disposable guest. ssh-hardening requires service-account (creates statbus); decide whether the host gets that account or the requirement is relaxed for root-key hosts. Trial on a separate box so CI's server is untouched until merge.

## Depends on

## Acceptance
- [ ] up.sh secures a new test server by running setup.sh --non-interactive --only-stages for the security stages, and harden-host.sh no longer exists
- [ ] The marker that skips repeat runs is keyed on setup.sh's hash, so a change to setup.sh re-secures the test server at its next idle start
- [ ] A fresh trial server (not CI's) comes up with key-only root SSH, MaxStartups 30:30:100, no automatic reboot, CrowdSec active, ufw allowing only SSH plus the LXD bridge, and a guest reaching the internet; the commands and outputs are recorded here
- [ ] Browser Specs and an LXD fleet run pass on master after the change, run IDs recorded

## Notes


## History
- 2026-12-19T15:57 todo -> doing/active (take)
