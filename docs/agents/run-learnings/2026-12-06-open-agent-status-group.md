# 2026-12-06 — The open Agent moves to its new status group

- **Worked:** the open Agent's hold keeps only what opening causes (Done →
  Idle, recency, the unread mark). The view watches the open Agent's live
  status and its id; a change from the last live status re-takes the hold
  (`ConsoleListProjection.held(_:live:was:)`).
- **Broke:** the first version compared the live status with the held one.
  A new Done after the read Idle then matched the held Done and kept the
  old recency. The reviewer caught it; compare each live change instead.
- **Watch out:** watch the open Agent's id with its status. Opening
  another Agent changes the watched value too, and re-taking then (after
  `markRead`) would move a row that was just opened as unread.
