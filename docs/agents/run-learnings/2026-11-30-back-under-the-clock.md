# 2026-11-30 — Back under the clock on iPhone; Back past the iPad window controls

- **Broke:** the Agent read its top edge with `onGeometryChange` placed
  after `.ignoresSafeArea(.container, edges: .top)`. Under the pushed
  screen's clear navigation bar that frame is the bar's bottom edge (116 =
  62 + 54 on a Pro Max), not where the screen draws (0), so the status bar
  padding fell to 0 and Back sat under the clock. Read geometry inside the
  expansion, on the view it lays out.
- **Worked:** a red test in the app's real structure (collapsed
  `NavigationSplitView`, `traitOverrides.horizontalSizeClass = .compact`,
  a scene root whose `WindowReader` attaches `sceneWindow`). The older test
  hosted the screen bare, with no navigation bar, and passed on the bug.
- **Worked:** throwaway `print` diagnostics in the app code plus the local
  mac_run log (`/tmp/mac-run-logs/<run>.log`) found the bad input in one
  run; before/after pictures came from `drawHierarchy` printed as base64
  (pad the log after it, or the card's tail carries the whole image).
- **Watch out:** `containerCornerInsets.topLeading` of a view reaching the
  screen top reports the status bar's corner on iPhone (62 × 62), and
  transient values (30 × 30) while a push lays out. Count a corner as window
  controls only when it reaches below the row (`rowTop`), and decide it in
  `body` from current values, not in the geometry action.
- **Watch out:** windowed iPad mode cannot be reached from `mac_run` (no
  way to switch the simulator's multitasking), so window-control placement
  is covered by arithmetic tests only; the device is the proof.
