# 2026-12-14 — The Console rebuilds once per screen refresh

- **Worked:** pacing at the store boundary, not in the projections. A
  projection's change asks for the next frame (`ConsoleRebuildMachine`);
  the store's own steps still rebuild at once and settle a pending one.
- **Broke:** pacing every change folded connection steps away. The
  reviewer found Chat Marker verification missing a reconnect, mosh fallback
  tagging an old generation, Closed Session links going stale, and an
  unread mark surviving Idle → Working → Idle. Fix: pace only what keeps a
  projection's shape (connection, verification, generation, its panes);
  shape changes and activity on a marked Agent rebuild at once.
- **Worked:** a pacing value tests call back by hand
  (`ConsoleRebuildPacing`), so a burst test asserts "one refresh asked,
  nothing shown until it" without timing.
- **Worked:** reusing #293910's throwaway benchmark from its deleted branch:
  the commit was still in the object store (`git cat-file -t <sha>`).
- **Broke:** 13 app tests on the first full run. Each waited on transport,
  gate or projection state, or on Closed Sessions (recorded as the snapshot
  lands), then read `store.agents` or a Host status at once. One waited for
  a 10 ms `.reconnecting` the list now never shows.
- **Watch out:** the store's published state can lag its projections by
  one refresh. After waiting on anything but the store's own state, call
  `store.settlePendingRebuild()` before reading it. Never call it from
  `rebuild()`'s own steps or from a view's body.
- **Watch out:** a test that waits for a state shorter than one frame (a
  quick reconnect) is racy now: wait for a lasting sign instead, such as
  the new subscription.
