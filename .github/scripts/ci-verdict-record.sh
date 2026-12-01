#!/usr/bin/env bash
# Records one finished workflow run on the ci-verdicts branch (wn4xaa).
#
# The ledger is what release preflight reads with `git fetch` instead of asking GitHub's REST
# API, which has an hourly quota (a release cut once stopped on HTTP 403). Each run is one file,
# verdicts/<sha>/<workflow>@<run_id>.<attempt>.json, so writers finishing at the same moment add
# different files and a retried push never meets a conflict.
#
# <sha> is the commit the run EXERCISED: Fast Tests is triggered by workflow_run and is filed
# under the default branch's tip at trigger time, so its run name carries
# "exercised-sha=<40 hex>" (STATBUS-285) and that is used when present; otherwise the run's
# head_sha, which for a push is the commit pushed.
#
# Inputs (environment): REPO_DIR (a clone whose origin is the repository), WORKFLOW_PATH,
# WORKFLOW_NAME, DISPLAY_TITLE, HEAD_SHA, RUN_ID, RUN_ATTEMPT, CONCLUSION, HTML_URL, FINISHED_AT.
set -euo pipefail

: "${REPO_DIR:?}" "${WORKFLOW_PATH:?}" "${WORKFLOW_NAME:?}" "${HEAD_SHA:?}" "${RUN_ID:?}"
: "${RUN_ATTEMPT:?}" "${CONCLUSION:?}" "${HTML_URL:?}" "${FINISHED_AT:?}"
DISPLAY_TITLE="${DISPLAY_TITLE:-}"
BRANCH=ci-verdicts

sha="$HEAD_SHA"
if [[ "$DISPLAY_TITLE" =~ exercised-sha=([0-9a-f]{40})([^0-9a-f]|$) ]]; then
  sha="${BASH_REMATCH[1]}"
fi
if [[ ! "$sha" =~ ^[0-9a-f]{40}$ ]]; then
  echo "ci-verdict: commit '$sha' is not a 40-character sha; nothing recorded" >&2
  exit 1
fi
workflow="$(basename "$WORKFLOW_PATH")"
file="verdicts/$sha/$workflow@$RUN_ID.$RUN_ATTEMPT.json"

cd "$REPO_DIR"
export GIT_AUTHOR_NAME=ci-verdicts GIT_COMMITTER_NAME=ci-verdicts
export GIT_AUTHOR_EMAIL=ci-verdicts@users.noreply.github.com GIT_COMMITTER_EMAIL=ci-verdicts@users.noreply.github.com

verdict_json() {
  jq -n \
    --arg sha "$sha" --arg workflow "$workflow" --arg name "$WORKFLOW_NAME" \
    --argjson run_id "$RUN_ID" --argjson run_attempt "$RUN_ATTEMPT" \
    --arg conclusion "$CONCLUSION" --arg html_url "$HTML_URL" --arg finished_at "$FINISHED_AT" \
    '{sha: $sha, workflow: $workflow, name: $name, run_id: $run_id, run_attempt: $run_attempt,
      conclusion: $conclusion, html_url: $html_url, finished_at: $finished_at}'
}

# Builds the commit with git plumbing and a private index, so no working tree is touched: the
# checkout this runs in may be sparse, shallow, or on another branch.
commit_on_top_of_remote() {
  local parent="" index
  if git fetch --quiet --no-tags --depth=1 origin "+refs/heads/$BRANCH:refs/remotes/origin/$BRANCH" 2>/dev/null; then
    parent="$(git rev-parse "refs/remotes/origin/$BRANCH")"
  fi
  index="$(mktemp)"
  rm -f "$index"
  if [ -n "$parent" ]; then
    GIT_INDEX_FILE="$index" git read-tree "$parent"
  else
    # First verdict ever: the ledger branch shares no history with the code.
    GIT_INDEX_FILE="$index" git read-tree --empty
  fi
  local blob tree
  blob="$(verdict_json | git hash-object -w --stdin)"
  GIT_INDEX_FILE="$index" git update-index --add --cacheinfo "100644,$blob,$file"
  tree="$(GIT_INDEX_FILE="$index" git write-tree)"
  rm -f "$index"
  git commit-tree "$tree" ${parent:+-p "$parent"} -m "$workflow $CONCLUSION at ${sha:0:9} (run $RUN_ID.$RUN_ATTEMPT)"
}

for attempt in 1 2 3 4 5 6 7 8 9 10; do
  commit="$(commit_on_top_of_remote)"
  if git push --quiet origin "$commit:refs/heads/$BRANCH"; then
    echo "ci-verdict: recorded $file ($CONCLUSION)"
    exit 0
  fi
  # Another verdict landed first: start again from the branch as it now is.
  sleep $((attempt + RANDOM % 3))
done
echo "ci-verdict: push of $file refused ten times; the gate falls back to the REST API" >&2
exit 1
