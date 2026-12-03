# 2026-12-03 — Landing gate, one macOS CI per landing, live-installer retries

- **Broke:** a CI run GitHub left `queued` for good (no jobs, can neither be
  cancelled nor re-run) held the landing PR's merge gate until its
  deadline, because the gate waited for every run of a workflow on the
  head. Now only each workflow's newest run (by its latest attempt's start)
  and that run's check suite count.
- **Worked:** a PR run's `GITHUB_SHA` is its merge ref, and its tree was
  byte-for-byte the tree of the merge commit GitHub made later (PR #39:
  `91aeeb4` and `90e81a9` both `5982bd7`). So a push run can skip the macOS
  jobs when the merged PR's newest green run recorded the same tree.
- **Watch out:** a job skipped by `if:` leaves the run `success`; a job
  whose `needs` was skipped still runs under `if: ${{ !cancelled() && … }}`.
  A gate that fails must never skip the expensive jobs: they run unless
  its output is exactly `true`.
- **Broke:** `curl --retry` does not retry a 404, so a tarball the edge
  served a minute after `install.sh` failed a deploy's live check.
- **Watch out:** zizmor's auditor persona wants an inline comment on each
  elevated `permissions:` line; the default persona only counts it as
  suppressed.
