---
id: d7w1ff
title: "Upgrade image pulls ride out brief ghcr refusals instead of rolling back"
state: "done"
type: feature
priority: ""
assignee: ["crocodile"]
labels: []
rank: "00000000000p"
created: 2026-12-21
updated: 2026-12-21
model: "claude-opus-4"
effort: "low"
branch: "master"
worktree: "/Users/jhf/ssb/statbus"
held_by: ["crocodile"]
done_at: "2026-12-21T12:54"
---

## Goal
An upgrade's image pull retries a brief ghcr.io refusal (502, or 'denied' on a public image) within a bound before rolling back.

## Purpose
A real upgrade on a server sharing an IP with other pulls can hit the same refusals the test fleet sees; a rollback for a registry hiccup costs the operator a retry.

## Principle
Retry only refusals known to pass (5xx, 'denied' on an image the manifest check already found), bounded in time, each attempt in the upgrade log; a lasting refusal still rolls back with the registry's words.

## Details
2026-12-21 05:19:36Z, arc 50731248907 (snail, feat/k8s-prototype cce5bd545) postswap-converged-selfheal: post-handover 'docker compose pull' got 'error from registry: denied' for ghcr.io/statisticsnorway/statbus-db:fb592e82, 15 s after the same tag pulled in that job; the upgrade rolled back correctly. The earlier question about ghcr 502s on the fleet (track or accept) is settled here: tracked, and retried as the Principle states. 6b130f made CI's ghcr login retry; this is the product's pull. Owner request 1 (2026-12-21, traveling): delegated to a worker agent on the owner's machine (crocodile, branch feat/d7w1ff-pull-retry), run while the laptop is on; the proof is a local registry-stub test, no paid fleet boxes.

## Depends on

## Acceptance
- [x] A test with a registry stub that refuses twice (502, then denied) and then serves shows the upgrade pulls and completes, with each attempt in the upgrade log
- [x] A refusal that lasts past the bound rolls back with the registry's message, shown by the same test

## Requests
- 2026-12-21T11:09 request 1 by jhf:
  This would probably be done by some delegated to a local agent whenever I am online and the left is running as I'm traveling.
  resolved 2026-12-21T11:10 by hibiscus:
    Details now say: a worker agent on your machine does it while the laptop runs, proven by a local registry-stub test with no paid fleet boxes. I'll start it after 1pmypn (the arc rerun gap), which I'm doing now for the next RC. If you meant something else by 'local agent' (for example a registry mirror on the server), say so and I'll change it.

## Notes


check 1: 7e26ca960 on feat/d7w1ff-pull-retry: TestImagePullRidesOutBriefRegistryRefusals (stub: 502, then 'error from registry: denied', then serves) red before (tmp/d7w1ff/red.log: rolled back on attempt 1), green after (tmp/d7w1ff/green.log): 3 attempts, each refusal in the upgrade log with the registry's words, then 'succeeded on attempt 3'
check 2: Same commit: TestImagePullLastingRefusalRollsBackWithRegistryMessage: lasting 'denied' retried 8 times within the 3 min bound, then the pull fails (upgrade rolls back) with 'image registry still refused after 8 attempts over 2m50s: ... error from registry: denied'; red before (error was only 'exit status 18'). TestImagePullDoesNotRetryUnknownFailures: 'manifest unknown' fails at attempt 1. Rule documented at pullUpgradeImages/registryRefusalPasses in cli/internal/upgrade/image_pull.go
ced8d6405 (branch feat/d7w1ff-pull-retry): per hibiscus review, the pre-stage pull (pullImagesForCommitShort, used by executeUpgrade and preDownloadImages) now goes through the same pullRidingOutRegistryRefusals (10-min per-attempt timeout kept). TestPreStagePull* red before (tmp/d7w1ff/red-prestage.log), green after (green-prestage.log); full internal/upgrade green, lint 0, vet + vet livedb clean. Go Test run 50857828638 success. PG Tests on 7e26ca960 failed only 478_identifier_rule_saves_in_one_step... (SQL, unrelated; master's PG Tests on bb0f1b51/389442fa also fail).
Rebased onto master 68eb5616d and fast-forwarded master to 7822f0d31 (2026-12-21, hibiscus). Branch PG Tests failure on 7e26ca9 was test 478's date, fixed on master in 68eb5616d. Go Test 50857828638 green on the branch; master CI on 7822f0d31 running.
Master CI fully green at 7822f0d31: PG Tests 50859370518, Go Test 50858697845, Harness Selftest 50858697893, app build, Images. Branch and worktree removed; logs kept in statbus_b/tmp/d7w1ff.
Reflection (open, 2026-12-21, hibiscus): nothing: the principle (retry only refusals known to pass, bounded, logged) guided crocodile; review found the uncovered pre-stage pull, now covered.
landed 88e7fb6 on master 2026-12-21: upgrade: image pull rides out brief ghcr refusals (5xx, denied) within 3 min…
landed 7822f0d on master 2026-12-21: upgrade: pre-stage image pull rides out the same registry refusals as the…
## History
- 2026-12-21T11:09 request 1 by jhf
- 2026-12-21T11:09 request 1 delivered to hibiscus (session_hibiscus_1793348926173_ffff8733f4ad20e1): jcode daemon 87753 at /Users/jhf/ssb/.jcode/runtime/jcode.sock
- 2026-12-21T11:10 resolved request 1 by hibiscus
- 2026-12-21T11:10 request 1 acknowledged by hibiscus
- 2026-12-21T11:10 todo -> doing/active (take)
- 2026-12-21T11:35 doing/active -> doing/review (review: crocodile ticked the last own check)
- 2026-12-21T11:35 review 1 delivered to hibiscus (session_hibiscus_1793348926173_ffff8733f4ad20e1): jcode daemon 87753 at /Users/jhf/ssb/.jcode/runtime/jcode.sock
- 2026-12-21T11:36 review 1 acknowledged by hibiscus
- 2026-12-21T11:37 answered review, by hibiscus, for crocodile (doing/review -> doing/active):
  > review by hibiscus
  One change: the retry covers only step 8's pull (pullUpgradeImages). executeUpgrade's pre-stage pull (service.go ~8822, pullImagesForCommitShort) fails the upgrade on the same refusal before the swap, so the operator still has to schedule it again; preDownloadImages (~6788) uses it too. Route pullImagesForCommitShort through the same retry rule (one function, the registry's words in the log) and extend image_pull_test.go to show the pre-stage pull riding out 502 then denied, and refusing past the bound. Otherwise looks right: the rule is documented at its definition, 'denied' is retried only after the manifest check found the image, and other failures return at once.
- 2026-12-21T11:37 answer 1 not delivered to crocodile: crocodile's jcode session session_crocodile_1794081426959_989f5a2143fb1f25 is closed; crocodile's session session_crocodile_1797869427013_0041e521e7328000 in /Users/jhf/ssb/statbus works in another repository, which never gets the board's items
- 2026-12-21T12:30 crocodile read the answer: hug task note d7w1ff "ced8d6405 (branch feat/d7w1ff-pull-retry): per hibiscus review, the pre-stage pull (pullImagesForCommitShort, used by e…"
- 2026-12-21T12:30 outcome 1 delivered to hibiscus (session_hibiscus_1793348926173_ffff8733f4ad20e1): jcode daemon 87753 at /Users/jhf/ssb/.jcode/runtime/jcode.sock
- 2026-12-21T12:30 outcome 1 acknowledged by hibiscus
- 2026-12-21T12:54 doing/active -> done (done); was doing_since: 2026-12-21T11:10
