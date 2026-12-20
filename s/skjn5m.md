---
id: skjn5m
title: "k8s: the upgrader pod's checkout is the one home of a site's settings"
state: "done"
type: feature
priority: ""
assignee: ["seedling"]
labels: []
rank: "zzzzzzzzzzzv"
created: 2026-12-19
updated: 2026-12-19
parent: "3rpv14"
model: "claude-opus-4"
branch: "feat/k8s-prototype"
worktree: "/Users/jhf/ssb/statbus_c"
held_by: ["jcode","seedling"]
done_at: "2026-12-19T21:57"
---

## Goal
Kubernetes site settings live in the upgrader pod's checkout; each change reaches the Secrets, Caddy's config and the site repository.

## Purpose
Owner 2026-12-19: as on a server, where ~/statbus is the one home. Today an upgrade's new settings never reach the site repository or Caddy's ConfigMap, a workstation rerun puts old settings back, and an operator's workstation change is reverted by the next upgrade.

## Principle
One home, as on a server: the pod's checkout. The private age key never enters the cluster; the pod seals with the public key in .sops.yaml. No compatibility paths. Every fix has a test that fails before it, and box proof on argo and flux.

## Details
Today: Render (cli/internal/k8s/render.go) makes statbus-env-<svc> x5, statbus-project-files (.env.config, .env, .env.credentials, .users.yml), statbus-custom-certs, ConfigMaps statbus-caddy-config and statbus-maintenance-page. install.sh --k8s seals them from the workstation's files (Seal, site.go), sb k8s apply decrypts on the workstation and applies. The pod copies statbus-project-files into ~/statbus once at first start (cli/statbus-upgrader/firststart.go). An upgrade regenerates .env in the pod and writeSettings (cli/internal/k8s/runtime.go) PUTs only statbus-env-<svc>. Design sheet doc/design/kubernetes-helm-argo.md row L2 (Open).

## Depends on

## Acceptance
- [x] When settings change in the pod (an upgrade, or ./sb install in the pod), the services' Secrets, statbus-caddy-config and statbus-project-files are written, and the site repository's sealed objects are re-sealed in the same commit with the public key; unit tests show each, red before the fix
- [x] install.sh --k8s on an existing site takes the site's files from the site repository (decrypted with the operator's key), not the workstation's copies; a unit test shows it, red before
- [x] Gate: an upgrade whose target adds a generated setting, then install.sh --k8s from the workstation: the site keeps the setting (argo and flux)
- [x] Gate: a setting changed with ./sb install in the pod is still in effect after the next upgrade (argo and flux)
- [x] Gate: an upgrade whose target changes the generated Caddyfile serves with the new Caddyfile (argo and flux)
- [x] The full k8s gate set passes on argo and flux at the tip; doc/kubernetes-install.md says where to change a setting, and the L2 row is updated

## Notes


check 1: 093ab55ee: GitRuntime.writeSettings writes env Secrets, statbus-project-files, statbus-caddy-config, statbus-custom-certs; Reseal (public key from .sops.yaml) in the same commit; TestGitRuntimeRecreateWritesAndSealsTheSitesFiles red tmp/skjn5m-pod-red.log, green tmp/skjn5m-pod-green.log
check 2: 093ab55ee: runK8sWorkstationInstall takes the live site's files via k8s.TakeSiteFiles; TestTakeSiteFilesFromTheSiteRepository red tmp/skjn5m-ws-red.log, green tmp/skjn5m-ws-green.log
check 3: workstation-rerun PASS argo 01:34 + flux 01:17 at b9b98cc3 (tmp/skjn5m-summary-{argo,flux}-b9.txt)
check 4: pod-setting-survives-upgrade PASS argo 01:42 + flux 01:26 at b9b98cc3
check 5: happy-upgrade asserts X-K8s-Gate served from new Caddyfile + sealed: PASS argo 01:16 + flux 01:01 at b9b98cc3
check 6: full gate set PASS on argo (13/13 incl missing-images 02:34) and flux (13/13) at b9b98cc3; doc/kubernetes-install.md 'Changing a setting'; L2 row d0e76a7f7
smoke run 50570596286 at 0784e837c (from v2026.12.2-rc.05): success. Boxes down, test refs + gate copies removed.
## History
- 2026-12-19T16:08 todo -> doing/active (take)
- 2026-12-19T21:34 doing/active -> doing/review (review: seedling ticked the last own check)
- 2026-12-19T21:34 review 1 not delivered to hibiscus: no jcode session named hibiscus works in /Users/jhf/ssb/statbus_c; hibiscus's session session_hibiscus_1793348926173_ffff8733f4ad20e1 in /Users/jhf/ssb/statbus works in another repository, which never gets the board's items
- 2026-12-19T21:45 answered review, by hibiscus, for seedling (doing/review -> doing/active):
  > review by hibiscus
  looks right: one home in the pod's checkout, the private key never in the cluster, and every check has red/green or argo+flux gate evidence at b9b98cc3.
- 2026-12-19T21:45 answer 1 not delivered to seedling: seedling's jcode session session_seedling_1797687557082_f7aceef9688c9c56 is closed; seedling's session session_seedling_1797714506978_646cb5e08022f73d in /Users/jhf/ssb/statbus works in another repository, which never gets the board's items
- 2026-12-19T21:57 seedling read the answer: hug task note skjn5m "smoke run 50570596286 at 0784e837c (from v2026.12.2-rc.05): success. Boxes down, test refs + gate copies removed."
- 2026-12-19T21:57 outcome 1 not delivered to hibiscus: no jcode session named hibiscus works in /Users/jhf/ssb/statbus_c; hibiscus's session session_hibiscus_1793348926173_ffff8733f4ad20e1 in /Users/jhf/ssb/statbus works in another repository, which never gets the board's items
- 2026-12-19T21:57 doing/active -> done (done); was doing_since: 2026-12-19T16:08
