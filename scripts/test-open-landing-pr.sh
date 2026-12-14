#!/usr/bin/env bash
#
# Tests scripts/open-landing-pr.sh and scripts/pr-assets.sh against a scratch
# repository, a local bare "origin" with a recording pre-push hook, and a fake
# `gh` that keeps pull requests in JSON and merges them with a real merge
# commit in the bare repository. gitleaks and trufflehog are stand-ins in a
# scratch HOME's ~/.local/bin, off PATH, where the scripts must find them.
# Nothing here reaches GitHub.
#
#   scripts/test-open-landing-pr.sh

set -euo pipefail

scripts=$(cd "$(dirname "$0")" && pwd)
T=$(mktemp -d "${TMPDIR:-/tmp}/test-open-landing-pr.XXXXXX")
trap 'rm -rf "$T"' EXIT
export FAKE=$T/fake ORIGIN=$T/origin.git WORK=$T/work
mkdir -p "$FAKE" "$T/bin" "$T/ops/scripts/oss" "$T/home/.local/bin"
export GIT_AUTHOR_NAME=Test GIT_AUTHOR_EMAIL=test@example.invalid GIT_COMMITTER_NAME=Test GIT_COMMITTER_EMAIL=test@example.invalid
export GIT_CONFIG_GLOBAL=$T/gitconfig GIT_CONFIG_NOSYSTEM=1
export WAYCAR_OPS=$T/ops PATH="$T/bin:$PATH" HOME=$T/home SCANNERS_LOG=$T/scanners.log
repo=waycar/waycar-app

cat >"$T/bin/gh" <<'PY'
#!/usr/bin/env python3
# A fake gh: the subcommands open-landing-pr.sh uses, with state in $FAKE.
import json, os, re, subprocess, sys

FAKE, ORIGIN, WORK = os.environ["FAKE"], os.environ["ORIGIN"], os.environ["WORK"]
args = sys.argv[1:]
with open(f"{FAKE}/calls.log", "a") as log:
    log.write("gh " + " ".join(args) + "\n")

def load(name, default):
    try:
        with open(f"{FAKE}/{name}") as f:
            return json.load(f)
    except FileNotFoundError:
        return default

def save(name, value):
    with open(f"{FAKE}/{name}", "w") as f:
        json.dump(value, f)

def git(*a, cwd=ORIGIN):
    return subprocess.run(["git", *a], cwd=cwd, check=True, capture_output=True, text=True).stdout.strip()

def tip(branch):
    out = subprocess.run(["git", "rev-parse", "--verify", "-q", f"refs/heads/{branch}"], cwd=ORIGIN, capture_output=True, text=True)
    return out.stdout.strip() or None

def opt(name, default=None):
    return args[args.index(name) + 1] if name in args else default

def emit(value):
    if "--jq" in args:
        sys.stdout.write(subprocess.run(["jq", "-r", opt("--jq")], input=json.dumps(value), capture_output=True, text=True, check=True).stdout)
    else:
        print(json.dumps(value))

def flag(name):
    path = f"{FAKE}/{name}"
    if os.path.exists(path):
        os.remove(path)
        return True
    return False

prs = load("prs.json", [])
def find(number):
    pr = next(p for p in prs if p["number"] == int(number))
    if pr["state"] == "OPEN" and tip(pr["headRefName"]):
        pr["headRefOid"] = tip(pr["headRefName"])  # GitHub follows pushes
    return pr

cmd = args[:2]
if cmd == ["pr", "list"]:
    out = [p for p in prs if opt("--head") in (None, p["headRefName"])]
    if opt("--state", "open") == "open":
        out = [p for p in out if p["state"] == "OPEN"]
    emit(out)
elif cmd == ["pr", "create"]:
    head = opt("--head")
    if not tip(head):
        sys.exit(f"no branch {head}")
    number = len(prs) + 1
    prs.append({"number": number, "state": "OPEN", "headRefName": head, "headRefOid": tip(head), "baseRefName": "main", "isDraft": False,
                "mergeable": "MERGEABLE", "mergeCommit": None, "title": opt("--title"),
                "body": open(opt("--body-file")).read(), "url": f"https://github.com/{opt('--repo')}/pull/{number}"})
    save("prs.json", prs)
    print(prs[-1]["url"])
elif cmd == ["pr", "edit"]:
    pr = find(args[2])
    pr.update(title=opt("--title"), body=open(opt("--body-file")).read())
    save("prs.json", prs)
elif cmd == ["pr", "view"]:
    emit(find(args[2]))
elif cmd == ["pr", "merge"]:
    pr = find(args[2])
    if "--merge" not in args or pr["state"] != "OPEN":
        sys.exit("refused")
    if pr["headRefOid"] != opt("--match-head-commit"):
        sys.exit("Head branch was modified. Review and try the merge again.")
    tree = git("merge-tree", "--write-tree", "refs/heads/main", pr["headRefOid"])
    merge = git("commit-tree", tree, "-p", "refs/heads/main", "-p", pr["headRefOid"], "-m", f"Merge pull request #{pr['number']}")
    git("update-ref", "refs/heads/main", merge)
    pr.update(state="MERGED", mergeCommit={"oid": merge})
    save("prs.json", prs)
    if flag("land_more"):  # the lander lands again meanwhile
        git("commit", "-q", "--allow-empty", "-m", "a newer landing", cwd=WORK)
    if flag("diverge"):  # someone resets local main
        git("reset", "-q", "--hard", "HEAD~1", cwd=WORK)
        git("commit", "-q", "--allow-empty", "-m", "rewritten", cwd=WORK)
