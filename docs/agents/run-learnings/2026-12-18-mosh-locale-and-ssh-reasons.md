# 2026-12-18 — mosh on C.UTF-8 Hosts, and why a Host stays on SSH

- **Broke:** mosh-server refused to start on a Host whose only UTF-8 locale
  was `C.utf8` (an Ubuntu 26.04 container): the bootstrap asked for
  `LANG=en_US.UTF-8`. The probe then called the missing banner a failed
  handshake, and a missing `mosh-server` read as "UDP did not complete" on
  the Host page, so the user looked at the firewall.
- **Worked:** the agent host is such a Host: `locale -a` shows only `C`,
  `C.utf8` and `POSIX`, with `mosh-server` and `mosh-client` installed. The
  exact bootstrap line ran there under dash, old and new, and a real
  `mosh-client` (`TERM=xterm`, `stty rows 24 cols 80` inside `script`) saw
  the handshake marker over UDP, all before any Mac time.
- **Watch out:** macOS 27 ignores `PATH_LOCALE` and always has
  `en_US.UTF-8`, so the real-SSH lane simulates a locale-limited Host with
  fixture-bin `locale` and `mosh-server` stubs keyed on a `SetEnv`
  variable of their own sshd. mosh-server's refusal is followed by its
  `locale` listing, so classify on the whole output, never the tail.
- **Watch out:** the probe's `command -v mosh-server` ran without the PATH
  fix the bootstrap uses, so a Mac's Homebrew mosh was invisible to it.
  Probe with the same PATH as the command it gates.
