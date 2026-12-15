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

- The agent list is much faster with many agents. Each update now does
  about 15 times less work, so the list and search stay smooth. (#57)
- The agent list stays smooth when many agents change at once. Their
  updates now land together, once per screen refresh.
- Long chats open about 6 times faster. A chat shows your newest 40
  messages first, and older ones appear as you scroll up. (#58)
- The spinning Working orb now costs almost nothing to show, so a list
  full of working agents uses less battery and scrolls more smoothly. (#58)
- Opening an omp agent again no longer downloads its whole session file to
  show its usage. The usage strip appears sooner, uses less data, and the
  screen no longer stutters while it loads. (#58)
- Codex and OpenCode chats use much less data while the agent works. Each
  check for new messages asks for a small page first. (#58)
- Waycar does less work at launch: it no longer reads every saved chat to
  find old ones to delete. (#58)

### Fixed

- Over mosh, typing catches up much sooner when the network drops a
  keystroke. Before, even a fast connection froze for more than half a
  second. (#57)
- On iPad, the agent you have open now moves to the right group in the list
  when its status changes, for example to Working. Before, it stayed in the
  group it was in when you opened it. (#48)
