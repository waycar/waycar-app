# 2026-12-02 — Remote file links (`ssh://`, `user@host:/path`) open from the matched Host

- **Worked:** an assessment first, with file:line evidence, then three
  workers: the pure layer (parsing, strip, tap, Host matcher) and the
  Transport probe in parallel on disjoint files, the read wiring after
  both. The second finished branch came in by cherry-pick, not a merge.
- **Worked:** a red-first test written against the base API (`file.path`
  of an scp link), so the red commit compiles and fails for the real
  reason: the strip listed `user@host:/abs/x.md` as a relative path.
- **Broke:** a focused `mac_run` waited 180 min behind eight runs and timed
  out without building; that worker's compile proof came from the combined
  branch instead.
- **Watch out:** Ghostty's matcher hands `ssh://…` back whole and visible,
  but inside `me@box:~/x.md` it matches only `~/x.md`, with
  `isVisibleText: false` (the `:` is no leading boundary). Prefer the drawn
  run's remote reading, or a tap reads the suffix on the Agent's own Host.
- **Watch out:** herdr's attach repaints every row by cursor moves, and the
  strip drops an unrooted word after a cursor move: a new rooted form (a
  remote link) must count as rooted there.
- **Broke:** a reader closure stored in a local tuple escapes, so the read
  helper's closure parameters needed `@escaping`; one Mac round trip spent.
- **Watch out:** `EventsSession.withTransport` can wait for a replacement
  connection: a probe of another Host checks Connected first, bounds its
  wait and passes `retryOnLinkFailure: false`, so a printed link can never
  make a Host reconnect.
