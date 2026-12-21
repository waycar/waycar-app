# 2026-12-19 — Opening an Agent: measured, then started at the tap

- **Worked:** timing on the real path without Instruments: a throwaway
  `PerfProbe` (marks at `NetworkInterval`, `AttachRestorationTrace` and a
  few runner edges, as `CLOCK_REALTIME`) plus a test that builds
  `AgentDetailView` in a window against a scratch Host on the Mac (user-mode
  sshd, real herdr, tmux and mosh-server), run through `mac_run test-app`
  with a throwaway Makefile hook. Host-side wrapper stamps line up with the
  app's because the simulator shares the Mac's clock.
- **Worked:** a 1 ms main-thread sampler in the test host
  (`thread_suspend`, `thread_get_state`, frame-pointer walk with
  `vm_read_overwrite`, no allocation while suspended) stood in for Time
  Profiler.
- **Broke:** the first cold-connect numbers were wrong for the app: the
  probe built its session factory without `connectionMemory`, so it never
  subscribed alongside its ping, which the app does for every Host it has
  connected to before.
- **Watch out:** a detail hosted in a test window needs
  `.environment(\.sceneWindow, …)`, or `startAtIntent` never fires and
  every attach waits for the first layout.
- **Watch out:** on a scratch Host, `SetEnv HOME` does not move sshd's
  working directory (it stays the account's home), `zsh -c` reads only
  `$HOME/.zshenv`, and tmux 3.8a there left stray `-zsh` children after
  grouped-session attaches; find fixture processes by working directory
  and environment, and check `mac_run`'s leftover list after every run.
- **Watch out:** `make install` to a phone on Wi-Fi fails at the very end
  when the phone sleeps during the ~4 min build ("not currently
  reachable"); open a session so a retry rebuilds incrementally.
- **Broke:** two tests of a waiter slept 20 ms "until it registers"; the
  PR review showed they could fire or cancel before registration and miss
  the cleanup they named. Expose a count of registered waiters, wait for it
  with `waitUntil`, and prove the test with a throwaway mutation (cancel
  that leaves its waiter registered).
