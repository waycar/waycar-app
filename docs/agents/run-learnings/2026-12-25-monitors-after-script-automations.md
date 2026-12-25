# 2026-12-25 — Watchers rebuilt after script automations went away

- **Worked:** an Ultimate update removed script and prompt automations, so the long-running watcher scripts became once-mode checks that one small scheduled conversation runs. A check prints nothing when all is quiet and records what it reported before printing it, so nothing repeats.
- **Worked:** replaying an old red head (`ci-evidence.py --sha <red sha>`) in a scratch state proved the alert path without waiting for a real failure.
- **Broke:** on its first run the monitor model wrote a line ("this first run needs no answer") instead of an empty answer, which wakes `@ultimate` for nothing. A prompt that says plainly that every word is sent, and that a quiet turn ends with zero characters, fixed it.
- **Broke:** a subagent started with `family: 'default'` runs on its parent's model, not on the default family's: a reviewer meant for a strong model ran on the cheap monitor model. Pin the model instead.
- **Watch out:** `automation ask` scripts no longer exist. Wait for CI with one `ci-evidence.py --wait` call as a background command; its exit wakes you.
