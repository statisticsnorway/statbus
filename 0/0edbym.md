---
id: 0edbym
title: "k8s: statbus-upgrader released with every release, by digest"
state: "doing"
type: feature
priority: ""
assignee: ["snail"]
labels: []
rank: "zzzzzzzzzzzm"
created: 2026-12-17
updated: 2026-12-17
parent: "3rpv14"
doing_since: "2026-12-18T01:50"
stage: "active"
model: "claude-opus-5-5"
branch: "feat/k8s-prototype"
worktree: "/Users/jhf/ssb/statbus_c"
---

## Goal
Every release publishes statbus-upgrader; an upgrade moves the site to that release's frame by digest, restarting only if it changed

## Purpose
The frame's OS packages get patched with each release, with one cadence and nothing besides releases changing the upgrader pod

## Principle
Releases only, like every other image: no self-upgrade, no moving tag, no frame version of its own; the frame runs only with its own release

## Details
Owner decision 2026-12-17: only official releases carry the frame, and we release regularly; no self-upgrade, no moving tag, no separate frame version or cadence. CI publishes statbus-upgrader with every release like the other images. The site values name it by digest, so a release whose frame is unchanged leaves the pod alone; that needs a stable digest for an unchanged frame (layer cache, fixed SOURCE_DATE_EPOCH, identical supervisor binary). The upgrade's last step moves the site to the release's frame when the digest differs: one upgrader pod restart. OS patches reach the frame with the next release, including nkwh50's scheduled security releases. A frame runs only with the release it came with, so the supervisor needs no compatibility with other sb versions. At air-gap level 2 the frame is one more image of the release set. Replaces the frame's own version tag (doc/design/k8s-host-pod.md Names).

## Depends on

## Acceptance
- [ ] An upgrade to a release with a newer frame version leaves the upgrader pod on the new frame image, proven on argo and flux
- [ ] A release whose frame did not change publishes statbus-upgrader with the previous release's digest, and an upgrade to it leaves the upgrader pod running
- [ ] The site values name statbus-upgrader by digest, written by the upgrade, with no frame version of its own left in chart, values or CI

## Notes

Check 1's 'newer frame version' now means a different digest (owner decision 13:05, see Details).


411ab0070 pushed: upgraderDigest in chart/values, seal writes it, Runtime SettleUpgrader as the upgrade's last finishing step (normal and flagless-recovery completion), reproducible frame build in images.yaml (SOURCE_DATE_EPOCH=0, rewrite-timestamp, no provenance, no-cache), Dockerfile drops apt logs/ldconfig cache, empties shadow lastchg, -buildid=; version-tag job, STATBUS_UPGRADER_VERSION, upgrader.version removed; release check + manifest include statbus-upgrader. Local: two no-cache builds equal digest; unlinked imported-package change keeps digest. Unit test red/green, selftest 23/23 with frame-same/stale/restart (red with old run.sh). Next: CI, fixtures (new 'frame' fixture), gates on argo+flux.
## History
- 2026-12-18T01:50 todo -> doing/active (take)
