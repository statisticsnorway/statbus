---
id: 0edbym
title: "k8s: statbus-upgrader released with every release, by digest"
state: "done"
type: feature
priority: ""
assignee: ["snail"]
labels: []
rank: "zzzzzzzzzzzm"
created: 2026-12-17
updated: 2026-12-17
parent: "3rpv14"
model: "claude-opus-5-5"
branch: "feat/k8s-prototype"
worktree: "/Users/jhf/ssb/statbus_c"
done_at: "2026-12-18T04:11"
---

## Goal
Every release publishes statbus-upgrader; an upgrade moves the site to that release's frame by digest, restarting only if it changed

## Purpose
The frame's OS packages get patched with each release, with one cadence and nothing besides releases changing the upgrader pod

## Principle
Releases only, like every other image: no self-upgrade, no moving tag, no frame version of its own; the frame runs only with its own release

## Details
Owner decision 2026-12-17: only official releases carry the frame, and we release regularly. CI publishes statbus-upgrader with every release like the other images. The site values name it by digest, so a release whose frame is unchanged leaves the pod alone; that needs a stable digest for an unchanged frame (a reproducible build: fixed SOURCE_DATE_EPOCH, rewritten file times, no attestations, identical supervisor binary). The upgrade's last step moves the site to the release's frame when the digest differs: one upgrader pod restart. OS patches reach the frame with the next release, including nkwh50's scheduled security releases. A frame runs only with the release it came with, so the supervisor needs no compatibility with other sb versions. At air-gap level 2 the frame is one more image of the release set. Replaces the frame's own version tag (doc/design/k8s-host-pod.md Names).

## Depends on

## Acceptance
- [x] An upgrade to a release with a different frame digest leaves the upgrader pod on the new frame image, proven on argo and flux
- [x] A release whose frame did not change publishes statbus-upgrader with the previous release's digest, and an upgrade to it does not restart the upgrader pod (no new pod)
- [x] The site values name statbus-upgrader by digest, written by the upgrade, with no frame version of its own left in chart, values or CI

## Notes


411ab0070 pushed: upgraderDigest in chart/values, seal writes it, Runtime SettleUpgrader as the upgrade's last finishing step (normal and flagless-recovery completion), reproducible frame build in images.yaml (SOURCE_DATE_EPOCH=0, rewrite-timestamp, no provenance, no-cache), Dockerfile drops apt logs/ldconfig cache, empties shadow lastchg, -buildid=; version-tag job, STATBUS_UPGRADER_VERSION, upgrader.version removed; release check + manifest include statbus-upgrader. Local: two no-cache builds equal digest; unlinked imported-package change keeps digest. Unit test red/green, selftest 23/23 with frame-same/stale/restart (red with old run.sh). Next: CI, fixtures (new 'frame' fixture), gates on argo+flux.
check 2 CI evidence: Images runs at 411ab007 and its fixtures, built independently (no-cache) 07:27-07:33, publish one statbus-upgrader index digest sha256:07fdcc5536b9 for 411ab007, 761b2065 (happy), 38ebf21a, 09508667, d81bc311 (amd64 99c2e59dc080, arm64 bb6a7a83f613, the same arm64 digest as the local no-cache build); the frame fixture 201b65a1 (one LABEL) gives sha256:5c80cde16f2b. 99fdbf97 (before: provenance attestations) was 3fe184d51a74. Gates on argo and flux started 07:33 (driver test/k8s/.gates-411ab007.sh): happy-upgrade 761b2065 (frame unchanged, pod must stay) and 201b65a1 (frame changed, pod must move).
check 1: Gates at 411ab007 (driver test/k8s/.gates-411ab007.sh, gate-site 1436aa64), 2026-12-18: happy-upgrade 411ab007->201b65a1 (a frame of its own, digest 5c80cde16f2b) PASS on argo 08:20:48 and flux 08:21:42: 'the upgrader pod moved to 201b65a1's frame 5c80cde16f2b from 07fdcc5536b9'; run.sh asserts the pod ready on the registry's digest of statbus-upgrader:<to> (tmp/k8s-gate/{argo,flux}-happy-upgrade-201b65a1.log). All 20 gates passed.
check 2: CI: independent no-cache Images runs for 411ab007 and fixtures 761b2065, 38ebf21a, 09508667, d81bc311 published one statbus-upgrader digest sha256:07fdcc5536b9 (each arch equal too; arm64 equals the local build). Box: happy-upgrade 411ab007->761b2065 PASS on argo 08:12:27 and flux 08:13:19, 'the upgrader pod stayed on its unchanged frame 07fdcc5536b9' (same pod UID, run.sh). Unit: TestGitRuntimeSettleUpgraderNamesTheVersionsFrameByDigest, unchanged digest makes no commit.
check 3: 411ab0070: chart statbus.upgraderImage is <registry>/statbus-upgrader@<upgraderDigest> (required); sb k8s seal writes upgraderDigest, the upgrade's SettleUpgrader commits it (flux site: values sha256:07fdcc55..., Deployment image @ that digest). git grep for STATBUS_UPGRADER_VERSION, upgrader.version, upgrader-version, statbus-upgrader:1, $u.version finds nothing outside history (a5dc01ba).
Reflection (open, 2026-12-18, snail): The AGENTS.md rule 'Validate released-image behavior by committing, pushing, waiting for the per-commit image, then running it in a real guest' guided this well: the first box run caught gate-site.sh still expecting a version tag for the upgrader, which local tests could not show. Gap: nothing says a reproducible image must be checked across build days; a same-day prototype missed /etc/shadow's last-change day, and I found it only by grepping the layers for the date.
## History
- 2026-12-18T01:50 todo -> doing/active (take)
- 2026-12-18T04:11 doing/active -> doing/review (review: snail ticked the last own check)
- 2026-12-18T04:11 review 1 not delivered to hibiscus: no jcode session named hibiscus works in /Users/jhf/ssb/statbus_c; hibiscus's session session_hibiscus_1793348926173_ffff8733f4ad20e1 in /Users/jhf/ssb/statbus works in another repository, which never gets the board's items
- 2026-12-18T04:11 doing/review -> done (done); was doing_since: 2026-12-18T01:50; review_by: hibiscus; review_since: 2026-12-18T04:11