elif cmd == ["run", "rerun"]:
    # The jobs start over: swap in what they report next, and run a poll.
    for name in ("checks", "runs", "jobs"):
        if os.path.exists(f"{FAKE}/after_rerun_{name}.json"):
            os.replace(f"{FAKE}/after_rerun_{name}.json", f"{FAKE}/{name}.json")
        if os.path.exists(f"{FAKE}/rerun_then_{name}.json"):  # what the poll after that sees
            os.replace(f"{FAKE}/rerun_then_{name}.json", f"{FAKE}/then_{name}.json")
    save("pending_polls", 1)
elif cmd[0] == "api":
    path = next(a for a in args[1:] if not a.startswith("-") and a != opt("--jq"))
    if m := re.match(r"repos/[^/]+/[^/]+/commits/([0-9a-f]+)/check-runs", path):
        if flag("move_head"):  # someone pushes to the PR branch while it waits
            pr = next(p for p in prs if p["state"] == "OPEN")
            moved = git("commit-tree", f"{pr['headRefOid']}^{{tree}}", "-p", pr["headRefOid"], "-m", "pushed by someone")
            git("update-ref", f"refs/heads/{pr['headRefName']}", moved)
        if flag("reset_main"):  # someone resets local main while it waits
            git("reset", "-q", "--hard", "HEAD~1", cwd=WORK)
        polls = load("pending_polls", 0)
        if polls > 0:
            save("pending_polls", polls - 1)
            emit({"check_runs": [{"name": "Build & test (iOS Simulator)", "status": "in_progress", "conclusion": None}]})
        else:
            emit({"check_runs": load("checks.json", [])})
            for name in ("checks", "runs", "jobs"):  # what the next poll sees
                if os.path.exists(f"{FAKE}/then_{name}.json"):
                    os.replace(f"{FAKE}/then_{name}.json", f"{FAKE}/{name}.json")
    elif re.match(r"repos/[^/]+/[^/]+/commits/[0-9a-f]+/status(\?|$)", path):
        emit({"statuses": load("statuses.json", [])})
    elif m := re.match(r"repos/[^/]+/[^/]+/actions/runs/(\d+)/jobs", path):
        if os.path.exists(f"{FAKE}/jobs_fail"):
            sys.exit("HTTP 502")
        emit({"jobs": load("jobs.json", {}).get(m.group(1), [])})
    elif m := re.match(r"repos/[^/]+/[^/]+/check-runs/(\d+)/annotations", path):
        emit(load("annotations.json", {}).get(m.group(1), []))
    elif re.match(r"repos/[^/]+/[^/]+/actions/runs", path):
        sha = re.search(r"head_sha=([0-9a-f]+)", path).group(1)
        mine = sorted((p for p in prs if p["headRefOid"] == sha), key=lambda p: p["state"] != "OPEN")
        branch = mine[0]["headRefName"] if mine else "none"
        emit({"workflow_runs": json.loads(json.dumps(load("runs.json", [])).replace("__BRANCH__", branch))})
    elif m := re.match(r"repos/[^/]+/[^/]+/issues/(\d+)/comments", path):
        pr = find(m.group(1))
        text = json.dumps(load("comments.json", [])).replace("__PR__", str(pr["number"])).replace("__SHA__", pr["headRefOid"])
        emit(json.loads(text))
    elif m := re.match(r"repos/[^/]+/[^/]+/pulls/(\d+)/files", path):
        pr = find(m.group(1))
        names = git("diff", "--name-only", f"refs/heads/main...{pr['headRefOid']}").split()
        emit([{"filename": n} for n in names])
    else:
        sys.exit(f"fake gh: unexpected api {path}")
else:
    sys.exit(f"fake gh: unexpected {' '.join(args)}")
PY
chmod +x "$T/bin/gh"

# The ops scanner stand-in: logs that it ran, fails on a marker word.
cat >"$T/ops/scripts/oss/scan.py" <<'PY'
import pathlib, sys
open(pathlib.Path(__file__).with_name("ran"), "a").write("ran\n")
if any("PRIVATE-NAME" in p.read_text() for p in pathlib.Path(sys.argv[-1]).iterdir()):
    sys.exit("ops scan: private name")
PY

# gitleaks and trufflehog stand-ins: they log their calls; gitleaks finds a
# marker word.
cat >"$T/home/.local/bin/gitleaks" <<'SH'
#!/bin/sh
echo "gitleaks $*" >>"$SCANNERS_LOG"
! grep -rqs GITLEAKS-FINDING "$2"
SH
cat >"$T/home/.local/bin/trufflehog" <<'SH'
#!/bin/sh
echo "trufflehog $*" >>"$SCANNERS_LOG"
SH
chmod +x "$T/home/.local/bin/gitleaks" "$T/home/.local/bin/trufflehog"
# PATH without any folder that holds a real gitleaks or trufflehog.
bare_path=$(IFS=:; for d in $PATH; do [ -x "$d/gitleaks" ] || [ -x "$d/trufflehog" ] || printf '%s:' "$d"; done)
bare_path=${bare_path%:}

git init -q --bare -b main "$ORIGIN"
git clone -q "$ORIGIN" "$WORK" 2>/dev/null
cd "$WORK"
cat >.git/hooks/pre-push <<SH
#!/bin/sh
[ ! -e "$T/hook.refuse" ] || { echo "guard: refused" >&2; exit 1; }
while read -r local_ref local_sha remote_ref remote_sha; do echo "\$local_sha \$remote_ref" >>"$T/hook.log"; done
SH
chmod +x .git/hooks/pre-push
echo base >README.md
mkdir -p .github/workflows
printf 'name: Scan\non:\n  pull_request:\n  push:\n    branches: [main]\n' >.github/workflows/scan.yml
printf 'name: CI\non:\n  pull_request:\n    paths:\n      - Sources/**\n' >.github/workflows/ci.yml
git add README.md .github
git commit -q -m base
git push -q origin main

