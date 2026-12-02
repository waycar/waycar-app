# 2026-12-02 — Remote file Host routing

- **Worked:** inject the matched Host's reader and home together so previews,
  linked Markdown and gallery copies share the same path resolution.
- **Broke:** putting reader closures in a local tuple makes them escaping;
  the read helper's closure parameters need `@escaping`, even for a local tuple.
- **Watch out:** `EventsSession.withTransport` can wait for a replacement;
  machine-name probes must check Connected first, bound their wait, and
  contain exec failures so a link cannot request transport recovery.
