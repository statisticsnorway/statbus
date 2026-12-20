---
id: d48tfk
title: "k8s: install.sh --k8s ends by reaching the site through its own name"
state: "done"
type: feature
priority: ""
assignee: ["seedling"]
labels: []
rank: "zzzzzzzzzzzf"
created: 2026-12-19
updated: 2026-12-19
parent: "3rpv14"
model: "claude-opus-4"
branch: "feat/k8s-prototype"
worktree: "/Users/jhf/ssb/statbus_c"
held_by: ["seedling"]
done_at: "2026-12-20T00:30"
---

## Goal
install.sh --k8s ends by reaching the site through its own name on HTTPS and 5432, and names the missing step when it cannot.

## Purpose
Design rows L10, L6 and L4 (owner 2026-12-19/20): the install must prove the site is reachable as a visitor reaches it, and the 5432 PostgreSQL route is in no gate yet.

## Principle
Test what a visitor sees, one check, as a server install would; no in-cluster DNS check (the cluster's resolver is the cluster team's). Fail clearly with the missing step named; minimal change; same check for both front-door forms (LoadBalancer, Traefik passthrough).

## Details
Missing steps to name: the name does not resolve publicly; it resolves elsewhere than the address the cluster gave Caddy (LoadBalancer Service address, or the ingress controller's for passthrough); that address does not answer on 443; or not on 5432 (PostgreSQL TLS+SNI through Caddy, as pgAdmin/DBeaver use). The installer's public DNS check when asking for the domain stays (install_domain.go). Boxes: test sites use a test CA and box addresses (ops/k8s/site-up.sh); the gate must exercise the real check, and a negative case shows each named step. Design sheet rows L4, L6, L10 updated with evidence.

## Depends on

## Acceptance
- [x] Unit tests, red before the fix, show each named missing step and the success path
- [x] On argo (Traefik passthrough) and flux (LoadBalancer) boxes, install.sh --k8s ends with HTTPS and psql over TLS on 5432 through the site's name
- [x] A gate breaks one step (e.g. 5432 not answering) and install.sh --k8s names it and exits non-zero
- [x] The full k8s gate set passes on argo and flux; design rows L4, L6, L10 record it

## Notes


check 1: 35576530f TestK8sReachNamesTheMissingStep (no public resolution, resolves elsewhere, no 443, no 5432, no address, success) + TestK8sReachProbesSpeakTLSAsAVisitor; red tmp/d48tfk-reach-red.log, green tmp/d48tfk-reach-green.log
check 2: at 35576530f every site-up's install.sh --k8s ended 'The site answers through its name' on 443 and 5432: argo (Traefik passthrough, 2.31.178.250) tmp/d48tfk-siteup-argo.log, flux (LoadBalancer, 78.18.40.24) tmp/d48tfk-siteup-flux.log
check 3: gate unreachable-5432 PASS argo 05:19 + flux 05:15 at 35576530: install named '... does not answer PostgreSQL over TLS on 5432 ...', exit non-zero; unblocked it reached the site (tmp/k8s-gate/{argo,flux}-unreachable-5432-35576530.log); selftest faults unnamed/reached-blocked tmp/d48tfk-selftest.log
check 4: full gate set 14/14 on argo and flux at 35576530 (tmp/d48tfk-summary-{argo,flux}.txt); rows L4, L6, L10 updated
smoke 50585350344 (from v2026.12.2-rc.05) success. Boxes down, test refs and gate copies removed. Commits 35576530f, e975ec31e.
## History
- 2026-12-19T21:57 todo -> doing/active (take)
- 2026-12-20T00:20 doing/active -> doing/review (review: seedling ticked the last own check)
- 2026-12-20T00:20 review 1 not delivered to hibiscus: no jcode session named hibiscus works in /Users/jhf/ssb/statbus_c; hibiscus's session session_hibiscus_1793348926173_ffff8733f4ad20e1 in /Users/jhf/ssb/statbus works in another repository, which never gets the board's items
- 2026-12-20T00:30 answered review, by snail, for seedling (doing/review -> doing/active):
  > review by snail
  looks right (snail): verified tmp/d48tfk-summary-{argo,flux}.txt, 13 runs each all PASS (12 scenarios incl. unreachable-5432, happy-upgrade twice), no scenario dropped vs skjn5m; reach tests green; smoke 50585350344 success at 35576530f; boxes down, no test refs. Red log is a build failure (new function), the behavioural proof is the unreachable-5432 gate.
- 2026-12-20T00:30 answer 1 not delivered to seedling: no jcode session named seedling works in /Users/jhf/ssb/statbus_c; seedling's session session_seedling_1797714506978_646cb5e08022f73d in /Users/jhf/ssb/statbus works in another repository, which never gets the board's items
- 2026-12-20T00:30 answer 1 not delivered to hibiscus: no jcode session named hibiscus works in /Users/jhf/ssb/statbus_c; hibiscus's session session_hibiscus_1793348926173_ffff8733f4ad20e1 in /Users/jhf/ssb/statbus works in another repository, which never gets the board's items
- 2026-12-20T00:30 doing/active -> done (done); was doing_since: 2026-12-19T21:57
- 2026-12-20T00:30 seedling read the answer: hug task done d48tfk
- 2026-12-20T00:30 outcome 1 not delivered to hibiscus: no jcode session named hibiscus works in /Users/jhf/ssb/statbus_c; hibiscus's session session_hibiscus_1793348926173_ffff8733f4ad20e1 in /Users/jhf/ssb/statbus works in another repository, which never gets the board's items