pass=0
fail=0
ok() { echo "ok: $1"; pass=$((pass + 1)); }
bad() { echo "FAIL: $1 (the script's last words: $(tail -1 "$T/err" 2>/dev/null))" >&2; fail=$((fail + 1)); }
check() { local name=$1; shift; if "$@"; then ok "$name"; else bad "$name"; fi; }

body=$T/pr.md
printf '## Why\n\nA reason.\n\n## Checked\n\n- a test\n' >"$body"
land() { git commit -q --allow-empty -m "${1:-a landing}"; git rev-parse HEAD; }
# Runs the script; its status lands in $status, its stderr in $T/err.
run() {
    status=0
    "$scripts/open-landing-pr.sh" --title "fix: a change" --body-file "$body" --poll 0 --deadline 60 "$@" >"$T/out" 2>"$T/err" || status=$?
}
origin_tip() { git -C "$ORIGIN" rev-parse --verify -q "refs/heads/$1" || true; }
pr_field() { jq -r ".[] | select(.number == $1) | .$2" "$FAKE/prs.json"; }
green() {
    echo '[{"name":"Secret scan","status":"completed","conclusion":"success"},{"name":"Build & test (iOS Simulator)","status":"completed","conclusion":"success"},{"name":"Deploy","status":"completed","conclusion":"skipped"}]' >"$FAKE/checks.json"
    echo '[{"name":"Scan","path":".github/workflows/scan.yml","event":"pull_request","head_branch":"__BRANCH__","status":"completed","conclusion":"success"}]' >"$FAKE/runs.json"
}
review() { # verdict p0 p1 route
    printf '[{"user":{"login":"someone","type":"User"},"html_url":"u0","body":"<!-- waycar-review-state:ready pr=__PR__ sha=__SHA__ v=2 p0=0 p1=0 route=landing -->"},{"user":{"login":"waycar-review[bot]","type":"Bot"},"html_url":"https://github.com/r/pull/__PR__#c","body":"### Waycar review\\n<!-- waycar-review-state:%s pr=__PR__ sha=__SHA__ v=2 p0=%s p1=%s route=%s -->"}]' "$@" >"$FAKE/comments.json"
}
merges() { grep -c "^gh pr merge" "$FAKE/calls.log" || true; }

# --- nothing to land -------------------------------------------------------
run --id 100 --merge
check "nothing to land exits 0" [ "$status" = 0 ]
check "nothing to land says so" grep -q "nothing to land" "$T/err"
check "nothing to land opens nothing" [ ! -e "$FAKE/prs.json" ]

# --- dry run ---------------------------------------------------------------
c1=$(land "fix: first landing")
run --id 101 --merge --dry-run
check "dry run exits 0" [ "$status" = 0 ]
check "dry run prints the push" grep -q "dry-run: git push --quiet origin $c1:refs/heads/land/101" "$T/err"
check "dry run prints the merge" grep -q "match-head-commit $c1" "$T/err"
check "dry run pushes nothing" [ -z "$(origin_tip land/101)" ]
check "dry run opens nothing" [ ! -e "$FAKE/prs.json" ]

# --- open without --merge --------------------------------------------------
run --id 101
check "open exits 0" [ "$status" = 0 ]
check "open prints the PR" grep -qx "https://github.com/$repo/pull/1" "$T/out"
check "open pushes main to land/101" [ "$(origin_tip land/101)" = "$c1" ]
check "the push went through the hook" grep -q "^$c1 refs/heads/land/101$" "$T/hook.log"
check "the PR has the body" [ "$(pr_field 1 body)" = "$(cat "$body")" ]
check "the ops scan ran on the text" [ -e "$T/ops/scripts/oss/ran" ]
check "gitleaks from ~/.local/bin ran on the text" grep -q "^gitleaks dir " "$SCANNERS_LOG"
check "trufflehog from ~/.local/bin ran on the text" grep -q "^trufflehog filesystem " "$SCANNERS_LOG"

# --- --merge resumes, waits for checks and the review, merges, syncs --------
base=$(origin_tip main)
green
echo 2 >"$FAKE/pending_polls"
review ready 0 0 landing
run --id 101 --merge
check "merge exits 0" [ "$status" = 0 ]
check "it waited for the checks" grep -q "waiting for: Build & test" "$T/err"
check "it merged pinned to the head" grep -q "^gh pr merge 1 --repo $repo --merge --match-head-commit $c1$" "$FAKE/calls.log"
check "land/101 is deleted" [ -z "$(origin_tip land/101)" ]
m1=$(origin_tip main)
check "origin main is a merge commit of the old main and the head" [ "$(git -C "$ORIGIN" log -1 --format=%P "$m1")" = "$base $c1" ]
check "local main fast-forwarded to it" [ "$(git rev-parse main)" = "$m1" ]
check "the checkout is clean" [ -z "$(git status --porcelain)" ]

# --- origin moved (a GitHub-side merge), a screenshot ----------------------
other=$T/other
git clone -q "$ORIGIN" "$other"
git -C "$other" commit -q --allow-empty -m "build(deps): a GitHub-side merge"
git -C "$other" push -q origin main
dependabot=$(git -C "$other" rev-parse HEAD)
c2=$(land "feat: second landing")
python3 - "$T/shot.png" <<'PY'
import struct, sys, zlib
def chunk(kind, data):
    return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data))
