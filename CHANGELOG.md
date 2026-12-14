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
  about 15 times less work, so the list and search stay smooth.

### Fixed

- Over mosh, typing no longer freezes for more than half a second when
  the network drops a keystroke. It now catches up as fast as standard
  mosh does.
- On iPad, the agent you have open now moves to the right group in the list
  when its status changes, for example to Working. Before, it stayed in the
  group it was in when you opened it. (#48)
