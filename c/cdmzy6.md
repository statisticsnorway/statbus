---
id: cdmzy6
title: "k8s: a site can fetch StatBus source from its own Git mirror"
state: "done"
type: feature
priority: ""
assignee: ["snail"]
labels: []
rank: "zzzzzzzzzzzo"
created: 2026-12-20
updated: 2026-12-20
parent: "3rpv14"
model: "claude-opus-5-5"
branch: "feat/k8s-prototype"
worktree: "/Users/jhf/ssb/statbus_c"
held_by: ["cdmzy6-worker","bird","chicken","snail"]
done_at: "2026-12-20T23:58"
---

## Goal
A site sets upgrader.statbusRepository to its own Git mirror and installs and upgrades with no traffic to github.com.

## Purpose
Owner 2026-12-20: air gap level 1 is the target; anonymous GitHub fetches may be refused (traffic protections, 2026-09), a site mirror removes that risk without level 2.

## Principle
Use what exists: STATBUS_REPOSITORY sets the first clone and so origin; signed-target checks make a mirror safe. Test with Soft Serve already on the boxes, no new Git server.

## Details
Boxes run charmcli/soft-serve v0.12.4 (ops/k8s/soft-serve.yaml, anon no-access). Mirror: soft repo import --mirror statbus https://github.com/statisticsnorway/statbus.git, synced by its mirror_pull job. Upgrader clones over HTTP 23232: anon-access read-only, site.git kept private. Gate blocks github.com egress from the namespace.

## Depends on

## Acceptance
- [x] A k8s gate with github.com blocked for the namespace: install from the Soft Serve mirror succeeds, then an upgrade to a newer tag pushed to the mirror succeeds
- [x] doc/kubernetes-cluster-admin.md has a short optional section: mirror our repository, set upgrader.statbusRepository

## Notes


bird: 020dbe1b6 Runtime.ReleaseFromRegistry (k8s tags take ./sb from statbus-sb:<commit>, no GitHub Release), OriginURL()=STATBUS_REPOSITORY (install no longer resets origin to github.com), chart allowlist derived from statbusRepository host; unit tests red->green (tmp/test-cdmzy6-*.log). 36d58fd11 test/k8s/gate-mirror.sh. Pending: k8s-box.sh soft settings hunk, install_k8s.go STATBUS_REPOSITORY->values, box runs.
install_k8s.go STATBUS_REPOSITORY -> upgrader.statbusRepository landed in bat's 7e87ee610; k8s-box.sh soft settings hunk landed with snail's commit; doc section bc20a47b8.
check 2: bc20a47b8: doc/kubernetes-cluster-admin.md §5 'Optional: a Git mirror of the StatBus repository': mirror with tags (Soft Serve import --mirror or GitLab pull mirror), send back the clone URL, set STATBUS_REPOSITORY for ./sb install --k8s which writes upgrader.statbusRepository (written by 7e87ee610)
taking over from bird
handed over from bird (claude-opus-5) to chicken (claude-opus-5): bird stopped; chicken takes over
gate-mirror at FROM 2ac7ee655 TO 8c425b7cd (RUNSHA a92b8e69c): red on both. argo: upgrade failed 'cannot reach github.com' (probe hardcoded); flux: origin github.com (flux rolled out the previous cached site revision first; its pod cloned from github; resume kept origin). Fixed ac2b4275f (+ gate script fixes b5a9a9c37, 81938928d); logs tmp/chicken/mirror3-*.out, unit red tmp/chicken/firststart-red.log. Rerun at FROM ac2b4275f.
gate-mirror PASS on argo and flux: FROM d497782ce TO 5709170ff, gate copy test/k8s/.gate-mirror-dcd0c407.sh; logs tmp/chicken/mirror7-{argo,flux}.out, tmp/k8s-gate/{argo,flux}-mirror-5709170f.log. Product fixes on the way: ac2b4275f (probe the mirror host; first start sets origin), 2c3c5b525 (scp form), fb30800f8 (admin checkout keeps canonical origin). release_builds_status assertion dropped until 93hw46 (bat) lands; then restore and rerun.
check 1: argo and flux, egress proxy on, air-gap level 1: install from Soft Serve mirror and upgrade to mirror-only tag PASS at FROM d497782ce TO 5709170f (tmp/chicken/mirror7-*.out); at FROM c6bd3e2e TO 02da3499 install+upgrade completed again, only 93hw46's restored release_builds_status assertion fails (tmp/chicken/final-mirror-*.out, tracked on 93hw46). Defects fixed on the way: ac2b4275f, 2c3c5b525, fb30800f8; gate fixes b5a9a9c37, 81938928d, 3a305d96, dcd0c407
handed over from chicken (claude-opus-5) to snail (claude-opus-5-5): worker session ended; snail reviewed it (looks right) and closes it
## History
- 2026-12-20T13:08 todo -> doing/active (take)
- 2026-12-20T22:33 doing/active -> doing/review (review: chicken ticked the last own check)
- 2026-12-20T22:33 review 1 not delivered to hibiscus: no jcode session named hibiscus works in /Users/jhf/ssb/statbus_c; hibiscus's session session_hibiscus_1793348926173_ffff8733f4ad20e1 in /Users/jhf/ssb/statbus works in another repository, which never gets the board's items
- 2026-12-20T22:40 answered review, by snail, for chicken (doing/review -> doing/active):
  > review by snail
  looks right: install and upgrade from the mirror with github.com blocked on argo and flux; the four defects the gate found are fixed red/green (probe host from origin incl. scp form, origin set each start, workstation checkout keeps github.com, release builds 93hw46 separately); doc section matches the gate.
- 2026-12-20T22:40 answer 1 not delivered to chicken: no jcode session named chicken works in /Users/jhf/ssb/statbus_c; chicken's session session_chicken_1797807500095_d8c9e3ea84fcd95a in /Users/jhf/ssb/statbus works in another repository, which never gets the board's items
- 2026-12-20T22:40 answer 1 not delivered to hibiscus: no jcode session named hibiscus works in /Users/jhf/ssb/statbus_c; hibiscus's session session_hibiscus_1793348926173_ffff8733f4ad20e1 in /Users/jhf/ssb/statbus works in another repository, which never gets the board's items
- 2026-12-20T23:58 doing/active -> done (done); was doing_since: 2026-12-20T13:08