png = b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", 1, 1, 8, 2, 0, 0, 0)) \
    + chunk(b"tEXt", b"Comment\x00metadata-must-go") + chunk(b"IDAT", zlib.compress(b"\x00\xff\x00\x00")) + chunk(b"IEND", b"")
open(sys.argv[1], "wb").write(png)
PY
printf '## Why\n\nA reason.\n\n## Screenshots\n\n![Console](shot.png)\n' >"$T/shot.md"
review ready 0 0 landing
"$scripts/open-landing-pr.sh" --id 102 --title "feat: a screen" --body-file "$T/shot.md" --merge --poll 0 --deadline 60 >"$T/out" 2>"$T/err" && status=0 || status=$?
assets=$(origin_tip pr-assets)
check "screenshot run exits 0" [ "$status" = 0 ]
check "the image is on pr-assets under the id" git -C "$ORIGIN" cat-file -e "$assets:102/shot.png"
check "pr-assets explains itself" git -C "$ORIGIN" cat-file -e "$assets:README.md"
check "the image lost its text chunk" bash -c "! git -C '$ORIGIN' cat-file blob '$assets:102/shot.png' | grep -aq metadata-must-go"
check "the image push went through the hook" grep -q "^$assets refs/heads/pr-assets$" "$T/hook.log"
check "the body links the pinned raw URL" grep -qF "![Console](https://raw.githubusercontent.com/$repo/$assets/102/shot.png)" <(pr_field 2 body)
m2=$(origin_tip main)
check "the merge carries the GitHub-side commit" git merge-base --is-ancestor "$dependabot" "$m2"
check "the merge carries the second landing" [ "$(git -C "$ORIGIN" log -1 --format=%P "$m2" | cut -d' ' -f2)" = "$c2" ]
check "local main fast-forwarded past both" [ "$(git rev-parse main)" = "$m2" ]
check "pr-assets is an orphan branch" bash -c "! git -C '$ORIGIN' merge-base '$assets' '$m2' >/dev/null"

# --- refusals --------------------------------------------------------------
c3=$(land "fix: third landing")
echo '[{"name":"Secret scan","status":"completed","conclusion":"success"},{"name":"Build & test (iOS Simulator)","status":"completed","conclusion":"failure"}]' >"$FAKE/checks.json"
before=$(merges)
run --id 103 --merge
check "a red check stops it" [ "$status" = 1 ]
check "it names the failed check" grep -q "checks failed on ${c3:0:7}: Build & test (iOS Simulator): failure" "$T/err"
check "a red check merges nothing" [ "$(merges)" = "$before" ]
check "the PR stays open" [ "$(pr_field 3 state)" = OPEN ]

echo '[{"context":"ci/external","state":"failure"}]' >"$FAKE/statuses.json"
green
run --id 103 --merge
check "a failed commit status stops it" grep -q "ci/external: failure" "$T/err"
rm "$FAKE/statuses.json"
echo '[{"name":"Old","path":".github/workflows/scan.yml","event":"pull_request","head_branch":"land/999","status":"completed","conclusion":"failure"},{"name":"Scan","path":".github/workflows/scan.yml","event":"pull_request","head_branch":"land/103","status":"queued","conclusion":null}]' >"$FAKE/runs.json"
review ready 0 0 landing
run --id 103 --merge --deadline 0
check "a queued run on this branch keeps it waiting" grep -q "still waiting for: Scan\. Run" "$T/err"
echo '[]' >"$FAKE/runs.json"
run --id 103 --merge --deadline 0
check "a workflow the PR starts but GitHub has not registered keeps it waiting" grep -q "still waiting for: .github/workflows/scan.yml (not started)\. Run" "$T/err"
check "another branch's runs do not count" bash -c "! grep -q Old '$T/err'"
# Of each workflow only the newest run counts, by its latest attempt's start.
# 2026-12-02: a CI run GitHub left queued for good, then a green one after the
# PR was reopened. No review yet, so it stops there instead of merging.
scan_run() { # id started suite status conclusion
    printf '{"name":"Scan","path":".github/workflows/scan.yml","event":"pull_request","head_branch":"__BRANCH__","id":%s,"run_started_at":"%s","check_suite_id":%s,"status":"%s","conclusion":%s}' "$@"
}
echo "[$(scan_run 46921281620 2026-12-02T17:19:18Z 11 queued null),$(scan_run 47034994224 2026-12-03T04:24:18Z 12 completed '"success"')]" >"$FAKE/runs.json"
jq '. + [{"name":"Build & test (iOS Simulator)","status":"queued","conclusion":null,"check_suite":{"id":11}}]' "$FAKE/checks.json" >"$FAKE/c" && mv "$FAKE/c" "$FAKE/checks.json"
echo '[]' >"$FAKE/comments.json"
run --id 103 --merge --deadline 0
check "a stale queued run and its checks do not block once a newer run passed" grep -q "still waiting for: the Waycar review\. Run" "$T/err"
echo "[$(scan_run 2 2026-12-03T04:24:18Z 12 completed '"success"'),$(scan_run 1 2026-12-02T15:59:16Z 11 completed '"cancelled"')]" >"$FAKE/runs.json"
jq '. + [{"name":"Build & test (iOS Simulator)","status":"completed","conclusion":"cancelled","check_suite":{"id":11}}]' "$FAKE/checks.json" >"$FAKE/c" && mv "$FAKE/c" "$FAKE/checks.json"
run --id 103 --merge --deadline 0
check "a replaced run that was cancelled fails nothing" grep -q "still waiting for: the Waycar review\. Run" "$T/err"
echo "[$(scan_run 1 2026-12-02T15:59:16Z 11 completed '"success"'),$(scan_run 2 2026-12-02T15:59:16Z 12 queued null)]" >"$FAKE/runs.json"
run --id 103 --merge --deadline 0
check "a newer queued run keeps it waiting after an older green one" grep -q "still waiting for: Scan, the Waycar review\. Run" "$T/err"
echo "[$(scan_run 2 2026-12-02T15:59:16Z 12 completed '"success"'),$(scan_run 1 2026-12-03T09:00:00Z 11 completed '"failure"')]" >"$FAKE/runs.json"
run --id 103 --merge --deadline 0
check "a re-run of an older run counts as the newest" grep -q "checks failed on ${c3:0:7}: .*Scan: failure" "$T/err"
green
review blocked 0 0 landing
run --id 103 --merge
check "a blocked or too-large review stops it" grep -q "blocked PR #3, or could not review it" "$T/err"
jq '(.[] | select(.number == 3) | .baseRefName) = "release"' "$FAKE/prs.json" >"$FAKE/p" && mv "$FAKE/p" "$FAKE/prs.json"
review ready 0 0 landing
run --id 103 --merge
check "a PR retargeted away from main stops it" grep -q "now targets release, not main" "$T/err"
jq '(.[] | select(.number == 3) | .baseRefName) = "main"' "$FAKE/prs.json" >"$FAKE/p" && mv "$FAKE/p" "$FAKE/prs.json"
touch "$FAKE/reset_main"
run --id 103 --merge
check "local main losing the head stops it before the merge" grep -q "local main no longer holds ${c3:0:7}" "$T/err"
git reset -q --hard "$c3"
green
review needs-changes 0 1 landing
run --id 103 --merge
check "a P1 in the review stops it" [ "$status" = 1 ]
check "it says what the review found" grep -q "found 0 P0 and 1 P1" "$T/err"
review needs-evidence 0 0 maintainer
run --id 103 --merge
check "a review that did not count it as a landing PR stops it" [ "$status" = 1 ]
check "it says so" grep -q "did not count PR #3 as a landing PR (maintainer)" "$T/err"
check "none of them merged" [ "$(merges)" = "$before" ]

