#!/usr/bin/env bash
#
# Open, and with --merge finish, the pull request for work the lander landed:
#
#   scripts/open-landing-pr.sh --id <id> --title <title> --body-file <file> [--merge]
#       [--dry-run] [--deadline 3h] [--poll 30] [--repo OWNER/NAME] [--remote NAME]
#
# @ultimate runs it in the host checkout after a landing (Ultimate lane in
# docs/agents/engineering-workflow.md). Everything local `main` has that
# <remote>/main lacks goes in one pull request:
#
# 1. It scans the title and body for secrets, with gitleaks and trufflehog
#    (and for private names, when the ops checkout's scanner is there),
#    uploads the images the body links by a local path with
#    scripts/pr-assets.sh and points the links at them. Without gitleaks or
#    trufflehog (on PATH or in ~/.local/bin) it stops before anything else.
# 2. It pushes local `main` to `land/<id>`, a plain push through the pre-push
#    hook's leak guard, and opens the pull request against `main`, or updates
#    the open one for this id.
# 3. With --merge it waits until every workflow the PR's files start has a
#    run (scripts/landing-workflows.py), every check of that head has passed
#    (of each workflow, only its newest run and that run's checks count),
#    and the Waycar review of that head qualified it as a landing PR with no
#    P0 or P1 finding. Then it merges with a merge commit pinned to that
#    head, deletes the branch and fast-forwards local `main`. When every
#    failed job only lacked a hosted runner ("job was not acquired by
#    Runner"), it re-runs those jobs and keeps waiting, at most 3 times.
#
# Run it again with the same --id to resume, or to update the PR after a fix
# landed. It stops loudly and leaves the PR open when the head moves, a check
# fails, the review finds a P0 or P1 or could not review it, the PR changes
# .github/ (merge those by hand, then run it again to clean up), its base is
# no longer `main`, another landing PR is open, or local `main` no longer
# holds the head. It never force-pushes and never skips the hook. --dry-run
# fetches, but pushes, opens and merges nothing.
#
# Exit status: 0 done; 1 stopped (the message says why); 2 usage; 3 the
# deadline passed while checks or the review were still pending.

set -euo pipefail

here=$(cd "$(dirname "$0")" && pwd)
repo=waycar/waycar-app
remote=origin
id=
title=
body_file=
merge=0
dry_run=0
deadline=3h
poll=30
review_bot='waycar-review[bot]'
ops=${WAYCAR_OPS:-$HOME/src/waycar-ops}

say() { echo "open-landing-pr: $*" >&2; }
die() { say "$*"; exit 1; }
usage() { sed -n '3,5p' "$0" | sed 's/^# \{0,1\}//' >&2; exit 2; }
# Runs a command that changes something, or only prints it with --dry-run.
write() {
    if [ "$dry_run" = 1 ]; then
        echo "dry-run: $*" >&2
    else
        "$@"
    fi
}
seconds() {
    case $1 in
        *h) echo $((${1%h} * 3600)) ;;
        *m) echo $((${1%m} * 60)) ;;
        *s) echo "${1%s}" ;;
        *) echo "$1" ;;
    esac
}

while [ $# -gt 0 ]; do
    case $1 in
        --id) id=${2:?}; shift 2 ;;
        --title) title=${2:?}; shift 2 ;;
        --body-file) body_file=${2:?}; shift 2 ;;
        --merge) merge=1; shift ;;
        --dry-run) dry_run=1; shift ;;
        --deadline) deadline=${2:?}; shift 2 ;;
        --poll) poll=${2:?}; shift 2 ;;
        --repo) repo=${2:?}; shift 2 ;;
        --remote) remote=${2:?}; shift 2 ;;
        -h|--help) usage ;;
        *) echo "open-landing-pr: unknown argument $1" >&2; usage ;;
    esac
done
[[ $id =~ ^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$ ]] || { echo "open-landing-pr: --id must be a plain name, such as the conversation id" >&2; usage; }
[ -n "$title" ] && [ "${#title}" -le 200 ] && [[ $title != *$'\n'* ]] || { echo "open-landing-pr: --title must be one line of at most 200 characters" >&2; usage; }
[ -s "$body_file" ] || { echo "open-landing-pr: --body-file must name a non-empty file" >&2; usage; }
deadline=$(seconds "$deadline")
[[ $deadline =~ ^[0-9]+$ && $poll =~ ^[0-9]+$ ]] || usage

