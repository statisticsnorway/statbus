#!/usr/bin/env bash
# Resolves a paid ladder workflow's candidate from its dispatch, before any
# paid side effect (test-smoke, lxd-fleet, upgrade-arc-harness).
#
#   ladder-candidate.sh <ref_name> <sha> [from] [to]
#
# A run dispatched at an rc tag with no from/to is the release ladder's own
# run: the candidate is the tag, the runner arguments are the tag, nothing
# else changes. Any other dispatch is a commit run (or a tag run with an
# explicit FROM): TO defaults to the dispatched commit and must BE that
# commit, so the run's head_sha, which GitHub records and the release gate
# reads, names the commit the run proves. candidate_ref_preflight then refuses
# a FROM that is not an ancestor of TO and a ref without per-commit images.
#
# Writes to $GITHUB_OUTPUT (or stdout when unset):
#   candidate=<label>       tag, or the commit's 8-hex label
#   candidate_sha=<sha>     full commit
#   kind=tag|commit
#   runner_args=<args>      what run-smoke/run-forks/run-arcs take before
#                           their own arguments: "TAG" or "--from FROM TO"
set -euo pipefail
ROOT=$(git -C "$(dirname "$0")" rev-parse --show-toplevel)
# The repository whose history resolves the refs: the checkout itself, or a
# fixture repository in the self-test (tests/candidate-ref-test.sh).
REPO=${LADDER_CANDIDATE_REPO:-$ROOT}
source "$ROOT/test/install-recovery/lib/candidate-ref.sh"
ref_name=${1:?ref_name required}
sha=${2:?sha required}
from=${3:-}
to=${4:-}
out=${GITHUB_OUTPUT:-/dev/stdout}

if [ -z "$from" ] && { [ -z "$to" ] || [ "$to" = "$ref_name" ]; } && [[ "$ref_name" =~ ^v[0-9]+\.[0-9]+\.[0-9]+-rc\.[0-9]+$ ]]; then
    {
        echo "candidate=$ref_name"
        echo "candidate_sha=$sha"
        echo "kind=tag"
        echo "runner_args=$ref_name"
    } >> "$out"
    echo "Release ladder run at $ref_name (unchanged)." >&2
    exit 0
fi

if [ -z "$to" ]; then
    if [[ "$ref_name" =~ $CANDIDATE_REF_TAG_RE ]]; then to=$ref_name; else to=$sha; fi
fi
to_sha=$(git -C "$REPO" rev-parse --verify --quiet "$to^{commit}") || {
    echo "REFUSE: TO '$to' does not resolve to a commit" >&2; exit 2; }
[ "$to_sha" = "$sha" ] || {
    echo "REFUSE: TO $to (${to_sha:0:12}) is not the dispatched commit ${sha:0:12}; dispatch the workflow with --ref at TO (a branch whose tip is TO) so the run's head_sha is the commit it proves" >&2
    exit 2
}
candidate_ref_preflight "$REPO" "$from" "$to" >&2 || exit 2
case "$CANDIDATE_TO_KIND" in
    tag) [[ "$to" =~ -rc\.[0-9]+$ ]] || { echo "REFUSE: a tag candidate must be an rc tag, got $to" >&2; exit 2; } ;;
esac
args=$to
[ -z "$from" ] || args="--from $from $to"
{
    echo "candidate=$CANDIDATE_TO_LABEL"
    echo "candidate_sha=$CANDIDATE_TO_SHA"
    echo "kind=$CANDIDATE_TO_KIND"
    echo "runner_args=$args"
} >> "$out"
