# 2026-12-06 — Landing scans stop without gitleaks or trufflehog

- **Broke:** the agents' PATH lacked `~/.local/bin`, where gitleaks and
  trufflehog live, so every landing PR's text scan printed "not on PATH,
  skipped" and went on (logs show it since 2026-12-02). The pre-push guard
  still ran both only because it puts `~/.local/bin` on PATH itself.
- **Worked:** `scan.py --require-external` for what maintainers push; the
  default stays a skip for contributors and CI. The landing test keeps
  stand-in scanners in a scratch HOME's `~/.local/bin`, off PATH, so it
  proves the lookup, and it fails against the old scripts.
- **Watch out:** a "skipped" line in a scan before a public push is a
  failure, not a note. To hide an installed tool in a test, drop the PATH
  folders that hold it and point HOME at a scratch folder.