# Nothing goes public unscanned by gitleaks and trufflehog: the text's scans
# below, the images' and the pre-push guard all run both, so it stops without
# one. On the agent host they live in ~/.local/bin, which an agent's PATH may
# lack.
PATH="$HOME/.local/bin:$PATH"
export PATH
for tool in gitleaks trufflehog; do
    command -v "$tool" >/dev/null || die "$tool is not installed (looked on PATH and in ~/.local/bin); install it before landing, nothing is pushed unscanned"
done

branch=land/$id
tmp=$(mktemp -d "${TMPDIR:-/tmp}/open-landing-pr.XXXXXX")
trap 'rm -rf "$tmp"' EXIT

# The commit a branch is at on the remote, or nothing.
remote_sha() {
    git ls-remote "$remote" "refs/heads/$1" | awk -v ref="refs/heads/$1" '$2 == ref { print $1 }'
}

# Fast-forwards local main to <remote>/main when it can. `landed` is the head
# a PR just merged: local main may have moved past it with newer landings,
# which the next landing PR carries.
sync_main() {
    local landed=${1:-} cur target wt
    cur=$(git rev-parse refs/heads/main)
    target=$(git rev-parse "refs/remotes/$remote/main")
    if [ "$cur" = "$target" ]; then
        say "local main is $remote/main (${cur:0:7})"
    elif git merge-base --is-ancestor "$cur" "$target"; then
        # Through the checkout that has main, so its files follow; else the ref alone.
        wt=$(git worktree list --porcelain | awk '/^worktree /{w=substr($0,10)} /^branch refs\/heads\/main$/{print w; exit}')
        if [ -n "$wt" ]; then
            write git -C "$wt" merge --ff-only --quiet "$target" || die "could not fast-forward main in $wt (above)"
        else
            write git update-ref -m "open-landing-pr: fast-forward" refs/heads/main "$target" "$cur"
        fi
        say "local main fast-forwarded ${cur:0:7} -> ${target:0:7}"
    elif [ -n "$landed" ] && git merge-base --is-ancestor "$landed" "$cur"; then
        say "local main has $(git rev-list --count "$target..$cur") commit(s) $remote/main lacks: they go in the next landing PR"
    else
        die "local main (${cur:0:7}) has diverged from $remote/main (${target:0:7}): find out why before landing more"
    fi
}

# After the merge, on GitHub or by hand: delete the branch and catch up.
finish() {
    local found state merge_commit merged_head at
    found=$(gh pr view "$pr" --repo "$repo" --json state,mergeCommit,headRefOid --jq '[.state, (.mergeCommit.oid // ""), .headRefOid] | @tsv') ||
        die "could not read PR #$pr"
    IFS=$'\t' read -r state merge_commit merged_head <<<"$found"
    [ "$state" = MERGED ] && [ -n "$merge_commit" ] || die "PR #$pr is $state, not merged"
    at=$(remote_sha "$branch")
    if [ "$at" = "$merged_head" ]; then
        write git push --quiet "$remote" --delete "$branch"
    elif [ -n "$at" ]; then
        say "left $branch: it moved to ${at:0:7} after the merge"
    fi
    git fetch --quiet "$remote" main
    if ! { git cat-file -e "$merge_commit^{commit}" 2>/dev/null && git merge-base --is-ancestor "$merge_commit" "refs/remotes/$remote/main"; }; then
        die "$remote/main does not contain PR #$pr's merge commit ${merge_commit:0:7}"
    fi
    say "PR #$pr merged as ${merge_commit:0:7}"
    sync_main "$merged_head"
    echo "$pr_url"
}

git fetch --quiet "$remote" main
base=$(git rev-parse --verify "refs/remotes/$remote/main")
head=$(git rev-parse --verify refs/heads/main)

found=$(gh pr list --repo "$repo" --head "$branch" --state all --limit 10 --json number,state,url \
    --jq 'max_by(.number) // empty | [.number, .state, .url] | @tsv') || die "could not list the PRs of $branch"
IFS=$'\t' read -r pr state pr_url <<<"$found"
case $state in
    MERGED) finish; exit 0 ;;
    CLOSED) die "PR #$pr for $branch was closed without merging; use a new --id" ;;
esac

