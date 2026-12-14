# 2026-12-14 — The "10x": Console list redraws, mosh crypto, optimized device builds

- **Worked:** measure before proposing. A throwaway commit on top of the
  branch, then `mac_run` at that sha, gives real numbers without landing
  anything: a benchmark test plus a changed `test-swiftmosh` recipe
  (`swift test -c release -Xswiftc -enable-testing --filter <Suite>`) for
  the package, and `SWIFT_OPTIMIZATION_LEVEL: "-O"` on the Waycar target's
  `project.yml` settings for app code at `-O` under `test-app`.
- **Worked:** `Issue.record(...)` with the numbers puts them in the
  `mac_run` card's failure list; the full log is under `/tmp/mac-run-logs/`.
- **Worked:** reading code for "per event" work found nothing big; the
  wins were work repeated per SwiftUI body pass (24 identical list
  derivations) and per 16-byte block (one-shot `CCCrypt`).
- **Broke:** `-O` for every target crashes Swift 6.4.2 compiling the test
  target (CoroSplit, `OpenCodeTransportE2ETests`), and `-O` plus whole-module
  in a Debug build failed too. Optimize the app target only, or only device
  builds (the Makefile's `DEVICE_OPTIMIZATION_FLAGS`).
- **Watch out:** a Debug build at `-Onone` runs Swift hot paths 2-19x slower
  than Release; judge speed on a device build from `make install` (now
  optimized) or TestFlight, never on a simulator Debug build.
