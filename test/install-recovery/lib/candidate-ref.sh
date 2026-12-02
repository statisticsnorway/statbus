#!/usr/bin/env bash
# A ladder ref names the code a paid run installs: a release tag
# (vX.Y.Z or vX.Y.Z-rc.N) or a commit SHA (7 to 40 hex). The ladder runs
# FROM -> TO (smoke's upgrade leg, the fault fleet's baseline scenarios), with
# TO the candidate every rung installs. A tag keeps the release ladder's
# behaviour; a commit lets a branch climb the same rungs without a release.
#
# The LABEL is the ref's identity in LXD names, checkpoint provenance, and
# the scenarios' INSTALL_TARGET_TAG: the tag itself, or the commit's first 8
# hex. Eight is the length every per-commit image is tagged with
# (images.yaml commit_short) and the version a commit build of sb reports
# ("sb version 2569ac32 (commit 2569ac32)"), so a commit label reads the same
# on the box, in the registry and in the harness.
#
# Pure except for git reads and the registry probe; sourced by the LXD
# runners, lxd-backend.sh and the scenarios.

CANDIDATE_REF_TAG_RE='^v[0-9]+\.[0-9]+\.[0-9]+(-rc\.[0-9]+)?$'
CANDIDATE_REF_COMMIT_RE='^[0-9a-f]{7,40}$'
# The services a commit install pulls (install.sh --commit procures sb; the
# stack pulls app/worker/db/proxy). A ref without all five cannot install.
CANDIDATE_REF_IMAGES=${CANDIDATE_REF_IMAGES:-"sb app worker db proxy"}

# candidate_ref_kind REF -> "tag" or "commit"; 2 when REF is neither shape.
candidate_ref_kind() {
    if [[ "$1" =~ $CANDIDATE_REF_TAG_RE ]]; then echo tag
    elif [[ "$1" =~ $CANDIDATE_REF_COMMIT_RE ]]; then echo commit
    else return 2
    fi
}

# candidate_ref_is_commit_label LABEL: the 8-hex label a commit ref resolves to.
candidate_ref_is_commit_label() { [[ "$1" =~ ^[0-9a-f]{8}$ ]]; }

# candidate_ref_resolve ROOT REF: sets CANDIDATE_REF_KIND, CANDIDATE_REF_SHA
# (full 40 hex) and CANDIDATE_REF_LABEL. Fails with a message naming REF.
candidate_ref_resolve() {
    local root=$1 ref=$2 sha
    CANDIDATE_REF_KIND=$(candidate_ref_kind "$ref") || {
        echo "REFUSE: '$ref' is neither a release tag (vX.Y.Z[-rc.N]) nor a commit SHA (7-40 hex)" >&2; return 2; }
    sha=$(git -C "$root" rev-parse --verify --quiet "$ref^{commit}") || {
        echo "REFUSE: '$ref' does not resolve to a commit in $root (fetch it first)" >&2; return 2; }
    CANDIDATE_REF_SHA=$sha
    if [ "$CANDIDATE_REF_KIND" = tag ]; then
        CANDIDATE_REF_LABEL=$ref
    else
        CANDIDATE_REF_LABEL=${sha:0:8}
    fi
}

# candidate_image_present IMAGE SHORT8: one anonymous manifest HEAD against
# ghcr. CANDIDATE_IMAGE_PROBE replaces it (self-tests, offline runs); it is
# called as "$CANDIDATE_IMAGE_PROBE IMAGE SHORT8" and its exit status decides.
candidate_image_present() {
    local image=$1 short=$2 token code
    if [ -n "${CANDIDATE_IMAGE_PROBE:-}" ]; then
        "$CANDIDATE_IMAGE_PROBE" "$image" "$short"; return
    fi
    token=$(curl -fsS --retry 3 "https://ghcr.io/token?scope=repository:statisticsnorway/statbus-$image:pull" | sed -nE 's/.*"token":"([^"]+)".*/\1/p') || return 2
    [ -n "$token" ] || return 2
    code=$(curl -sS --retry 3 -o /dev/null -w '%{http_code}' -I \
        -H "Authorization: Bearer $token" \
        -H 'Accept: application/vnd.oci.image.index.v1+json,application/vnd.docker.distribution.manifest.list.v2+json,application/vnd.docker.distribution.manifest.v2+json,application/vnd.oci.image.manifest.v1+json' \
        "https://ghcr.io/v2/statisticsnorway/statbus-$image/manifests/$short") || return 2
    case "$code" in 200) return 0 ;; 404) return 1 ;; *) return 2 ;; esac
}

# candidate_ref_missing_images SHA -> prints the missing "statbus-X:short8"
# names, one per line. Returns 2 when the registry could not answer.
candidate_ref_missing_images() {
    local short=${1:0:8} image rc
    for image in $CANDIDATE_REF_IMAGES; do
        rc=0; candidate_image_present "$image" "$short" || rc=$?
        case "$rc" in
            0) ;;
            1) echo "statbus-$image:$short" ;;
            *) echo "REFUSE: registry did not answer for statbus-$image:$short" >&2; return 2 ;;
        esac
    done
}

