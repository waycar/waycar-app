# 2026-12-02 — Landed work reaches main through a pull request

- **Worked:** a fake `gh` in Python with its state in JSON files, a bare
  local "origin" and a recording pre-push hook test the whole landing PR
  flow in 8 s: the fake merges with a real merge commit
  (`git merge-tree --write-tree`, then `commit-tree`), so the fast-forward
  of local `main` is real too.
- **Worked:** the PR sweeper's state marker carries the P0 and P1 counts and
  the route, so the merge script gates on GitHub's records (the App's own
  comment for the current head), not on a message someone has to read.
- **Watch out:** `gh --jq` runs gojq: named groups `(?<name>…)` in
  `capture` work there and in jq 1.8, and a comment without a match yields
  nothing, not an error.
- **Watch out:** a `grep -q` at the end of a `gh … | grep -q` pipeline under
  `pipefail` can stop gh early and turn a match into a failure; capture the
  output first.
- **Broke:** the first cut trusted too little to be absent: a workflow run
  GitHub registers late, a retargeted base, an oversized PR's review-less
  marker and image file names all slipped past it. The reviewer caught
  each; the merge now waits for a run of every workflow the PR's files
  start, rechecks the base and verdict, and scans the names its URLs show.
- **Worked:** `scripts/landing-workflows.py` reads the path filters without
  a YAML library; it named exactly the workflows GitHub ran on four real
  PRs (Dependabot #20, #22, #24, #25) before the script trusted it.
- **Watch out:** the leak guard's scanners read file names and readable
  bytes only. A screenshot's pixels pass any text a demo fixture did not
  replace, so a person looks at each image before it is uploaded.