review ready 0 0 landing
touch "$FAKE/move_head"
run --id 103 --merge
check "a moved head stops it" [ "$status" = 1 ]
check "it says the head moved" grep -q "head moved" "$T/err"
check "a moved head merges nothing" [ "$(merges)" = "$before" ]
run --id 103 --merge
check "a branch local main lacks is never force-pushed" [ "$status" = 1 ]
check "it says so" grep -q "is never force-pushed" "$T/err"
jq '(.[] | select(.number == 3) | .state) = "CLOSED"' "$FAKE/prs.json" >"$FAKE/p" && mv "$FAKE/p" "$FAKE/prs.json"
run --id 103 --merge
check "a closed PR's id is not reused" grep -q "closed without merging; use a new --id" "$T/err"

echo 1000 >"$FAKE/pending_polls"
run --id 104 --merge --deadline 0
check "the deadline exits 3" [ "$status" = 3 ]
check "it says what it still waits for" grep -q "still waiting for: Build & test" "$T/err"
check "a second landing PR waits for the open one" bash -c "'$scripts/open-landing-pr.sh' --id 105 --title t --body-file '$body' 2>&1 | grep -q 'another landing PR is open: #4 (land/104)'"
echo 0 >"$FAKE/pending_polls"
echo '[]' >"$FAKE/comments.json"
run --id 104 --merge --deadline 0
check "no review of the head yet keeps it waiting" grep -q "still waiting for: the Waycar review" "$T/err"
review ready 0 0 landing
echo '[{"name":"Build & test (iOS Simulator)","status":"completed","conclusion":"success"}]' >"$FAKE/checks.json"
run --id 104 --merge --deadline 0
check "green checks without a passed Secret scan still wait" grep -q "still waiting for: Secret scan" "$T/err"
green
run --id 104 --merge
check "the resumed PR merges" [ "$status" = 0 ]
check "local main caught up" [ "$(git rev-parse main)" = "$(origin_tip main)" ]

# A landing that changes Sources/ also starts the paths-filtered CI workflow.
mkdir -p Sources
echo code >Sources/a.swift
git add Sources
git commit -q -m "feat: some code"
run --id 105 --merge --deadline 0
check "a paths-filtered workflow is waited for when its files change" grep -q "still waiting for: .github/workflows/ci.yml (not started)\. Run" "$T/err"
jq '. + [{"name":"CI","path":".github/workflows/ci.yml","event":"pull_request","head_branch":"__BRANCH__","status":"completed","conclusion":"success"}]' "$FAKE/runs.json" >"$FAKE/r" && mv "$FAKE/r" "$FAKE/runs.json"
run --id 105 --merge
check "then it merges" [ "$status" = 0 ]
green

# A workflow main gained after local main branched counts: GitHub runs the merge ref's.
git -C "$other" pull -q --no-rebase origin main
printf 'name: Late\non:\n  pull_request:\n    paths: [late/**]\n' >"$other/.github/workflows/late.yml"
git -C "$other" add .github
git -C "$other" commit -q -m "ci: a workflow main gains on GitHub"
git -C "$other" push -q origin main
mkdir -p late
echo x >late/x
git add late
git commit -q -m "feat: touches late/"
run --id 111 --merge --deadline 0
check "a workflow only main has is waited for" grep -q "still waiting for: .github/workflows/late.yml (not started)\. Run" "$T/err"
jq '. + [{"name":"Late","path":".github/workflows/late.yml","event":"pull_request","head_branch":"__BRANCH__","status":"completed","conclusion":"success"}]' "$FAKE/runs.json" >"$FAKE/r" && mv "$FAKE/r" "$FAKE/runs.json"
run --id 111 --merge
check "then it merges with main's new workflow" [ "$status" = 0 ]
check "and local main has it" git cat-file -e main:.github/workflows/late.yml
green

