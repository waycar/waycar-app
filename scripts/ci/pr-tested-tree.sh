#!/usr/bin/env bash
#
# Did the pull request a push to main merged already pass CI on exactly the
# tree main now has? Then ci.yml's push run skips its three macOS jobs.
#
#   scripts/ci/pr-tested-tree.sh <sha>
#
# ci.yml's tested-tree job uploads, in every pull_request run, the tree that
# run tests (the PR merged into main, `git rev-parse HEAD^{tree}`) as the
# artifact `tested-tree`. On a push, this finds the merged PR whose merge
# commit is <sha>, the newest successful pull_request run of ci.yml on that
# PR's head commit, from the PR's own head repository and branch, and compares
# the tree it recorded with <sha>'s. Equal means the same files passed every
# job. A direct push, no such PR, no successful run, no artifact, a different
# tree (main moved after that run), or any gh error answers false, and the
# push runs everything.
#
# Prints `tested=true` or `tested=false`, also to $GITHUB_OUTPUT when set, and
# a ::notice:: saying why. Always exits 0 once it has a sha. Needs gh and jq,
# GH_TOKEN with contents, pull-requests and actions read, and
# GITHUB_REPOSITORY (default waycar/waycar-app).

set -uo pipefail

sha=${1:-}
repo=${GITHUB_REPOSITORY:-waycar/waycar-app}
hex='^[0-9a-f]{40}([0-9a-f]{24})?$'
[[ $sha =~ $hex ]] || { echo "usage: scripts/ci/pr-tested-tree.sh <full commit sha>" >&2; exit 2; }
tmp=$(mktemp -d "${TMPDIR:-/tmp}/pr-tested-tree.XXXXXX")
trap 'rm -rf "$tmp"' EXIT

answer() {
    echo "::notice title=Merged PR's tested tree::$2"
    echo "tested=$1"
    [ -z "${GITHUB_OUTPUT:-}" ] || echo "tested=$1" >>"$GITHUB_OUTPUT"
    exit 0
}
full() { answer false "every job runs: $*"; }

tree=$(gh api "repos/$repo/commits/$sha" --jq .commit.tree.sha) || full "could not read ${sha:0:12}'s tree"
[[ $tree =~ $hex ]] || full "${sha:0:12} has no tree"

gh api "repos/$repo/commits/$sha/pulls" >"$tmp/pulls" || full "could not list ${sha:0:12}'s pull requests"
pr=$(jq -r --arg sha "$sha" '[.[] | select(.merged_at != null and .merge_commit_sha == $sha and .base.ref == "main")]
    | first // empty | [.number, .head.sha, .head.ref, (.head.repo.full_name // "")] | @tsv' "$tmp/pulls") ||
    full "could not read ${sha:0:12}'s pull requests"
[ -n "$pr" ] || full "${sha:0:12} is no pull request's merge into main (a direct push)"
IFS=$'\t' read -r number head head_ref head_repo <<<"$pr"
[[ $head =~ $hex ]] || full "PR #$number has no head commit"

gh api "repos/$repo/actions/workflows/ci.yml/runs?event=pull_request&head_sha=$head&status=success&per_page=100" >"$tmp/runs" ||
    full "could not list PR #$number's CI runs"
run=$(jq -r --arg head "$head" --arg ref "$head_ref" --arg from "$head_repo" '[.workflow_runs[]
    | select(.event == "pull_request" and .conclusion == "success" and .head_sha == $head
        and .head_branch == $ref and .head_repository.full_name == $from)]
    | max_by([.run_started_at, .id]) // empty | .id' "$tmp/runs") || full "could not read PR #$number's CI runs"
[[ $run =~ ^[0-9]+$ ]] || full "PR #$number has no successful CI run on its head ${head:0:12}"

gh run download "$run" --repo "$repo" --name tested-tree --dir "$tmp/artifact" >/dev/null 2>&1 ||
    full "PR #$number's CI run $run left no tested-tree artifact"
tested=$(head -c 200 "$tmp/artifact/tested-tree" 2>/dev/null | tr -d '\n')
[[ $tested =~ $hex ]] || full "PR #$number's CI run $run recorded no tree"
[ "$tested" = "$tree" ] ||
    full "PR #$number's CI run $run tested tree ${tested:0:12}, but ${sha:0:12} has ${tree:0:12} (main moved after that run)"
answer true "PR #$number's CI run $run passed on this exact tree (${tree:0:12}), so the macOS jobs are skipped"
