---
id: wmjjy4
title: "Air gap: run StatBus k8s through a Zot registry mirror"
state: todo
type: feature
priority: ""
assignee: []
labels: []
group: ""
rank: "zzzzzzzzzzw1"
created: 2026-12-02
updated: 2026-12-02
---

## Goal
A Kubernetes site installs and upgrades with outbound traffic limited to a registry mirror, and at level 1 also GitHub.

## Purpose
Partners like Morocco run a local Harbor and want limited or no internet. Harbor's proxy cache does what Zot does; testing with Zot proves the path without Harbor's weight.

## Principle
Same upgrade path on servers and Kubernetes; registry location and pull secret are site values; no partner-specific code. Fail clearly when the mirror lacks an image. Zot is a box prerequisite like Soft Serve, not part of the installer.

## Details
Level 1: images through Zot proxying ghcr.io and Docker Hub; only the upgrader reaches GitHub. Level 2: nothing reaches GitHub; chart, release list and version files come from the registry (OCI chart per 3rpv14 Q5, release discovery from tags). Known gaps: preflight image check asks ghcr.io directly without credentials; PostgREST is from Docker Hub; HTTPS_PROXY pass-through to the upgrader (Q2 option b). Builds on c1b7dx.

## Depends on
- c1b7dx
## Acceptance
- [ ] Level 1 on a k8s test box: node and pod egress blocked except Zot and GitHub; install and upgrade pass all gates; preflight checks the mirror with the pull secret
- [ ] Level 1 with HTTPS_PROXY (Squid) instead of direct GitHub access passes the same gates
- [ ] ~~Level 2 design written and approved by owner~~ (not relevant: owner 2026-12-03 08:52: Level 2 split off to 4adjhc (registry-only release source, master), snail, 2026-12-03)
- [ ] ~~Level 2 on a k8s test box: egress blocked except Zot; install and upgrade pass all gates~~ (not relevant: owner 2026-12-03 08:52: Level 2 split off to 4adjhc (registry-only release source, master), snail, 2026-12-03)
- [ ] Install guide lists outbound domains per component and the Harbor proxy-cache setup
- [x] With egressProxy.enabled on a k3s test box: the upgrader reaches GitHub through the proxy, a request to any other host is refused and logged, and pods other than the proxy cannot reach the internet directly
- [x] The install guide tells an admin how to verify the egress restriction themselves

## Notes

Partner input 2026-12-02 (details private): Git host local; pods have no internet today; images pushed by hand to a local Harbor; proxy not yet decided. Partner open to our recommendation.

Owner 2026-12-02 20:34: ship an optional egress proxy in the chart (egressProxy.enabled), tinyproxy in our own published image, hostname allowlist: api.github.com, github.com, codeload.github.com, *.statbus.org; HTTPS CONNECT only, no TLS interception, refused hosts logged. Upgrader gets HTTPS_PROXY automatically; app/worker use it for *.statbus.org when enabled (log/telemetry are opt-in, never data). Chart NetworkPolicies: only the egress pod may leave the cluster (443); upgrader reaches egress, GitLab, Harbor; other pods no internet. Must be runnable and verifiable by us and by the partner: a gate proves allowed hosts pass and others are refused and logged.

