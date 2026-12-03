# Changelog

All notable changes to Waycar are documented here first: unreleased entries
go under [Unreleased] below. `make publish` moves them into
`apps/web/src/content/changelog/<version>.md`, one file per release, and
each release since 1.0.1 is published at waycar.dev/changelog and in
Settings › About › Changelog.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/).
Entries reference the issue that motivated them.

## [Unreleased]

### Added

- Move to Workspace now has **New Workspace…**. Touch and hold an agent,
  name the new Workspace, and the agent moves into it. Leave the name empty
  to use the folder's name. Works with Herdr TUI and tmux.
- Tap a file link like `ssh://me@server/home/me/plan.md` or
  `me@server:~/plan.md` to read it, just like a plain path. Waycar opens it
  from the matching saved Host, and it shows in the files strip under the
  terminal.

### Fixed

- A Host's page no longer keeps a hidden spinner running in the background. (#32)
- Waycar can now fix its Hermes hooks after another tool changes Hermes's
  settings. Update the Waycar Host Tools on your computer to get this. (#33)
- Links in Chat now open only web pages. If a link's text hides where it
  really goes, Waycar asks you first. (#27)
- The Workspace and font menus keep showing your choice after you pick a new
  one. (#29)
- Chat now shows previews only for common image types, like PNG, JPEG and
  HEIC. This makes previews safer. (#26)
- The Earlier message and Newer message buttons now show up when you use
  mosh. (#30)
- If a new agent asks a question when it starts, you answer it in the
  terminal. Waycar now keeps your message until then, so your draft is
  safe. (#28)
- The keyboard button under an Agent now turns off when you tap it to stop
  typing. On an iPad with a narrow window, it used to stay purple.
- On iPhone, the Back button on an Agent no longer sits under the clock,
  where it was hard to tap.
- On an iPad in a window, Back now sits next to the red, yellow and green
  window buttons, not under them.
- Move to Workspace no longer lists Workspaces from other runtimes on the
  same computer. Moving an agent there used to fail.
