# Changelog

All notable changes to Waycar are documented here first: unreleased entries
go under [Unreleased] below. `make publish` moves them into
`apps/web/src/content/changelog/<version>.md`, one file per release, and
each release since 1.0.1 is published at waycar.dev/changelog and in
Settings › About › Changelog.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/).
Entries reference the issue that motivated them.

## [Unreleased]

### Changed

- You can send a message while its photo or file is still uploading. It
  waits as Queued, shows the upload's progress, and goes out as soon as the
  upload finishes, in order with your other messages.
- Agents open faster. Waycar starts connecting to an Agent's terminal the
  moment you tap it, while the screen is still drawing. Before, it waited
  for the screen first.
- A Host's page now says why it uses SSH instead of mosh, for example
  "Mosh isn't installed on this Host." Below it is one line on how to fix
  it, and Learn More opens the help page.
- After you fix mosh on a Host, Waycar checks again the next time it
  connects. Before, it could keep using SSH for up to a day.

### Fixed

- In Chat Mode, photos and files now upload when you send the message.
  Before, they waited until you opened the terminal again. This includes
  Codex and OpenCode chats.
- Mosh now works on Hosts whose only UTF-8 language setting is the basic
  `C.UTF-8`, which is common on Docker and minimal Linux. Before, mosh could
  not start there, so agents always used SSH.
- Waycar now finds mosh that Homebrew installed on a Mac Host. Before, it
  could miss it and use SSH.
- Testing mosh on a Host without mosh no longer says the UDP handshake
  failed. It now says mosh isn't installed.
- Testing mosh from a Host's page or its edit screen now updates the Host's
  MOSH or SSH badge and its agent sessions. Before, a test could say mosh
  works while agents stayed on SSH.