# .github/ changes are merged by hand; a rerun cleans up.
mkdir -p .github
echo template >.github/pull_request_template.md
git add .github
git commit -q -m "docs: the template"
c6=$(git rev-parse HEAD)
before=$(merges)
run --id 106 --merge
check ".github/ stops it before the merge" [ "$status" = 1 ]
check "it gives the hand merge" grep -q "merge it by hand (gh pr merge 7 --repo $repo --merge --match-head-commit $c6)" "$T/err"
check ".github/ merges nothing" [ "$(merges)" = "$before" ]
gh pr merge 7 --repo "$repo" --merge --match-head-commit "$c6"
run --id 106 --merge
check "a rerun after the hand merge cleans up" [ "$status" = 0 ]
check "it deleted the branch" [ -z "$(origin_tip land/106)" ]
check "it fast-forwarded local main" [ "$(git rev-parse main)" = "$(origin_tip main)" ]

# Local main moves on while the PR merges: the next PR carries it.
c7=$(land "fix: seventh landing")
touch "$FAKE/land_more"
run --id 107 --merge
check "a landing during the merge is not an error" [ "$status" = 0 ]
check "it says the next PR carries it" grep -q "1 commit(s) origin/main lacks: they go in the next landing PR" "$T/err"
check "local main keeps the newer landing" [ "$(git log -1 --format=%s main)" = "a newer landing" ]
newer=$(git rev-parse main)
run --id 108 --merge
check "the next PR carries only the newer landing" [ "$(git -C "$ORIGIN" log -1 --format=%P "$(origin_tip main)" | cut -d' ' -f2)" = "$newer" ]
check "then local main fast-forwards again" [ "$(git rev-parse main)" = "$(origin_tip main)" ]
check "the seventh landing is on main" [ "$(git rev-list --count "$c7" --not "$(origin_tip main)")" = 0 ]

land "fix: ninth landing" >/dev/null
touch "$FAKE/diverge"
run --id 109 --merge
check "a diverged local main stops it after the merge" [ "$status" = 1 ]
check "it says local main diverged" grep -q "has diverged from origin/main" "$T/err"
git reset -q --hard "$(origin_tip main)"

# Text and pushes go through the guards.
land "fix: tenth landing" >/dev/null
printf '## Why\n\nRan on PRIVATE-NAME.\n' >"$T/private.md"
"$scripts/open-landing-pr.sh" --id 110 --title t --body-file "$T/private.md" 2>"$T/err" && status=0 || status=$?
check "the ops scan stops a private name" grep -q "failed the ops scan" "$T/err"
lan=$(printf '192.%s.5.28' 168)
printf '## Checked\n\nOn %s.\n' "$lan" >"$T/lan.md"
"$scripts/open-landing-pr.sh" --id 110 --title t --body-file "$T/lan.md" 2>"$T/err" && status=0 || status=$?
check "the secret scan stops a LAN address" grep -q "failed the secret scan" "$T/err"
token=$(printf 'gh%s_%s' p abcdefghijklmnopqrstuvwxyz0123456789)
"$scripts/open-landing-pr.sh" --id 110 --title "fix: $token" --body-file "$body" 2>"$T/err" && status=0 || status=$?
check "the secret scan reads the title" grep -q "failed the secret scan" "$T/err"
"$scripts/open-landing-pr.sh" --id 110 --title "fix: GITLEAKS-FINDING" --body-file "$body" 2>"$T/err" && status=0 || status=$?
check "a gitleaks finding stops it" grep -q "failed the secret scan" "$T/err"
# 2026-12-06: the agents' PATH lost ~/.local/bin, and every landing skipped
# both scanners with a note. Without them it stops before anything else.
HOME=$T/nowhere PATH=$bare_path "$scripts/open-landing-pr.sh" --id 110 --title t --body-file "$body" 2>"$T/err" && status=0 || status=$?
check "no scanners stops it" [ "$status" = 1 ]
check "it says which one is missing" grep -q "gitleaks is not installed" "$T/err"
check "nothing failed text pushed" [ -z "$(origin_tip land/110)" ]
touch "$T/hook.refuse"
run --id 110
check "a refusing hook stops it" [ "$status" = 1 ]
check "it says the push was refused" grep -q "the push of land/110 was refused" "$T/err"
check "nothing reached land/110" [ -z "$(origin_tip land/110)" ]
rm "$T/hook.refuse"

check "no call ever forced, skipped the hook or used --admin" bash -c "! grep -E -e '--admin|--force|--no-verify' '$FAKE/calls.log'"
check "neither script can force-push or skip the hook" bash -c "! grep -v '^ *#' '$scripts/open-landing-pr.sh' '$scripts/pr-assets.sh' | grep -E -e '--force|--no-verify|push -f|[+][^ ]*:refs/'"

