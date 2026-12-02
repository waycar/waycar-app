#!/usr/bin/env python3
"""Which workflows a pull request against main starts, by their pull_request trigger.

    git diff --name-only <base>...<head> | scripts/landing-workflows.py <head>

Prints the path of every `.github/workflows/*.yml` at <head> whose `on.pull_request` trigger accepts a PR into
`main` changing the files listed on stdin, by GitHub's filter rules: `branches` and `branches-ignore` against main,
`types` (the default opened, synchronize and reopened), `paths` (some file matches) and `paths-ignore` (some file
is left over). In a pattern `*` stops at `/`, `**` does not, `?` is one character, a leading `!` negates, and the
last matching pattern decides. scripts/open-landing-pr.sh waits for a run of each before it merges, so a run
GitHub has not registered yet is waited for rather than missed.

It reads the block style the workflows here use (`on:` at the top, two-space keys, `- item` lists or `[a, b]`);
it needs no YAML library.
"""

from __future__ import annotations

import re
import subprocess
import sys
from itertools import takewhile


def glob(pattern: str) -> re.Pattern[str]:
    out, i = "", 0
    while i < len(pattern):
        if pattern.startswith("**/", i):
            out, i = out + "(?:.*/)?", i + 3
        elif pattern.startswith("**", i):
            out, i = out + ".*", i + 2
        else:
            out, i = out + {"*": "[^/]*", "?": "[^/]"}.get(pattern[i], re.escape(pattern[i])), i + 1
    return re.compile(out + r"\Z")


def matches(name: str, patterns: list[str]) -> bool:
    hit = False
    for pattern in patterns:
        if glob(pattern.removeprefix("!")).match(name):
            hit = not pattern.startswith("!")
    return hit


def value(text: str) -> str:
    return text.split(" #")[0].strip().strip("'\"")


# Lines as (indent, text), without blanks and comments.
Lines = list[tuple[int, str]]


def lines_of(text: str) -> Lines:
    return [(len(l) - len(l.lstrip()), l.strip()) for l in text.splitlines() if l.strip() and not l.strip().startswith("#")]


def children(lines: Lines, at: int) -> Lines:
    return list(takewhile(lambda line: line[0] > lines[at][0], lines[at + 1 :]))


def key_at(lines: Lines, indent: int, key: str) -> int | None:
    return next((i for i, (d, t) in enumerate(lines) if d == indent and re.match(rf"[\"']?{re.escape(key)}[\"']?:", t)), None)


def items(trigger: Lines, indent: int, key: str) -> list[str] | None:
    at = key_at(trigger, indent, key)
    if at is None:
        return None
    inline = value(trigger[at][1].split(":", 1)[1])
    if inline.startswith("["):
        return [value(v) for v in inline.strip("[]").split(",") if v.strip()]
    return [value(t[1:]) for _, t in children(trigger, at) if t.startswith("-")]


def starts(text: str, files: list[str]) -> bool:
    lines = lines_of(text)
    on = key_at(lines, 0, "on")
    if on is None:
        return False
    inline = lines[on][1].split(":", 1)[1].split(" #")[0]
    if inline.strip():  # on: pull_request, on: [push, pull_request]
        return re.search(r"\bpull_request\b(?!_)", inline) is not None
    block = children(lines, on)
    at = key_at(block, 2, "pull_request")
    if at is None:
        return False
    trigger = children(block, at)
    branches, branches_ignore = items(trigger, 4, "branches"), items(trigger, 4, "branches-ignore")
    if branches is not None and not matches("main", branches):
        return False
    if branches_ignore and matches("main", branches_ignore):
        return False
    types = items(trigger, 4, "types")
    if types is not None and not {"opened", "synchronize", "reopened"} & set(types):
        return False
    paths, paths_ignore = items(trigger, 4, "paths"), items(trigger, 4, "paths-ignore")
    if paths is not None and not any(matches(f, paths) for f in files):
        return False
    if paths_ignore is not None and files and all(matches(f, paths_ignore) for f in files):
        return False
    return True


def git(*args: str) -> str:
    return subprocess.run(["git", *args], check=True, capture_output=True, text=True).stdout


def main() -> int:
    if len(sys.argv) != 2:
        print(__doc__.strip().splitlines()[2], file=sys.stderr)
        return 2
    head = sys.argv[1]
    files = [f for f in sys.stdin.read().splitlines() if f]
    listing = subprocess.run(["git", "ls-tree", "--name-only", f"{head}:.github/workflows"], capture_output=True, text=True)
    for name in listing.stdout.split():
        path = f".github/workflows/{name}"
        if name.endswith((".yml", ".yaml")) and starts(git("show", f"{head}:{path}"), files):
            print(path)
    return 0


if __name__ == "__main__":
    sys.exit(main())
