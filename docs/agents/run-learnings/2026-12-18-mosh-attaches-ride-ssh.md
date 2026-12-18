# 2026-12-18 — Agent attaches rode SSH after 1.3.0: the Host, not the app

- **Broke:** PostHog showed 0 mosh attaches from 1.4.2 on, a clean cut by
  build, so the hunt started in the app's mosh choice. Every attach since
  2026-11-22 went to a new Host with no `mosh-server`; the build change and
  the Host change fell in the same two weeks. `terminal_attach` carries no
  Host, so the data could not tell them apart.
- **Worked:** each Host's herdr log (`~/.config/herdr/herdr-server.log`,
  `terminal attach client connected`) matched the PostHog attach times to the
  millisecond and named the Host; `command -v mosh-server` over a plain SSH
  exec there settled it.
- **Worked:** a real-SSH Console test (`MoshAttachE2ETests`, the production
  SSH session factory, the machine's `mosh-server`) ran in under 5 minutes
  through `mac_run test-ci-app` with a throwaway commit that runs one lane
  and exits; its os_log lines (`[network] terminal attach … over mosh via
  bootstrap`) show up in the xcodebuild log.
- **Watch out:** `log collect --device-udid` needs the device on USB;
  over Wi-Fi pairing it fails with "Device not configured".