# pr-assets on its own refuses what is not a plain PNG.
printf 'not a png' >"$T/fake.png"
check "pr-assets refuses a non-PNG" bash -c "! '$scripts/pr-assets.sh' issue-1 '$T/fake.png' 2>/dev/null"
cp "$T/shot.png" "$T/bad name.png"
check "pr-assets refuses an odd file name" bash -c "! '$scripts/pr-assets.sh' issue-1 '$T/bad name.png' 2>/dev/null"
check "pr-assets refuses a folder with a slash" bash -c "! '$scripts/pr-assets.sh' a/b '$T/shot.png' 2>/dev/null"
cp "$T/shot.png" "$T/$(printf '10.%s.0.5.png' 1)"
before=$(origin_tip pr-assets)
check "pr-assets scans the names its URLs show" bash -c "'$scripts/pr-assets.sh' issue-1 '$T/$(printf '10.%s.0.5.png' 1)' 2>&1 | grep -q 'failed the secret scan'"
check "pr-assets without the scanners refuses" bash -c "HOME='$T/nowhere' PATH='$bare_path' '$scripts/pr-assets.sh' issue-1 '$T/shot.png' 2>&1 | grep -q 'gitleaks and trufflehog not on PATH; --require-external refuses to skip them'"
check "a refused name pushes nothing" [ "$(origin_tip pr-assets)" = "$before" ]
url=$("$scripts/pr-assets.sh" --dry-run issue-1 "$T/shot.png" 2>/dev/null | cut -f2)
dry=$(echo "$url" | cut -d/ -f6)
check "a dry run prints a URL" [ -n "$dry" ]
check "a dry run leaves no objects behind" bash -c "! git cat-file -e '$dry' 2>/dev/null"
check "a dry run pushes nothing" [ "$(origin_tip pr-assets)" = "$before" ]
(cd "$other" && "$scripts/pr-assets.sh" --dry-run issue-1 "$T/shot.png" >"$T/dry" 2>/dev/null)
check "a dry run from a clone without the assets leaves no ref behind" bash -c "! git -C '$other' rev-parse -q --verify refs/remotes/origin/pr-assets"
check "and no commit behind" bash -c "! git -C '$other' cat-file -e '$(cut -f2 "$T/dry" | cut -d/ -f6)' 2>/dev/null"

# Which workflows a PR starts, by GitHub's filter rules.
wf=$T/workflows
git init -q "$wf"
mkdir -p "$wf/.github/workflows"
printf 'on:\n  pull_request:\n    paths:\n      - "docs/**"\n      - "!docs/private/**"\n' >"$wf/.github/workflows/negated.yml"
printf 'on:\n  pull_request:\n    paths-ignore:\n      - "**/*.md"\n' >"$wf/.github/workflows/ignore.yml"
printf 'on:\n  pull_request:\n    branches: [release]\n' >"$wf/.github/workflows/release.yml"
printf 'on:\n  pull_request:\n    types: [closed]\n' >"$wf/.github/workflows/closed.yml"
printf 'on: [push, pull_request]\n' >"$wf/.github/workflows/inline.yml"
printf 'on:\n  pull_request_target:\n' >"$wf/.github/workflows/target.yml"
printf 'on:\n  pull_request: {paths: [nowhere/**]}\n' >"$wf/.github/workflows/flow.yml"
printf '"on":\n    pull_request:\n' >"$wf/.github/workflows/indented.yml"
git -C "$wf" add .github
git -C "$wf" commit -q -m workflows
starts() { (cd "$wf" && printf '%s\n' "$@" | python3 "$scripts/landing-workflows.py" HEAD | sed 's|.github/workflows/||' | paste -sd ' '); }
check "paths with a negation" [ "$(starts docs/a.md)" = "flow.yml indented.yml inline.yml negated.yml" ]
check "a negated path does not start it" [ "$(starts docs/private/a.md)" = "flow.yml indented.yml inline.yml" ]
check "paths-ignore starts it for one file left over" [ "$(starts docs/private/a.md src/x.c)" = "flow.yml ignore.yml indented.yml inline.yml" ]

# 2026-12-14: a hosted runner pool without capacity cancels jobs with an
# annotation. Only when that is every failure does it re-run them, up to 3 times.
CAP='job was not acquired by Runner of type hosted even after multiple attempts'
reruns() { grep -c "^gh run rerun" "$FAKE/calls.log" || true; }
cap_state() { # check conclusion, annotation message for job 501, run status, run conclusion
    printf '[{"name":"Secret scan","status":"completed","conclusion":"success"},{"name":"Build & test (iOS Simulator)","status":"completed","conclusion":"%s","check_suite":{"id":10}}]' "$1" >"$FAKE/checks.json"
    echo '[{"name":"Scan","path":".github/workflows/scan.yml","event":"pull_request","head_branch":"__BRANCH__","id":900,"run_started_at":"2026-12-14T10:00:00Z","check_suite_id":9,"status":"completed","conclusion":"success"},{"name":"iOS","path":".github/workflows/ios.yml","event":"pull_request","head_branch":"__BRANCH__","id":901,"run_started_at":"2026-12-14T10:00:00Z","check_suite_id":10,"status":"'"${3:-completed}"'","conclusion":"'"${4-$1}"'"}]' >"$FAKE/runs.json"
    echo '{"901":[{"id":501,"name":"Build & test (iOS Simulator)","conclusion":"'"$1"'"}]}' >"$FAKE/jobs.json"
    printf '{"501":[{"message":"%s"}]}' "$2" >"$FAKE/annotations.json"
    rm -f "$FAKE"/after_rerun_*.json "$FAKE"/then_*.json "$FAKE"/rerun_then_*.json "$FAKE/jobs_fail"
}
land "fix: capacity landing" >/dev/null
review ready 0 0 landing
cap_state failure "Process completed with exit code 1."
r0=$(reruns); before=$(merges)
run --id 200 --merge
check "a real failure stops it" [ "$status" = 1 ]
check "it says the check failed" grep -q "checks failed on" "$T/err"
check "a real failure is never re-run" [ "$(reruns)" = "$r0" ]
check "a real failure merges nothing" [ "$(merges)" = "$before" ]

