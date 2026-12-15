# 2026-12-14 — The "10x": Console list redraws, mosh crypto, optimized device builds

- **Worked:** `Issue.record(...)` with the numbers puts them in the
  `mac_run` card's failure list; the full log is under `/tmp/mac-run-logs/`.
- **Worked:** reading code for "per event" work found nothing big; the
  wins were work repeated per SwiftUI body pass (24 identical list
  derivations) and per 16-byte block (one-shot `CCCrypt`).
- **Watch out:** a Debug build at `-Onone` runs Swift hot paths 2-19x slower
  than Release; judge speed on a device build from `make install` (now
  optimized) or TestFlight, never on a simulator Debug build.