others=$(gh pr list --repo "$repo" --state open --limit 100 --json number,headRefName \
    --jq ".[] | select((.headRefName | startswith(\"land/\")) and .headRefName != \"$branch\") | \"#\\(.number) (\\(.headRefName))\"") ||
    die "could not list the open PRs"
[ -z "$others" ] || die "another landing PR is open: $(echo "$others" | paste -sd ' '). Finish it first; what landed since goes in the next one"

git merge-base "$base" "$head" >/dev/null || die "local main and $remote/main share no history"
if [ -z "$pr" ] && [ "$(git rev-list --count "$base..$head")" = 0 ]; then
    say "nothing to land: local main has no commit $remote/main lacks"
    sync_main
    exit 0
fi

# Local image links: the paths in ![alt](path) that are not URLs, in order.
python3 - "$body_file" >"$tmp/images" <<'PY'
import re, sys
seen = []
for m in re.finditer(r"!\[[^\]\n]*\]\(([^)\s]+)\)", open(sys.argv[1], encoding="utf-8").read()):
    if not re.match(r"[A-Za-z][A-Za-z0-9+.-]*:", m.group(1)) and m.group(1) not in seen:
        seen.append(m.group(1))
print("\n".join(seen))
PY
links=()
while IFS= read -r link; do
    [ -z "$link" ] || links+=("$link")
done <"$tmp/images"

# Replaces each local image link with the URL in column 2 of $1's lines
# (column 1 is the link as written), writing $2.
rewrite_links() {
    python3 - "$body_file" "$1" "$2" <<'PY'
import sys
body = open(sys.argv[1], encoding="utf-8").read()
for line in open(sys.argv[2], encoding="utf-8").read().splitlines():
    link, url = line.split("\t")
    body = body.replace("](" + link + ")", "](" + url + ")")
open(sys.argv[3], "w", encoding="utf-8").write(body)
PY
}

# The title and body are public for good (GitHub keeps every edit): scan them
# first, with the image links still local, before anything is pushed.
mkdir "$tmp/scan"
printf '%s\n' "$title" >"$tmp/scan/title.txt"
# An image link is scanned as its file name, which its URL will show.
for link in "${links[@]+"${links[@]}"}"; do printf '%s\t%s\n' "$link" "${link##*/}"; done >"$tmp/placeholders"
rewrite_links "$tmp/placeholders" "$tmp/scan/body.md"
python3 "$here/secret-scan/scan.py" --require-external "$tmp/scan" >&2 || die "the title or body failed the secret scan (above); fix the text"
if [ -f "$ops/scripts/oss/scan.py" ]; then
    python3 "$ops/scripts/oss/scan.py" --no-external "$tmp/scan" >&2 || die "the title or body failed the ops scan (above); fix the text"
fi

body=$tmp/body.md
if [ "${#links[@]}" -gt 0 ]; then
    dir=$(cd "$(dirname "$body_file")" && pwd)
    files=()
    for link in "${links[@]}"; do
        case $link in
            /*) files+=("$link") ;;
            *) files+=("$dir/$link") ;;
        esac
    done
    assets=(--repo "$repo" --remote "$remote")
    [ "$dry_run" = 0 ] || assets+=(--dry-run)
    "$here/pr-assets.sh" "${assets[@]}" "$id" "${files[@]}" >"$tmp/uploaded" || die "the image upload failed (above)"
    paste <(printf '%s\n' "${links[@]}") <(cut -f2 "$tmp/uploaded") >"$tmp/urls"
    rewrite_links "$tmp/urls" "$body"
    say "uploaded ${#links[@]} image(s) to pr-assets/$id"
else
    cp "$body_file" "$body"
fi

at=$(remote_sha "$branch")
if [ "$at" != "$head" ]; then
    if [ -n "$at" ] && ! { git cat-file -e "$at^{commit}" 2>/dev/null && git merge-base --is-ancestor "$at" "$head"; }; then
        die "$branch on $remote is at ${at:0:7}, which local main does not contain; it is never force-pushed"
    fi
    write git push --quiet "$remote" "$head:refs/heads/$branch" || die "the push of $branch was refused (above)"
fi

if [ -z "$pr" ]; then
    if [ "$dry_run" = 1 ]; then
        echo "dry-run: gh pr create --repo $repo --base main --head $branch --title <title> --body-file <body>" >&2
        [ "$merge" = 0 ] || echo "dry-run: then wait for every check and the Waycar review of ${head:0:7}, merge with --match-head-commit $head and fast-forward local main" >&2
        exit 0
    fi
    pr_url=$(gh pr create --repo "$repo" --base main --head "$branch" --title "$title" --body-file "$body") ||
        die "gh pr create failed (above)"
    pr_url=$(echo "$pr_url" | tail -1)
    pr=${pr_url##*/}
    [[ $pr =~ ^[0-9]+$ ]] || die "gh pr create printed no pull request URL"
    say "opened $pr_url"