cap_state cancelled "$CAP"
echo '{"901":[{"id":501,"name":"Build & test (iOS Simulator)","conclusion":"cancelled"},{"id":502,"name":"Unit tests","conclusion":"failure"}]}' >"$FAKE/jobs.json"
printf '{"501":[{"message":"%s"}],"502":[{"message":"Process completed with exit code 65."}]}' "$CAP" >"$FAKE/annotations.json"
r0=$(reruns)
run --id 200 --merge
check "a capacity cancel mixed with a real failure stops it" [ "$status" = 1 ]
check "a mixed failure is not re-run" [ "$(reruns)" = "$r0" ]
check "a mixed failure says the checks failed" grep -q "checks failed on" "$T/err"

cap_state cancelled "The operation was canceled."
r0=$(reruns)
run --id 200 --merge
check "any other cancellation stops it" [ "$status" = 1 ]
check "another cancellation is not re-run" [ "$(reruns)" = "$r0" ]

cap_state cancelled "$CAP"
r0=$(reruns); before=$(merges)
run --id 200 --merge
check "capacity that never returns stops it" [ "$status" = 1 ]
check "it re-ran exactly 3 times" [ "$(reruns)" = "$((r0 + 3))" ]
check "it logged attempt 3/3" grep -q "attempt 3/3" "$T/err"
check "it says why it stopped" grep -q "after 3 automatic re-runs" "$T/err"
check "it merged nothing" [ "$(merges)" = "$before" ]
cap_state cancelled "$CAP"
printf '[{"name":"Secret scan","status":"completed","conclusion":"success"},{"name":"Build & test (iOS Simulator)","status":"completed","conclusion":"success"}]' >"$FAKE/after_rerun_checks.json"
sed 's/"cancelled"/"success"/' "$FAKE/runs.json" >"$FAKE/after_rerun_runs.json"
before=$(merges); r0=$(reruns)
: >"$FAKE/calls.log"
run --id 200 --merge
check "a capacity-only cancel is re-run, waited for, and merged" [ "$status" = 0 ]
check "it re-ran the run's failed jobs once" [ "$(reruns)" = 1 ]
check "the rerun names the run" grep -q "^gh run rerun 901 --repo $repo --failed$" "$FAKE/calls.log"
check "it logs the attempt, run and job" grep -q "re-running (attempt 1/3, run 901)" "$T/err"
check "the log names the job" grep -q "no hosted runner for Build & test (iOS Simulator)" "$T/err"
check "it merged after the re-run" grep -q "^gh pr merge" "$FAKE/calls.log"

# A capacity cancel in a run still going: wait for the run, then re-run it.
land "fix: capacity in a running run" >/dev/null
review ready 0 0 landing
cap_state cancelled "$CAP" in_progress ""
printf '[{"name":"Secret scan","status":"completed","conclusion":"success"},{"name":"Build & test (iOS Simulator)","status":"completed","conclusion":"cancelled","check_suite":{"id":10}}]' >"$FAKE/checks.json"
sed 's/"in_progress","conclusion":""/"completed","conclusion":"cancelled"/' "$FAKE/runs.json" >"$FAKE/then_runs.json"
printf '[{"name":"Secret scan","status":"completed","conclusion":"success"},{"name":"Build & test (iOS Simulator)","status":"completed","conclusion":"success"}]' >"$FAKE/after_rerun_checks.json"
sed 's/"cancelled"/"success"/' "$FAKE/then_runs.json" >"$FAKE/after_rerun_runs.json"
: >"$FAKE/calls.log"
run --id 201 --merge
check "a capacity cancel in a running run is waited for, then merged" [ "$status" = 0 ]
check "it never called the run's cancelled job a failure" bash -c "! grep -q 'checks failed' '$T/err'"
check "it waited for the running run" grep -q "waiting for:.*runs with a capacity-cancelled job" "$T/err"
check "it merged after waiting" grep -q "^gh pr merge" "$FAKE/calls.log"

# After the re-run the run is queued again, but its old cancelled check lingers.
land "fix: capacity stale check" >/dev/null
review ready 0 0 landing
cap_state cancelled "$CAP"
echo '{"901":[]}' >"$FAKE/after_rerun_jobs.json"
sed 's/"completed","conclusion":"cancelled"/"queued","conclusion":""/' "$FAKE/runs.json" >"$FAKE/after_rerun_runs.json"
printf '[{"name":"Secret scan","status":"completed","conclusion":"success"},{"name":"Build & test (iOS Simulator)","status":"completed","conclusion":"success"}]' >"$FAKE/rerun_then_checks.json"
sed 's/"queued","conclusion":""/"completed","conclusion":"success"/' "$FAKE/after_rerun_runs.json" >"$FAKE/rerun_then_runs.json"
: >"$FAKE/calls.log"
run --id 202 --merge
check "a re-run still showing its old cancelled check is waited for" [ "$status" = 0 ]
check "it re-ran once, not again" [ "$(reruns)" = 1 ]
check "it did not call the stale check a failure" bash -c "! grep -q 'checks failed' '$T/err'"

# GitHub unreadable while looking at the jobs: not a verdict on the checks.
cap_state cancelled "$CAP"
touch "$FAKE/jobs_fail"
before=$(merges); r0=$(reruns)
land "fix: unreadable jobs" >/dev/null
review ready 0 0 landing
run --id 203 --merge
check "an unreadable jobs endpoint stops it" [ "$status" = 1 ]
check "it says it could not read the run's jobs" grep -q "could not read jobs/annotations of run 901: PR #.* stays open, run this again" "$T/err"
check "it does not blame the checks" bash -c "! grep -q 'checks failed' '$T/err'"
check "it neither re-ran nor merged" [ "$(reruns)" = "$r0" ] && [ "$(merges)" = "$before" ]
rm -f "$FAKE/jobs_fail"

echo "$pass passed, $fail failed"
[ "$fail" = 0 ]
