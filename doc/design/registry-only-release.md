# Registry-only release (air gap level 2, task wmjjy4)

Status: proposal for the owner's review, 2026-12-03. Not built.

**Premise changed (2026-12-04):** the db image no longer carries `sb`,
migrations, seed data or the chart; on Kubernetes, as on a server, they
come from the checkout and `statbus-sb:<commit>`
([k8s-host-pod.md](k8s-host-pod.md)). Rows below that read them from the
db image need a source image (`statbus-source:<commit>`, as that note
sketches) instead.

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
| 5 | sb binary of the target | the upgrader's own handover | release: `selfupdate.ReplaceBinaryOnDisk` from manifest URL (service.go:14530, GitHub release asset); commit: `sbimage` pulls `ghcr.io/statisticsnorway/statbus-sb:<short>` | github.com (release) or ghcr.io |
| 6 | Chart of the target (Kubernetes) | handover commit writes it into the site repository | `k8s.FetchChart` (cli/internal/k8s/chart.go:21, repository tarball) | codeload.github.com |
| 7 | Migrations, compose files, Caddy templates | migrate up; server restart with the target's files | the git checkout of #2 (server); on Kubernetes the db image already carries `migrations/`, `dbseed/` and the chart (postgres/Dockerfile build contexts) | github.com (git) / ghcr.io |
| 8 | Images | run the target | containerd / docker pull; image check `ImagesPublished` | ghcr.io (via the site registry at level 1) |

Only #8 goes through the registry today. #6 and #7 are already in the db
image on Kubernetes; the rest is git and GitHub releases.

## Registry-borne replacement per item

| # | Replacement | Notes |
|---|---|---|
| 1 | Release index = registry tags. CI adds the release tag (`v2026.12.1`) to every image of the release (today only `<commit_short>`, release.yaml:143 dropped it in rc.63). Discovery lists `GET /v2/<registry>/statbus-db/tags/list` and filters by the existing CalVer and channel rules (`FilterTagsByChannel`). | Harbor's proxy cache serves tags/list only for what it has cached; see open question 1. Alternative: one `statbus-releases:index` artifact listing all releases, pulled by tag. |
| 2 | Version -> commit: the image's OCI annotation `org.opencontainers.image.revision` (full SHA), already settable in the build. No checkout on Kubernetes: everything the upgrader runs comes from the target db image (it already holds sb, migrations, chart). | Servers keep the git checkout (see Recommendation). |
| 3 | Signatures as OCI referrers: CI signs each release image digest with the release signer's SSH key (`ssh-keygen -Y sign -n statbus-release`) and pushes the signature as an OCI artifact referring to the db image digest (OCI 1.1 referrers; Harbor and Zot support them). The upgrader verifies with `ssh-keygen -Y verify` against the same allowed-signers file `trust-key` already writes. Verification input: digest + signature blob + allowed signers, no git. | Same keys and trust model as today's `git verify-commit` (SSH signatures). cosign is an alternative but brings a second key format; the SSH form reuses UPGRADE_TRUSTED_SIGNER_*. |
| 4 | Release manifest as an OCI artifact `statbus-release:<version>` (media type `application/vnd.statbus.release-manifest.v1+json`), or folded into the db image's annotations (commit, has_migrations, prerelease). | Annotations are enough for Kubernetes; servers also need the binary list (#5). |
| 5 | sb from the target db image (Kubernetes: the handover replaces the upgrader pod with the target image, already so). Servers: `statbus-sb:<short>` through the site registry (sbimage already pulls by image; only the registry prefix must follow the site's). | Removes the GitHub release binary path for servers that choose the registry. |
| 6 | Chart from the target db image (`/statbus/helm/statbus`, already copied there by the chart build context), extracted by the upgrader from the image it already runs after handover, or pulled as an OCI Helm chart `oci://<registry>/statbus-chart:<version>` (`helm push` in CI). | The db-image path needs no new artifact; the OCI chart is the standard Helm form and suits Argo CD/Flux OCI sources. |
| 7 | Kubernetes: already in the db image. Servers: see below. | |
| 8 | Unchanged (level 1). | |

## Recommendation (minimal change)

Kubernetes only, in this order:

1. CI: tag every release image with its release tag as well as the
   commit_short, set `org.opencontainers.image.revision`, and push an SSH
   signature of the db image digest as an OCI referrer.
2. Upgrader on Kubernetes: discovery by `tags/list` on the site registry
   (statbus-db), version -> commit by the image annotation, trust by
   verifying the referrer signature with the existing allowed-signers file,
   chart and migrations from the target db image (no `FetchChart`, no git
   checkout). The release manifest is not needed.
3. A site value `releaseSource: github | registry` (default github) so
   level 1 sites keep today's behaviour; with `registry` the egress proxy
   allowlist can drop GitHub entirely.

Servers keep GitHub (git checkout, release manifest, release binary)
until a partner needs a server air gap: their upgrade replaces the whole
checkout (compose files, Caddy templates, migrations), which would mean
shipping the full tree as an artifact. The same index and signature work
then serves them, with the tree as one more OCI artifact.

## Open questions

1. ~~Does Harbor's proxy cache answer `tags/list` with upstream tags?~~ Answered by experiment 2026-12-03 (Harbor v2.15.5, proxy-cache project for ghcr.io): yes, before any pull it returned all 15730 tags of statbus-db (ghcr.io itself caps one unpaginated answer at 1000). Zot v2.1.23 on-demand sync returns only the tags it has cached (2). So tag discovery works through Harbor; Zot as a stand-in needs its sync to poll tags, or a release index artifact.
2. Sign with the existing SSH release key (ssh-keygen -Y, same allowed-signers) or adopt cosign/sigstore?
3. Restore release-tag image tags (dropped in rc.63) or publish a separate release index artifact?
4. Chart from the db image or a separate OCI Helm chart (Argo CD/Flux could then read it directly)?
5. Must servers reach level 2 too, and when?
6. Is `releaseSource` a site value, or does a site with `registry` != ghcr.io imply it?
7. ~~Does a proxy cache serve referrers?~~ Answered by experiment 2026-12-03: ghcr.io does not implement the OCI referrers API (GET /v2/<repo>/referrers/<digest> answers 404 MANIFEST_UNKNOWN), so an upstream referrer can only be published with the OCI referrers tag schema (an index tagged `sha256-<digest>`) or cosign's `sha256-<digest>.sig` tags. Through Harbor's proxy cache the referrers API answers 200 with an empty index for a subject that has a fallback-tag referrer upstream (fluxcd/source-controller, subject sha256:1405a9e4...), while the fallback tag itself passes through (200, the index with its artifact). Pushed directly (no proxy), both Harbor and Zot serve the referrers API (200, our test artifact listed). Consequence for item 3: publish the signature under the referrers tag schema and have the upgrader read the tag `sha256-<digest>` (or the .sig tag), not the referrers API.
8. c1b7dx makes one upgrade sequence for both runtimes: is a Kubernetes-only release source acceptable as a Runtime difference, or must it wait until servers take it too?