2026-12-02 20:51: recommendation sent to the partner (Harbor proxy cache for ghcr.io and docker.io; optional in-chart egress proxy allowing GitHub's three hosts and statbus.org; opt-in error reports/telemetry; registry-only release as a later test). Our own in-chart registry rejected for partners: nodes pull images, so a registry needs node-level containerd config that namespace admins cannot do. Zot stays our test stand-in for Harbor.

check 6: Flux k3s box nbg1 (k3s enforces NetworkPolicy), chart d85041e1, egressProxy.enabled + upgraderEgress (Kube API, Soft Serve, ghcr ranges): upgrader HTTPS_PROXY=http://egress:8888 set automatically; curl https://api.github.com/zen via proxy -> 'Practicality beats purity.', codeload 301; https://example.com -> proxy 403 after CONNECT, egress log 'Proxying refused on filtered url "example.com:443"'; direct (--noproxy) from upgrader -> connection refused; app pod raw TCP to 93.184.215.14:443 -> ECONNREFUSED; app fetch https://www.statbus.org via proxy -> 200. Log tmp/k8s-prototype/guppy-egress-proof.log

check 7: doc/kubernetes-install.md 'Restricted outbound traffic (egress proxy)': per-component outbound host table and the admin's verify commands (same commands run on the flux box above)

AppArmor finding 2026-12-02 23:10 (flux box, Ubuntu 26.04, kernel 7.0.0-44, k3s containerd): with pod appArmorProfile Unconfined the host's path-attached profile 'tinyproxy' (/etc/apparmor.d/tinyproxy, attached by /usr/bin/tinyproxy) confined tinyproxy and denied our filter file ('filter file: Permission denied'). Under RuntimeDefault the container gets 'cri-containerd.apparmor.d//&unconfined (enforce)' and the kernel denies signals between the container's own processes: postgres initdb hung after 'server started', kernel: apparmor=DENIED operation=signal profile=cri-containerd.apparmor.d comm=postgres signal=term peer=cri-containerd.apparmor.d//&unconfined (same for soft-serve). So RuntimeDefault is the right default but breaks PostgreSQL on this node type.

Per-pod AppArmor proof 2026-12-02 23:33, flux box (Ubuntu 26.04.1, kernel 7.0.0-44-generic, k3s v1.37.2+k3s1, containerd 2.3.7-k3s1), chart 3a9b1a7a9: egress, app, worker, proxy, upgrader run under RuntimeDefault ('cri-containerd.apparmor.d//&unconfined (enforce)') and are Ready; db under RuntimeDefault hangs at initdb (kernel: apparmor=DENIED operation=signal profile=cri-containerd.apparmor.d comm=postgres signal=term peer=cri-containerd.apparmor.d//&unconfined), so only appArmorProfiles.db=Unconfined. Site HTTPS 200 via test CA. Gates with egress: missing-images ran but passed for the wrong reason (commit_short not resolvable; parrot fixed run.sh); happy-upgrade blocked: verifyArtifacts uses docker manifest inspect in the pod (parrot). Registry from the upgrader: 200 for db/app/worker/proxy/egress/sb a5b87c24.

Server impact of the AppArmor finding (2026-12-03 00:09, fresh Hetzner ccx23 statbus-aa-check, Ubuntu 26.04.1 LTS, kernel 7.0.0-44-generic, Docker 29.10.1, containerd v2.4.2, runc 1.5.3): setup.sh (base-system service-account core-tools) + install.sh --non-interactive installed stable v2026.12.1 (612bd8ca); db container AppArmorProfile docker-default, /proc/1/attr/current 'docker-default (enforce)' (not stacked with //&unconfined), pg_isready accepting, no apparmor DENIED operation=signal in the kernel log. Branch db image statbus-db:3a9b1a7a (setpriv) on a fresh volume under docker-default: init completed, 'database system is ready to accept connections', 0 signal denials. Servers on Ubuntu 26.04 are not affected; the denial is specific to k3s's containerd (2.3.7-k3s1) profile cri-containerd.apparmor.d stacking. Box deleted.

Level 1 groundwork 2026-12-03 00:28, flux box: Zot v2.1.23 as box prerequisite (ops/k8s/zot.yaml, ops/k8s/zot-up.sh: on-demand sync ghcr.io/statisticsnorway/** under ghcr/ and Docker Hub under dockerhub/, docker2s2 compat, test-CA TLS, htpasswd; node trusts it via k3s registries.yaml). Node outbound 80/443 rejected (iptables+ip6tables OUTPUT; node->ghcr.io and node->registry-1.docker.io connect refused). Fresh site ef161c0a via site-up with STATBUS_REGISTRY* (registry 116.203.199.176:30500/ghcr/statisticsnorway, dockerHubRegistry .../dockerhub, imagePullSecrets statbus-registry, egressProxy on): all 7 pods Ready, every imageID from 116.203.199.176:30500 (app, db, egress, proxy, worker, upgrader via ghcr/, rest postgrest:v16.6 via dockerhub/), Zot log shows on-demand sync of each; HTTPS 200. Chart: dockerHubRegistry value; upgrader gets the pull secret at ~/.docker/config.json and registryCA (SSL_CERT_DIR). Harbor proxy-cache equivalent in doc/kubernetes-install.md 'Registry mirror (Harbor proxy cache)'. Gates over Zot pending parrot's 2fba5fa1 registry auth. Log tmp/k8s-prototype/guppy-zot-proof.log

Level 2 design written for owner review: doc/design/registry-only-release.md (commit 24cfcd390). Inventory of 8 GitHub fetches with code refs; recommendation: Kubernetes first, release tags + org.opencontainers.image.revision on images, SSH signature of the db digest as OCI referrer verified with the existing allowed-signers, chart/migrations/sb from the target db image; servers keep GitHub; 8 open questions.

Harbor/Zot/ghcr experiment 2026-12-03 00:46 (statbus-harbor-check, Harbor v2.15.5 online installer, proxy-cache projects ghcr + dockerhub; box deleted): tags/list through Harbor proxy = full upstream (15730 statbus-db tags, before any pull); Zot on-demand sync = cached tags only (2). ghcr.io has no OCI referrers API (404 MANIFEST_UNKNOWN). Harbor proxy referrers API = empty index for a subject with an upstream fallback-tag referrer; the fallback tag sha256-<digest> itself passes through (200). Local push: Harbor and Zot both serve the referrers API. Recorded in doc/design/registry-only-release.md open questions 1 and 7 (3b17ced57). Script tmp/harbor-check/oci_push.py.

Partner-shaped rehearsal 2026-12-03 00:48-01:00 on statbus-k8s-partner (k3s v1.37.2, Argo CD, Soft Serve site repo, Traefik passthrough with certificate files from a test CA, local-path, Zot mirror with node outbound 80/443 blocked, egressProxy on), site admin with a namespace-only ServiceAccount kubeconfig (admin role in statbus; cannot read nodes, default/endpoints, argocd): site 24cfcd39 serves HTTPS 200, all 7 pods Ready, upgrader listenLoop started. Fixes: cert install --files-only (it restarted a local compose Caddy); guide step for statbus-site-deploy-key, pull secret, registry CA; Argo Application/repo creds/known_hosts are cluster-admin (ops/k8s/argocd-site.yaml); Kube API address from cluster admin; full site values list; GitOps tool images need the mirror (Argo CD pullPolicy Always -> ImagePullBackOff on restart); .env.config sealed into the upgrader pod (backup failed DEPLOYMENT_SLOT_CODE); Traefik routes Role only without GitOps; ops/k8s/namespace-admin-kubeconfig.sh; k8s-box partner flavour. Open (parrot): upgrader's github reachability check ignores HTTPS_PROXY. Upgrade via sb upgrade schedule pending parrot's gates.

Owner 08:52: level 2 split off as its own master ticket (registry-only source for servers AND Kubernetes, option A); this branch ships level 1 only. The k8s-only releaseSource proposal is rejected.

Level 1 on flux 2026-12-03 (calf; hug take refused because wmjjy4 depends on c1b7dx, worked under snail's go-ahead). Walk 20:48-20:55: node outbound 80/443 blocked (ops/k8s/zot-up.sh flux firewall on): node->ghcr.io/github.com refused, app->ghcr.io refused by the egress proxy, upgrader->api.github.com 200, upgrader->registry-1.docker.io refused. Happy upgrade 863a72af->18e164e4 completed; every pod image from 62.238.61.46:30500 (ghcr/ and dockerhub/postgrest), Zot synced on demand; preflight on the mirror with the pull secret: Zot log for 18e164e4 shows the upgrader (Go-http-client) HEAD 401 then user statbus HEAD 200, and a missing image reported against the mirror. Encoded: test/k8s/gates.sh K8S_GATE_AIRGAP=1 (3c6a07122). Gate run 20:57-21:16 flux 6/6 PASS at level 1 (missing-images, unsigned-target, happy-upgrade, killed-after-commit, failed-migration, killed-during-rollback), each end state also judged firewall on + all images from the mirror (tmp/k8s-l1-flux-2057-summary.txt). Check 1 left open: 'install' under the firewall not shown (the site was installed before the firewall; re-sites ran under it), and argo's test site has no mirror (pulls ghcr.io; gate-site's argo branch does not export the box env, so site-up never sees STATBUS_REGISTRY).

snail 2026-12-04: L1 6/6 on flux under firewall at 3c6a07122 (tmp/k8s-l1-flux-2057-summary.txt). Checks 3/4 struck (level 2 -> 4adjhc). f398e90ee (argo mirror export, first install behind the firewall) is pushed but not run on a box. The host-pod model (0wf7wx) changes the pod, so L1 is re-run there. For level 2, the design note proposes a signed statbus-source:<commit> image.
