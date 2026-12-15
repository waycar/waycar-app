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

- The agent list is much faster when you have many agents. Each update does
  about 15 times less work, so scrolling and search stay smooth. (#57)
- When many agents change at once, the list now shows all their updates
  together, once per screen refresh. This keeps it from stuttering. (#58)
- Long chats open about 6 times faster. You see your newest 40 messages
  first, and older ones show up as you scroll up. (#58)
- The spinning Working orb takes far less work to draw. A list full of
  working agents scrolls more smoothly and uses less battery. (#58)
- Opening an omp agent again shows its usage strip sooner. Waycar now
  downloads only the new part of its session file. It uses less data, and
  the screen no longer stutters. (#58)
- Codex and OpenCode chats use much less data while the agent works. Each
  check for new messages asks for a small page first. (#58)
- Waycar does less work when it starts. It no longer opens every saved chat
  to find old ones to delete. (#58)

### Fixed

- Over mosh, typing catches up much sooner when the network drops a
  keystroke. Before, typing could freeze for more than half a second, even
  on a fast connection. (#57)
- On iPad, the agent you have open now moves to the right group in the list
  when its status changes, for example to Working. Before, it stayed in the
  group it was in when you opened it. (#48)
