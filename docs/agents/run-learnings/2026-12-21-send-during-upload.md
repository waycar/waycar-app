# 2026-12-21 — Send while an attachment uploads

- **Worked:** the offline Queued Message path (copies prepared on the
  device, the drain uploads them before the prompt) already gave order,
  persistence, failure and Retry; the change lifted its "Host offline" gate
  and stopped the tray's own upload on take, instead of handing the
  in-flight upload over to the message.
- **Worked:** red proof as a mutant: a `commit-tree` commit restoring only
  the old Send rule, run in the same `mac_run` session as the tip.
- **Worked:** UI proof without a demo flag: a throwaway hosted test puts
  the Composer in a full-screen `makeTestWindow`, drives the store into the
  state with stalled fake uploads, and prints `drawHierarchy` PNGs as
  base64 lines in the log, decoded from `/tmp/mac-run-logs/<run>.log`.
- **Watch out:** the Chat view binds no Attach's staging, so a tray there
  never uploads (`ComposerTray.isActive` is false); and Codex and OpenCode
  transports fell back to the protocol's no-SFTP `stageImage`. Check both
  before assuming a Composer feature works in Chat.
- **Watch out:** the Composer footer has room for about 25 characters on an
  iPhone beside the mic; longer notes truncate.
