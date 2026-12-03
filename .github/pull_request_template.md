<!--
Title: a Conventional Commits subject (`fix:`, `feat:`, `docs:` ...), imperative,
lowercase, describing the user-facing change.
Say why and what in plain words; the code shows how. Keep it short.
Link the issue: `Closes #<n>`, or `refs #<n>` when this only helps. Non-trivial
and agent-written changes need one; small fixes may go straight to a PR.
One change per PR.
-->

Closes #

## Why

<!-- The problem, as a user or maintainer sees it. -->

## What changed

<!-- In plain words, for users; "nothing users see" for internal work. -->

## Screenshots

<!-- For anything people see: iPhone, and iPad where layout matters. Demo data only, never a real host, address or name. Delete this section when nothing is visible. -->

## Checked

<!--
The proof, one line each: what you ran and what you saw.
- `make test-app TEST_FLAGS=...`, `cargo test --locked`, `npm test` and their results.
- The device or simulator and OS you used.
"Tested locally" is not evidence.
-->

## Checklist

- [ ] One change in this PR, and the issue is linked
- [ ] The PR body is up to date with the final change (update it after review feedback, not only in a comment)
- [ ] User-visible change: `CHANGELOG.md` entry under `[Unreleased]`, written for users
- [ ] Plugin package file changed: plugin version bumped (`plugin/herdr-plugin.toml`, `plugin/Cargo.toml`, `Cargo.lock`, `WaycarPluginRequirement.currentVersion`)
- [ ] `project.yml` changed: regenerated `Waycar.xcodeproj` committed
- [ ] Generated files (wire types, demo terminal, brand tokens, screenshots) regenerated, not hand-edited
- [ ] No keys, tokens, host names or personal data in code, fixtures or screenshots
