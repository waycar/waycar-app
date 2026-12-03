#!/usr/bin/env bash
#
# Tests scripts/ci/pr-tested-tree.sh, the gate that lets ci.yml's push run
# skip its macOS jobs, against a fake `gh` whose answers are files. Nothing
# here reaches GitHub. Its answers are shaped like the real ones for PR #39,
# merged as 90e81a9 after CI run 47034994224 tested the same tree.
#
#   scripts/test-pr-tested-tree.sh

set -euo pipefail

scripts=$(cd "$(dirname "$0")" && pwd)
T=$(mktemp -d "${TMPDIR:-/tmp}/test-pr-tested-tree.XXXXXX")
trap 'rm -rf "$T"' EXIT
export FAKE=$T/fake GITHUB_REPOSITORY=waycar/waycar-app PATH="$T/bin:$PATH"
mkdir -p "$FAKE/artifacts" "$T/bin"

cat >"$T/bin/gh" <<'SH'
#!/usr/bin/env bash
# A fake gh: the calls pr-tested-tree.sh makes, answered from $FAKE.
echo "gh $*" >>"$FAKE/calls.log"
[ ! -e "$FAKE/down" ] || { echo "gh: HTTP 502" >&2; exit 1; }
case "$1 $2" in
    "api repos/waycar/waycar-app/commits/"*/pulls) cat "$FAKE/pulls.json" ;;
    "api repos/waycar/waycar-app/commits/"*) [ "$3 $4" = "--jq .commit.tree.sha" ] && cat "$FAKE/tree" ;;
    "api repos/waycar/waycar-app/actions/workflows/ci.yml/runs?"*) cat "$FAKE/runs.json" ;;
    "run download")
        [ "$4 $5 $6 $7" = "--repo waycar/waycar-app --name tested-tree" ] && [ "$8" = --dir ] || exit 3
        [ -e "$FAKE/artifacts/$3" ] || { echo "no valid artifacts found to download" >&2; exit 1; }
        mkdir -p "$9" && cp "$FAKE/artifacts/$3" "$9/tested-tree" ;;
    *) echo "fake gh: unexpected $*" >&2; exit 3 ;;
esac
SH
chmod +x "$T/bin/gh"

sha=90e81a939ba7f773299623c20dc6847a8c1498fc
head=e769fed32984e44c4a76255c71db186179d80ad3
tree=5982bd7610c4912ba9e78d50e9d767e5107b082a
other=1111111111111111111111111111111111111111

pull() { # merge_commit_sha [base] [head repo]
    printf '[{"number":39,"merged_at":"2026-12-03T08:25:33Z","merge_commit_sha":"%s","base":{"ref":"%s"},"head":{"sha":"%s","ref":"land/279212","repo":{"full_name":"%s"}}}]' \
        "$1" "${2:-main}" "$head" "${3:-waycar/waycar-app}"
}
run_json() { # id started [head repo] [branch]
    printf '{"id":%s,"event":"pull_request","status":"completed","conclusion":"success","head_sha":"%s","head_branch":"%s","head_repository":{"full_name":"%s"},"run_started_at":"%s"}' \
        "$1" "$head" "${4:-land/279212}" "${3:-waycar/waycar-app}" "$2"
}
runs() { local IFS=,; echo "{\"workflow_runs\":[$*]}" >"$FAKE/runs.json"; }
reset() {
    rm -f "$FAKE/down" "$FAKE/artifacts/"*
    echo "$tree" >"$FAKE/tree"
    pull "$sha" >"$FAKE/pulls.json"
    runs "$(run_json 47034994224 2026-12-03T04:24:18Z)"
    echo "$tree" >"$FAKE/artifacts/47034994224"
}

pass=0
fail=0
ok() { echo "ok: $1"; pass=$((pass + 1)); }
bad() { echo "FAIL: $1 (it said: $(cat "$T/out" 2>/dev/null | paste -sd ' '))" >&2; fail=$((fail + 1)); }
check() { local name=$1; shift; if "$@"; then ok "$name"; else bad "$name"; fi; }
gate() {
    status=0
    : >"$T/output"
    GITHUB_OUTPUT=$T/output "$scripts/ci/pr-tested-tree.sh" "${1:-$sha}" >"$T/out" 2>&1 || status=$?
}
skips() { [ "$status" = 0 ] && grep -qx "tested=true" "$T/out" && [ "$(cat "$T/output")" = "tested=true" ]; }
runs_all() { [ "$status" = 0 ] && grep -qx "tested=false" "$T/out" && [ "$(cat "$T/output")" = "tested=false" ] && grep -q "$1" "$T/out"; }

reset
gate
check "the merged PR's green run on the same tree skips the macOS jobs" skips
check "it names the PR and the run" grep -q "PR #39's CI run 47034994224 passed on this exact tree (5982bd7610c4)" "$T/out"

reset
echo "$other" >"$FAKE/artifacts/47034994224"
gate
check "a different tree runs everything" runs_all "tested tree 111111111111, but 90e81a939ba7 has 5982bd7610c4 (main moved after that run)"

reset
echo '[]' >"$FAKE/pulls.json"
gate
check "a direct push runs everything" runs_all "is no pull request's merge into main (a direct push)"

reset
pull "$other" >"$FAKE/pulls.json"
gate
check "a PR merged as another commit runs everything" runs_all "a direct push"

reset
pull "$sha" release >"$FAKE/pulls.json"
gate
check "a PR merged into another branch runs everything" runs_all "a direct push"

reset
runs
gate
check "no successful run on the PR's head runs everything" runs_all "PR #39 has no successful CI run on its head e769fed32984"

reset
runs "$(run_json 47034994224 2026-12-03T04:24:18Z someone/fork)" "$(run_json 47034994225 2026-12-03T04:24:18Z waycar/waycar-app other-branch)"
echo "$tree" >"$FAKE/artifacts/47034994225"
gate
check "a run from another repository or branch does not count" runs_all "no successful CI run"

reset
runs "$(run_json 46921281620 2026-12-02T17:19:18Z)" "$(run_json 47034994224 2026-12-03T04:24:18Z)"
echo "$other" >"$FAKE/artifacts/46921281620"
gate
check "the newest successful run is the one compared" skips
runs "$(run_json 46921281620 2026-12-03T09:00:00Z)" "$(run_json 47034994224 2026-12-03T04:24:18Z)"
gate
check "a re-run counts by its latest start" runs_all "CI run 46921281620 tested tree 111111111111"

reset
rm "$FAKE/artifacts/47034994224"
gate
check "a run without the artifact runs everything" runs_all "CI run 47034994224 left no tested-tree artifact"

reset
echo "not a tree" >"$FAKE/artifacts/47034994224"
gate
check "an artifact without a tree runs everything" runs_all "recorded no tree"

reset
touch "$FAKE/down"
gate
check "gh failing runs everything" runs_all "could not read 90e81a939ba7's tree"

reset
gate "$sha; echo"
check "anything but a full sha is a usage error" [ "$status" = 2 ]

echo "$pass passed, $fail failed"
[ "$fail" = 0 ]
