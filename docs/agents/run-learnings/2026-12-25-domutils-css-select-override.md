# 2026-12-25 — Dependabot alerts #49, #50, #53: domutils 4.1 via css-select 7

- **Worked:** overriding the consumer instead of the leaf: `css-select`
  ^7.0.0 (built on `domutils` 4) gives one copy each of `domhandler` 6,
  `domutils` 4.1.2 and the rest, where a `domutils` ^4.1.0 override nested
  two `domhandler` majors. svgo's own open PR (svg/svgo#2357) makes the same
  move, a good sign the override is safe.
- **Broke:** the `domutils`-only override: svgo's output stayed the same
  (it passes its own adapter), but `css-select` 6's default adapter threw
  `adapter.isTag is not a function`, since `domutils` 4 dropped domhandler's
  re-exports. Only a direct `selectAll` without an adapter showed it.
- **Watch out:** `createRequire(...).resolve('css-select')` resolves the
  CommonJS entry of a dual package; test both entries on purpose.
  `npx -y node@24 <script>` runs a check on CI's Node without installing it.
- Folded the css-what run's lessons (2026-12-14) and these into
  `apps/web/README.md` "Dependency overrides".