else
    write gh pr edit "$pr" --repo "$repo" --title "$title" --body-file "$body" >/dev/null || die "gh pr edit failed (above)"
    say "updated $pr_url"
fi
if [ "$dry_run" = 1 ]; then
    [ "$merge" = 0 ] || echo "dry-run: then wait for every check and the Waycar review of ${head:0:7}, merge with --match-head-commit $head and fast-forward local main" >&2
    exit 0
fi

# GitHub takes a moment to move the PR to a pushed head.
for _ in 1 2 3 4 5 6 7 8 9 10 11 12; do
    shown=$(gh pr view "$pr" --repo "$repo" --json headRefOid --jq .headRefOid) || die "could not read PR #$pr"
    [ "$shown" != "$head" ] || break
    sleep "$((poll < 5 ? poll : 5))"
done
[ "$shown" = "$head" ] || die "PR #$pr shows head ${shown:0:7}, not the pushed ${head:0:7}"

if [ "$merge" = 0 ]; then
    echo "$pr_url"
    exit 0
fi

changed=$(gh api --paginate "repos/$repo/pulls/$pr/files?per_page=100" --jq '.[] | .filename, (.previous_filename // empty)') ||
    die "could not read PR #$pr's files"
# GitHub runs a PR's workflows as its merge ref has them, so read them there.
merged=$(git merge-tree --write-tree "refs/remotes/$remote/main" "$head") || die "local main does not merge cleanly into $remote/main"
expected=$(printf '%s\n' "$changed" | python3 "$here/landing-workflows.py" "${merged%%$'\n'*}") ||
    die "could not read the workflows of PR #$pr's merge"

# GitHub ends a job as cancelled, with this annotation, when its hosted runner
# pool had no capacity (run 49387619262, 2026-12-14). Nothing ran, so a re-run
# is safe, at most $max_retries times per landing.
capacity_note='job was not acquired by Runner'
retries=0
max_retries=3
# Reads the failed jobs of the newest runs. Returns 0 when every entry of
# failed[] is a failed job carrying that annotation (or its run, or a stale
# check of a run being re-run), 1 when something else failed, 2 when GitHub
# could not be read (capacity_err names the run). Sets rerun_ids and rerun_jobs
# for completed runs, which `gh run rerun --failed` accepts; a run still going
# only sets waiting=1.
capacity_only() {
    local rid suite rname rstatus conclusion jid jname covered=$'\n' f cname _ cconclusion csuite has
    rerun_ids=()
    rerun_jobs=
    waiting=0
    capacity_err=
    while IFS=$'\t' read -r rid suite rname rstatus conclusion; do
        if [ "$rstatus" = completed ]; then
            case $conclusion in failure|cancelled|timed_out) ;; *) continue ;; esac
        fi
        failed_jobs=$(gh api --paginate "repos/$repo/actions/runs/$rid/jobs?per_page=100" \
            --jq '.jobs[] | select(.conclusion == "failure" or .conclusion == "cancelled" or .conclusion == "timed_out") | [.id, .name] | @tsv') ||
            { capacity_err=$rid; return 2; }
        if [ -z "$failed_jobs" ]; then
            [ "$rstatus" != completed ] || return 1
            # Re-run just now: the run is going again, its old checks linger.
            while IFS=$'\t' read -r cname _ cconclusion csuite; do
                [ -n "$suite" ] && [ "$csuite" = "$suite" ] || continue
                case $cconclusion in failure|cancelled|timed_out) covered+=$cname$'\n' ;; esac
            done <<<"$checks"
            covered+=$rname$'\n'
            waiting=1
            continue
        fi
        while IFS=$'\t' read -r jid jname; do
            has=$(gh api "repos/$repo/check-runs/$jid/annotations" \
                --jq "any(.[]; (.message // \"\") | contains(\"$capacity_note\"))") || { capacity_err=$rid; return 2; }
            [ "$has" = true ] || return 1
            covered+=$jname$'\n'
            rerun_jobs+="$jname, "
        done <<<"$failed_jobs"
        covered+=$rname$'\n'
        if [ "$rstatus" = completed ]; then
            rerun_ids+=("$rid")
        else
            waiting=1
        fi
    done < <(cut -f3,4,5,6,7 <<<"$runs")
    for f in "${failed[@]}"; do
        grep -qxF "${f%: *}" <<<"$covered" || return 1
    done
    [ "${#rerun_ids[@]}" -gt 0 ] || [ "$waiting" = 1 ]
}

