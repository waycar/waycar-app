# 2026-12-14 — Dependabot alert #47: css-what 8.1.0 by npm override

- **Worked:** a fix one major past every parent's range (`svgo` 4.1.0, the
  newest, and `css-select` 6 both want `css-what` ^7; `css-select` 7 wants
  ^8 but `svgo` pins ^6) is an `overrides` entry in `apps/web/package.json`,
  then `npm install --package-lock-only`: the lock changes only that
  package's entry and a second run leaves it the same.
- **Worked:** the before/after proof: build once with
  `WAYCAR_PLUGIN_BINARIES` set to binaries built once
  (`scripts/build-plugin-binaries.sh`), copy `dist/` aside, apply, build
  again, `diff -rq`. Only `dist/plugin/*.tar.gz` and `install.sh` differ,
  and they differ on every build (fresh tarball mtimes, hashed names).
- **Watch out:** Astro runs svgo only when the config sets `svgOptimizer`;
  ours sets none, so svgo and `css-what` never run in the site build. To
  exercise them, call svgo's `optimize` on the SVGs directly (with
  `inlineStyles`, which parses selectors) under both trees.
- **Watch out:** `npm explain` and `npm ls` need `node_modules`: run
  `npm ci --include=dev` first, or they report no match.