# candidate_ref_preflight ROOT FROM TO: the one gate before any paid work.
# Prints FROM/TO identities on success (CANDIDATE_FROM_* and CANDIDATE_TO_*
# set). Refuses, with the reason on stderr and exit 2, when:
#   - either ref is not a tag or commit, or does not resolve;
#   - TO is a commit and no FROM is given (a commit has no release history to
#     select a baseline from);
#   - FROM is not an ancestor of TO (an upgrade must move forward);
#   - either ref lacks a per-commit image (it cannot be installed).
# FROM may be empty for a tag TO: the release ladder's own baseline selection
# then applies, exactly as before refs existed.
candidate_ref_preflight() {
    local root=$1 from=$2 to=$3 missing ref side
    candidate_ref_resolve "$root" "$to" || return 2
    CANDIDATE_TO_KIND=$CANDIDATE_REF_KIND CANDIDATE_TO_SHA=$CANDIDATE_REF_SHA CANDIDATE_TO_LABEL=$CANDIDATE_REF_LABEL
    CANDIDATE_FROM_KIND='' CANDIDATE_FROM_SHA='' CANDIDATE_FROM_LABEL=''
    if [ -z "$from" ]; then
        [ "$CANDIDATE_TO_KIND" = tag ] || {
            echo "REFUSE: TO $to is a commit; name FROM (the commit or tag the upgrade starts from)" >&2; return 2; }
    else
        candidate_ref_resolve "$root" "$from" || return 2
        CANDIDATE_FROM_KIND=$CANDIDATE_REF_KIND CANDIDATE_FROM_SHA=$CANDIDATE_REF_SHA CANDIDATE_FROM_LABEL=$CANDIDATE_REF_LABEL
        [ "$CANDIDATE_FROM_SHA" != "$CANDIDATE_TO_SHA" ] || {
            echo "REFUSE: FROM $from and TO $to are the same commit ${CANDIDATE_TO_SHA:0:12}; an upgrade needs two" >&2; return 2; }
        git -C "$root" merge-base --is-ancestor "$CANDIDATE_FROM_SHA" "$CANDIDATE_TO_SHA" || {
            echo "REFUSE: FROM $from (${CANDIDATE_FROM_SHA:0:12}) is not an ancestor of TO $to (${CANDIDATE_TO_SHA:0:12}); the ladder only upgrades forward along history" >&2; return 2; }
    fi
    for side in FROM TO; do
        if [ "$side" = FROM ]; then ref=$from; else ref=$to; fi
        [ -n "$ref" ] || continue
        eval "local sha=\$CANDIDATE_${side}_SHA"
        missing=$(candidate_ref_missing_images "$sha") || return 2
        [ -z "$missing" ] || {
            echo "REFUSE: $side $ref (${sha:0:12}) has no per-commit images: $(printf '%s ' $missing)- push it and wait for images.yaml" >&2; return 2; }
    done
    echo "preflight: FROM=${CANDIDATE_FROM_LABEL:-<release baseline>} TO=$CANDIDATE_TO_LABEL ($CANDIDATE_TO_KIND ${CANDIDATE_TO_SHA:0:12})"
}

# candidate_ref_args "$@" -> parses a runner's leading "[--from REF] TO" and
# sets RUNNER_FROM / RUNNER_TO; CANDIDATE_REF_SHIFT is how many args it took.
candidate_ref_args() {
    RUNNER_FROM='' CANDIDATE_REF_SHIFT=0
    if [ "${1:-}" = --from ]; then
        [ -n "${2:-}" ] || { echo 'Expected --from REF' >&2; return 2; }
        RUNNER_FROM=$2; shift 2; CANDIDATE_REF_SHIFT=2
    fi
    RUNNER_TO=${1:-}
    [ -n "$RUNNER_TO" ] || { echo 'Expected TO (a release tag or commit SHA)' >&2; return 2; }
    CANDIDATE_REF_SHIFT=$((CANDIDATE_REF_SHIFT + 1))
}

# resolve_commit_install_target ROOT SCENARIO: a scenario's commit target,
# named by INSTALL_TARGET_COMMIT (40 hex, the runner sets it). The commit
# must be HEAD, as a tag target must. Sets INSTALL_TARGET_TAG to the commit's
# label (what sb --version and the upgrade row report for it), TARGET_SHA,
# and INSTALL_TARGET_KIND=commit.
resolve_commit_install_target() {
    local root=$1 scenario=$2 head
    [[ "$INSTALL_TARGET_COMMIT" =~ ^[0-9a-f]{40}$ ]] || {
        echo "ERROR: $scenario: INSTALL_TARGET_COMMIT '$INSTALL_TARGET_COMMIT' is not a full 40-hex commit" >&2; return 1; }
    head=$(git -C "$root" rev-parse HEAD)
    [ "$INSTALL_TARGET_COMMIT" = "$head" ] || {
        echo "ERROR: $scenario: INSTALL_TARGET_COMMIT ${INSTALL_TARGET_COMMIT:0:12} is not HEAD ${head:0:12}; the proof judges the candidate at HEAD" >&2; return 1; }
    TARGET_SHA=$INSTALL_TARGET_COMMIT
    INSTALL_TARGET_TAG=${TARGET_SHA:0:8}
    INSTALL_TARGET_KIND=commit
}

# How a scenario's own install.sh call selects its target. A tag is
# STATBUS_INSTALL_VERSION (the operator's form); a commit is --commit SHA,
# which install.sh accepts only as an argument. Scenarios splice
# INSTALL_SELECT_ENV into their `export` list and INSTALL_SELECT_ARGS after
# --non-interactive; both are safe inside single and double quotes.
set_install_select() {
    if [ "${INSTALL_TARGET_KIND:-tag}" = commit ]; then
        INSTALL_SELECT_ENV="STATBUS_HARNESS_TARGET_COMMIT=$TARGET_SHA"
        INSTALL_SELECT_ARGS="--commit $TARGET_SHA"
    else
        INSTALL_SELECT_ENV="STATBUS_INSTALL_VERSION=$INSTALL_TARGET_TAG"
        INSTALL_SELECT_ARGS=""
    fi
}
