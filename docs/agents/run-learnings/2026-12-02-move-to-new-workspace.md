# 2026-12-02 — New Workspace… in Move to Workspace

- **Worked:** a live herdr API proof with no Mac and no box: the release
  binary named in `herdr.dev/latest.json`, a scratch HOME under `/tmp`,
  `herdr remote-client-bridge </dev/null` to start the server, a short
  Python client on its socket, then `herdr server stop`. On 0.9.5,
  `pane.move` to `new_workspace` built the Workspace around the moved pane
  (same terminal id, no extra shell) and named an unlabelled one after the
  folder.
- **Worked:** an old tmux with no box: Ubuntu 22.04's tmux 3.2a `.deb` from
  archive.ubuntu.com, unpacked with `dpkg-deb -x`, runs on this agent host
  against its own libevent. Drive it on a private socket
  (`-L <name> -f /dev/null`) in control mode (`-u -C attach -f no-output`).
- **Broke:** my first control-mode driver dropped reply lines that start
  with `%`, so a `-P -F '#{pane_id} …'` reply (`%2 @1 $1`) read as empty:
  split replies by `%begin`/`%end` block, never by prefix.
- **Watch out:** `ConsoleStore.workspacesByHost` holds every runtime's
  Workspaces on a Host. Anything that offers Workspace targets filters by
  `ConsoleWorkspace.backend` (`ConsoleBulkActions.moveTargets`); the Move
  list did not, and moves into another runtime failed.
- **Watch out:** this agent host reaches neither the Linux testboxes nor
  their keys. A release binary or distro package in `/tmp` is the quick
  real-binary proof.
