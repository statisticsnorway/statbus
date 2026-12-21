# Registry-only release (air gap level 2, tasks wmjjy4, 4adjhc)

Status: design input for 4adjhc, not built. First proposed 2026-12-03;
aligned 2026-12-17 with the host-pod model and the owner's decisions below.

**Decided (owner, 2026-12-21): deferred, and simpler when built.** The Git
mirror (cdmzy6) already takes a Kubernetes site with its own Git host off
github.com, so level 2 has diminishing returns: it waits until a site with a
registry but no Git host asks. Then it is `statbus-git`: one image holding a
bare git clone of StatBus (its tags and signed commits). The upgrader pulls it
through the site registry and fetches from it as it fetches from GitHub today,
so the checkout, channels, discovery and `git verify-commit` stay unchanged on
servers and Kubernetes alike. That replaces the source tree image, image-digest
signatures, `tags/list` discovery and manifest annotations proposed below,
which stay as the record of what was weighed.

**Owner decisions since the proposal:**

- 2026-12-03 (4adjhc): one release source for every site, Docker server or
  Kubernetes. The Kubernetes-only recommendation of the first proposal is
  rejected: two release paths.
- 2026-12-04 (0wf7wx, [k8s-host-pod.md](k8s-host-pod.md)): on Kubernetes the
  upgrader runs as on a server, from a git checkout on the upgrader pod's
  home volume, with `sb` from `statbus-sb:<commit>`. The db image carries
  no `sb`, migrations, seed data or chart. Both runtimes therefore read the
  same release inputs (#1 to #7 below) and differ only in #8's runtime.
- 2026-12-17 (0edbym): the `statbus-upgrader` frame image is published with
  every release and named by digest in the chart; it adds no input of its
  own, as it comes through the site registry like #8.

## Goal

A StatBus site upgrades with outbound access to its own registry only
(Harbor, or Zot on our test boxes), proxying `ghcr.io`. Nothing reaches
GitHub: not the upgrader, not the nodes. Level 1 (built, proven on the flux
box 2026-12-03) still lets the upgrader reach `api.github.com`, `github.com`
and `codeload.github.com` through the egress proxy; level 2 removes that.

## What an upgrade fetches from GitHub today

| # | What | Why | Code | From |
|---|---|---|---|---|
| 1 | Release tags | discovery: which versions exist per channel | `DiscoverTagsViaGit` (cli/internal/upgrade/github.go:518, `git fetch --tags --prune-tags`), `ResolveChannelToLatestTagAt` (:260) | github.com (git) |
| 2 | Target commit and tag objects | resolve a version to a commit; the checkout | `ensureCommitLocal` (service.go:7176, `git fetch origin <sha>` / `refs/tags/<tag>`), `checkoutTarget` (host.go:163) | github.com (git) |
| 3 | Signature inputs | trust: the target commit is signed by a trusted signer | `verifyCommitSignature` (service.go:5600, `git verify-commit` with `gpg.ssh.allowedSignersFile`); signer keys fetched once at `trust-key add` from `github.com/<user>.keys` | git objects of #2; github.com for keys (install time only) |
| 4 | Release manifest | release -> commit, image list, binaries, has_migrations | `FetchManifest` (github.go:204, `releases/download/<v>/release-manifest.json`); used in discovery (service.go:6335), apply (8497, 8992), binary swap (14518) | github.com (release asset) |
| 5 | sb binary of the target | the upgrader's own handover | release: `selfupdate.ReplaceBinaryOnDisk` from manifest URL (GitHub release asset); commit: `statbus-sb:<short>` (server: `sbimage`; Kubernetes: `GitRuntime.ProcureSb` from the registry) | github.com (release) or the registry |
| 6 | Chart of the target (Kubernetes) | the upgrade's commit to the site repository | the checkout of #2 (`helm/statbus`) | github.com (git) |
| 7 | Migrations, compose files, Caddy templates | migrate up; restart with the target's files | the checkout of #2, on both runtimes | github.com (git) |
| 8 | Images | run the target | containerd / docker pull; image check `ImagesPublished` | ghcr.io (via the site registry at level 1) |

Only #8 (and #5 for a commit target) goes through the registry today; the
rest is git and GitHub releases, the same on both runtimes.

## Registry-borne replacement per item

| # | Replacement | Notes |
|---|---|---|
| 1 | Release index = registry tags. CI adds the release tag (`v2026.12.1`) to every image of the release (today only `<commit_short>`, release.yaml:143 dropped it in rc.63). Discovery lists `GET /v2/<registry>/statbus-db/tags/list` and filters by the existing CalVer and channel rules (`FilterTagsByChannel`). | Harbor's proxy cache serves tags/list only for what it has cached; see open question 1. Alternative: one `statbus-releases:index` artifact listing all releases, pulled by tag. |
| 2 | Version -> commit: the image's OCI annotation `org.opencontainers.image.revision` (full SHA), already settable in the build. The checkout's files come from a source image `statbus-source:<commit>` (the commit's tree), which the upgrader extracts into the checkout in place of `git checkout` ([k8s-host-pod.md](k8s-host-pod.md), "Level 2 air gap"). | The checkout holds the same files either way, so everything downstream (migrations, compose, Caddy, chart) is unchanged. |
| 3 | Signatures as OCI referrers: CI signs each release image digest with the release signer's SSH key (`ssh-keygen -Y sign -n statbus-release`) and pushes the signature as an OCI artifact referring to the db image digest (OCI 1.1 referrers; Harbor and Zot support them). The upgrader verifies with `ssh-keygen -Y verify` against the same allowed-signers file `trust-key` already writes. Verification input: digest + signature blob + allowed signers, no git. | Same keys and trust model as today's `git verify-commit` (SSH signatures). cosign is an alternative but brings a second key format; the SSH form reuses UPGRADE_TRUSTED_SIGNER_*. |
| 4 | Release manifest as an OCI artifact `statbus-release:<version>` (media type `application/vnd.statbus.release-manifest.v1+json`), or folded into the db image's annotations (commit, has_migrations, prerelease). | Annotations are enough once #5 comes from `statbus-sb` (no binary list). |
| 5 | `statbus-sb:<short>` through the site registry on both runtimes (the Kubernetes path already pulls from the site's registry; a server's `sbimage` must follow the site's registry prefix). | Removes the GitHub release binary path. |
| 6 | From `statbus-source:<commit>` (#2), as today from the checkout. | An OCI Helm chart is not needed; see open question 4. |
| 7 | From `statbus-source:<commit>` (#2). | |
| 8 | Unchanged (level 1). | |

## Direction (4adjhc)

One release source for both runtimes, in this order:

1. CI: tag every release image with its release tag as well as the
   commit_short, set `org.opencontainers.image.revision`, publish
   `statbus-source:<commit>`, and sign the release (open question 2).
2. Upgrader, both runtimes: discovery from the site registry (open question
   3), version -> commit by the annotation, trust by the signature against
   the existing allowed-signers file, the checkout from the source image,
   `sb` from `statbus-sb`.
3. Which source a site uses (git or registry) is open question 6.

## Open questions

1. ~~Does Harbor's proxy cache answer `tags/list` with upstream tags?~~ Answered by experiment 2026-12-03 (Harbor v2.15.5, proxy-cache project for ghcr.io): yes, before any pull it returned all 15730 tags of statbus-db (ghcr.io itself caps one unpaginated answer at 1000). Zot v2.1.23 on-demand sync returns only the tags it has cached (2). So tag discovery works through Harbor; Zot as a stand-in needs its sync to poll tags, or a release index artifact.
2. Sign with the existing SSH release key (ssh-keygen -Y, same allowed-signers) or adopt cosign/sigstore?
3. Restore release-tag image tags (dropped in rc.63) or publish a separate release index artifact?
4. ~~Chart from the db image or a separate OCI Helm chart?~~ Answered by the host-pod model (2026-12-04): the chart comes from the checkout, so from `statbus-source` at level 2. A separate OCI chart would only serve a GitOps tool reading the chart directly, which the site repository makes unnecessary.
5. ~~Must servers reach level 2 too, and when?~~ Answered by the owner 2026-12-03 (4adjhc): yes, one path for every site; built on master after the current release work.
6. Is `releaseSource` a site value, or does a site with `registry` != ghcr.io imply it?
7. ~~Does a proxy cache serve referrers?~~ Answered by experiment 2026-12-03: ghcr.io does not implement the OCI referrers API (GET /v2/<repo>/referrers/<digest> answers 404 MANIFEST_UNKNOWN), so an upstream referrer can only be published with the OCI referrers tag schema (an index tagged `sha256-<digest>`) or cosign's `sha256-<digest>.sig` tags. Through Harbor's proxy cache the referrers API answers 200 with an empty index for a subject that has a fallback-tag referrer upstream (fluxcd/source-controller, subject sha256:1405a9e4...), while the fallback tag itself passes through (200, the index with its artifact). Pushed directly (no proxy), both Harbor and Zot serve the referrers API (200, our test artifact listed). Consequence for item 3: publish the signature under the referrers tag schema and have the upgrader read the tag `sha256-<digest>` (or the .sig tag), not the referrers API.
8. ~~Is a Kubernetes-only release source acceptable as a Runtime difference?~~ Answered by the owner 2026-12-03 (4adjhc): no.
