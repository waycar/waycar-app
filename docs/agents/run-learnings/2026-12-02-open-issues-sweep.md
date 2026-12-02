# 2026-12-02 — Open issues sweep: one Jump Host deadline (#15), old repo triage

- **Worked:** `connectThrough` now recomputes the time left before the
  target handshake (#15). The red proof needed no load:
  `holdNextChannelOpenSlotForTesting` holds the forwarding open, and a
  loopback listener that accepts and never sends a banner stalls the
  handshake. Reverted, the test took 56 s against a 40 s bound; fixed, 32 s.
- **Worked:** the `[WaycarSSH]` diagnostic lines name the phase a deadline
  hit (`direct-tcpip open … timed out` against `handshake … over the Jump
  Host transport timed out`); grep passing runs' logs to see which phase a
  test normally hits.
- **Worked:** triaging a retired repo's issues with four read-only agents,
  one batch each, every verdict cited at a file:line on current main: 39
  items sorted in minutes, and most were already fixed.
- **Watch out:** a sub-second deadline that must first outlast an sshd round
  trip measures the runner: size it with `.sshdBudget`, and bound the
  elapsed time by the deadline plus slack.
- **Watch out:** a new package-lane test changes three places: the pinned
  name list and count in `scripts/run-ci-ios-tests.sh`, and the counts in
  `Packages/WaycarSSH/README.md`.
