# 2026-11-30 — Open-source launch articles

- **Worked:** recount every number from git before publishing a dated
  draft: since the cut, commit counts span two histories (the private
  archive up to the cut, then the public repository from its one root
  commit), so add both and leave out Dependabot and the root.
- **Broke:** ADR 0021 kept the morning's first older-base count (65–73)
  after AGENTS.md and the SwiftMosh provenance moved to the evening's
  63–73; a fact quoted in several docs needs every copy changed together.
- **Watch out:** an article dated for a later day is left out of any build
  before that day, so a push the evening before ships nothing; the page
  appears only with the first deploy after midnight New York time (the
  daily one is 14:17 UTC). Preview such an article by building with its
  date set to today, then restore the file.