# Waits for a run of every workflow the PR starts (one GitHub registers late
# is waited for, not missed), for every check run, commit status and
# workflow run of the head to pass, and for the Waycar review of that head.
started=$(date +%s)
last=
while :; do
    found=$(gh pr view "$pr" --repo "$repo" --json state,headRefOid,isDraft,mergeable,baseRefName \
        --jq '[.state, .headRefOid, .isDraft, .mergeable, .baseRefName] | @tsv') || die "could not read PR #$pr"
    IFS=$'\t' read -r state shown draft mergeable base_ref <<<"$found"
    case $state in
        MERGED) finish; exit 0 ;;
        CLOSED) die "PR #$pr was closed" ;;
    esac
    [ "$shown" = "$head" ] || die "PR #$pr's head moved to ${shown:0:7} (pushed ${head:0:7}); nothing merged. Find out who pushed, then run this again"
    [ "$draft" = false ] || die "PR #$pr is a draft"
    [ "$mergeable" != CONFLICTING ] || die "PR #$pr conflicts with main"
    [ "$base_ref" = main ] || die "PR #$pr now targets $base_ref, not main; nothing merged"

    pending=()
    failed=()
    secret_scan=0
    # This branch's PR runs, including ones queued before they have a job.
    # Only each workflow's newest run counts (its latest attempt's start, then
    # its id): a run it replaced, such as one GitHub left queued for good
    # (2026-12-02) before the PR was reopened, blocks nothing, and neither do
    # its check suite's checks.
    runs=$(gh api --paginate "repos/$repo/actions/runs?head_sha=$head&per_page=100" \
        --jq ".workflow_runs[] | select(.event == \"pull_request\" and .head_branch == \"$branch\")
            | [.path, (.run_started_at // .created_at // \"\"), (.id // 0), (.check_suite_id // \"\"), .name, .status, (.conclusion // \"\")] | @tsv") ||
        die "could not read the workflow runs"
    runs=$(sort -t $'\t' -k1,1 -k2,2r -k3,3nr <<<"$runs")
    replaced=$(awk -F '\t' '$1 != "" && seen[$1]++ && $4 != "" { print $4 }' <<<"$runs")
    runs=$(awk -F '\t' '$1 != "" && !seen[$1]++' <<<"$runs")
    checks=$(gh api --paginate "repos/$repo/commits/$head/check-runs?per_page=100" \
        --jq '.check_runs[] | [.name, .status, (.conclusion // ""), (.check_suite.id // "")] | @tsv') || die "could not read the checks"
    if [ -n "$replaced" ]; then
        checks=$(awk -F '\t' 'NR == FNR { gone[$1]; next } !($4 in gone)' <(echo "$replaced") - <<<"$checks")
    fi
    statuses=$(gh api --paginate "repos/$repo/commits/$head/status?per_page=100" \
        --jq '.statuses[] | [.context, "status", .state] | @tsv') || die "could not read the statuses"
    while IFS= read -r workflow; do
        [ -z "$workflow" ] || cut -f1 <<<"$runs" | grep -qxF "$workflow" || pending+=("$workflow (not started)")
    done <<<"$expected"
    while IFS=$'\t' read -r name status conclusion _; do
        [ -n "$name" ] || continue
        if [ "$status" = status ]; then
            case $conclusion in
                success) ;;
                pending) pending+=("$name") ;;
                *) failed+=("$name: $conclusion") ;;
            esac
        elif [ "$status" != completed ]; then
            pending+=("$name")
        else
            case $conclusion in
                success|neutral|skipped) ;;
                *) failed+=("$name: $conclusion") ;;
            esac
            [ "$name/$conclusion" != "Secret scan/success" ] || secret_scan=1
        fi
    done < <(printf '%s\n%s\n%s\n' "$checks" "$statuses" "$(cut -f5- <<<"$runs")")
    if [ "${#failed[@]}" -gt 0 ]; then
        rc=0
        capacity_only || rc=$?
        [ "$rc" != 2 ] || die "could not read jobs/annotations of run $capacity_err: PR #$pr stays open, run this again"
        if [ "$rc" = 0 ]; then
            if [ "${#rerun_ids[@]}" -gt 0 ]; then
                [ "$retries" -lt "$max_retries" ] || die "GitHub found no runner for ${rerun_jobs%, } on ${head:0:7} after $max_retries automatic re-runs: PR #$pr stays open, run this again later"
                retries=$((retries + 1))
                say "no hosted runner for ${rerun_jobs%, }: re-running (attempt $retries/$max_retries, run ${rerun_ids[*]})"
                for rid in "${rerun_ids[@]}"; do
                    gh run rerun "$rid" --repo "$repo" --failed >/dev/null || die "could not re-run run $rid"
                done
                last=
                sleep "$poll"
                continue
            fi
            # Runs still going: re-run needs them completed, so keep polling.
            pending+=("runs with a capacity-cancelled job to finish")
        else
            die "checks failed on ${head:0:7}: $(printf '%s; ' "${failed[@]}")PR #$pr stays open: fix it on a new landing, then run this again"
        fi
    fi
    [ "$secret_scan" = 1 ] || pending+=("Secret scan")

    # The review comment the PR sweeper writes as its GitHub App, edited in
    # place per head; its state marker says what blocks the merge.
    review=$(gh api --paginate "repos/$repo/issues/$pr/comments?per_page=100" --jq ".[]
        | select(.user.login == \"$review_bot\" and .user.type == \"Bot\") | . as \$c
        | (.body | capture(\"<!-- waycar-review-state:(?<verdict>[a-z-]+) pr=$pr sha=(?<sha>[0-9a-f]{40}) v=2 p0=(?<p0>[0-9]+) p1=(?<p1>[0-9]+) route=(?<route>[a-z]+) -->\")) as \$m
        | [\$m.sha, \$m.verdict, \$m.p0, \$m.p1, \$m.route, \$c.html_url] | @tsv" | tail -1) || die "could not read the review comments"
    IFS=$'\t' read -r reviewed verdict p0 p1 route review_url <<<"$review"
    if [ "$reviewed" != "$head" ]; then
        pending+=("the Waycar review")
    elif [ "$verdict" = blocked ]; then
        die "the Waycar review blocked PR #$pr, or could not review it (too large): read it, then merge by hand or fix it on a new landing. $review_url"
    elif [ "$route" != landing ]; then
        die "the Waycar review did not count PR #$pr as a landing PR ($route): look at why (author, head branch, commit identity) before merging by hand. $review_url"
    elif [ "$((p0 + p1))" -gt 0 ]; then
        die "the Waycar review found $p0 P0 and $p1 P1 on ${head:0:7}: fix them on a new landing, then run this again. $review_url"
    fi

    [ "${#pending[@]}" -gt 0 ] || break
    if [ "$(($(date +%s) - started))" -ge "$deadline" ]; then
        say "deadline passed; still waiting for: $(printf '%s, ' "${pending[@]}" | sed 's/, $//'). Run this again to keep waiting"
        exit 3
    fi
    now=$(printf '%s, ' "${pending[@]}" | sed 's/, $//')
    [ "$now" = "$last" ] || say "waiting for: $now"
    last=$now
    sleep "$poll"
done

if grep -q '^\.github/' <<<"$changed"; then
    die "PR #$pr passed every check and the review, but it changes .github/: read the workflow change, merge it by hand (gh pr merge $pr --repo $repo --merge --match-head-commit $head), then run this again with --id $id to clean up"
fi
git merge-base --is-ancestor "$head" refs/heads/main ||
    die "local main no longer holds ${head:0:7}: find out why before merging PR #$pr (it stays open)"
gh pr merge "$pr" --repo "$repo" --merge --match-head-commit "$head" || die "GitHub refused the merge (above); PR #$pr stays open"
finish
