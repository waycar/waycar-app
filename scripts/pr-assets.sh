#!/usr/bin/env bash
#
# Host screenshots for pull request and issue descriptions:
#
#   scripts/pr-assets.sh [--repo OWNER/NAME] [--remote NAME] [--dry-run] <folder> <image.png>...
#
# GitHub's API cannot attach files to a PR or issue body, so images live on
# the orphan branch `pr-assets` of the public repository, under <folder>/
# (the PR's landing id, or `issue-<n>`). Prints one line per image,
# `<file><TAB><url>`, with a raw URL pinned to the commit that added it, so a
# link never changes or breaks while the repository exists.
#
# PNG only, at most 5 MB each. Text chunks (tEXt, zTXt, iTXt, eXIf, tIME and
# any other non-image chunk) are stripped first, so the file holds pixels
# only. The folder and file names, which the URLs show, are scanned as text
# first, gitleaks and trufflehog included (on PATH or in ~/.local/bin; it
# fails without them). The push is a plain fast-forward through the pre-push hook, whose
# leak guard checks file names and the bytes it can read; it cannot read text
# drawn into the pixels. Screenshots therefore come from the simulator's demo
# data only, never a real Host, address, name or token: look at every image
# before you upload it. --dry-run writes its objects to a scratch store and
# pushes nothing.

set -euo pipefail

here=$(cd "$(dirname "$0")" && pwd)
repo=waycar/waycar-app
remote=origin
ops=${WAYCAR_OPS:-$HOME/src/waycar-ops}
dry_run=0
branch=pr-assets
max_bytes=$((5 * 1024 * 1024))

die() { echo "pr-assets: $*" >&2; exit 1; }
usage() { sed -n '3,5p' "$0" | sed 's/^# \{0,1\}//' >&2; exit 2; }

while [ $# -gt 0 ]; do
    case $1 in
        --repo) repo=${2:?}; shift 2 ;;
        --remote) remote=${2:?}; shift 2 ;;
        --dry-run) dry_run=1; shift ;;
        -h|--help) usage ;;
        --) shift; break ;;
        -*) echo "pr-assets: unknown option $1" >&2; usage ;;
        *) break ;;
    esac
done
[ $# -ge 2 ] || usage
folder=$1
shift
[[ $folder =~ ^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$ ]] || die "folder must be a plain name (letters, digits, . _ -): $folder"

tmp=$(mktemp -d "${TMPDIR:-/tmp}/pr-assets.XXXXXX")
trap 'rm -rf "$tmp"' EXIT

# Keeps only the chunks that draw the image; fails on anything that is not a
# well-formed PNG.
strip_png() {
    python3 - "$1" "$2" <<'PY'
import struct, sys, zlib
KEEP = {b"IHDR", b"PLTE", b"IDAT", b"IEND", b"tRNS", b"cHRM", b"gAMA", b"iCCP", b"sBIT", b"sRGB", b"bKGD", b"pHYs"}
data = open(sys.argv[1], "rb").read()
if not data.startswith(b"\x89PNG\r\n\x1a\n"):
    sys.exit("not a PNG")
out, pos, end = [data[:8]], 8, False
while pos < len(data) and not end:
    if pos + 12 > len(data):
        sys.exit("truncated PNG")
    length, kind = struct.unpack(">I4s", data[pos:pos + 8])
    chunk = data[pos:pos + 12 + length]
    if len(chunk) != 12 + length or zlib.crc32(chunk[4:-4]) != struct.unpack(">I", chunk[-4:])[0]:
        sys.exit("damaged PNG chunk")
    if kind in KEEP:
        out.append(chunk)
    end = kind == b"IEND"
    pos += 12 + length
if not end:
    sys.exit("PNG without IEND")
open(sys.argv[2], "wb").write(b"".join(out))
PY
}

files=()
names=()
for file in "$@"; do
    [ -f "$file" ] || die "no such file: $file"
    name=$(basename "$file")
    [[ $name =~ ^[A-Za-z0-9][A-Za-z0-9._-]{0,99}\.png$ ]] || die "image names are plain .png names (letters, digits, . _ -): $name"
    for seen in "${names[@]+"${names[@]}"}"; do
        [ "$seen" != "$name" ] || die "two images named $name"
    done
    out="$tmp/$name"
    err=$(strip_png "$file" "$out" 2>&1) || die "$file: ${err##*$'\n'}"
    [ $(($(wc -c <"$out"))) -le "$max_bytes" ] || die "$file is over 5 MB; crop or scale it first"
    files+=("$file")
    names+=("$name")
done

# The names go public in the URLs: the same scans as a PR body.
mkdir "$tmp/names"
printf '%s\n' "${names[@]/#/$folder/}" >"$tmp/names/names.txt"
PATH="$HOME/.local/bin:$PATH"
export PATH
python3 "$here/secret-scan/scan.py" --require-external "$tmp/names" >&2 || die "the folder or an image name failed the secret scan (above)"
if [ -f "$ops/scripts/oss/scan.py" ]; then
    python3 "$ops/scripts/oss/scan.py" --no-external "$tmp/names" >&2 || die "the folder or an image name failed the ops scan (above)"
fi

# Build the commit with a private index: nothing is checked out. A dry run
# keeps its new objects in a scratch store.
if [ "$dry_run" = 1 ]; then
    GIT_ALTERNATE_OBJECT_DIRECTORIES=$(cd "$(git rev-parse --git-common-dir)/objects" && pwd)
    export GIT_ALTERNATE_OBJECT_DIRECTORIES GIT_OBJECT_DIRECTORY="$tmp/objects"
    mkdir -p "$tmp/objects"
fi
parent=
at=$(git ls-remote "$remote" "refs/heads/$branch" | awk -v ref="refs/heads/$branch" '$2 == ref { print $1 }')
if [ -n "$at" ]; then
    # Objects only: no remote-tracking ref may point into a dry run's scratch store.
    git cat-file -e "$at^{commit}" 2>/dev/null || git fetch --quiet --no-write-fetch-head --refmap= "$remote" "refs/heads/$branch"
    parent=$at
fi
export GIT_INDEX_FILE="$tmp/index"
if [ -n "$parent" ]; then
    git read-tree "$parent"
else
    git read-tree --empty
    readme=$(printf '%s\n' \
        '# PR assets' \
        '' \
        'Images linked from pull requests and issues, added by scripts/pr-assets.sh' \
        'on the main branch. Simulator demo data only. Never merge this branch.' |
        git hash-object -w --stdin)
    git update-index --add --cacheinfo "100644,$readme,README.md"
fi
for name in "${names[@]}"; do
    blob=$(git hash-object -w "$tmp/$name")
    git update-index --add --cacheinfo "100644,$blob,$folder/$name"
done
tree=$(git write-tree)
unset GIT_INDEX_FILE
if [ -n "$parent" ] && [ "$tree" = "$(git rev-parse "$parent^{tree}")" ]; then
    commit=$parent
else
    commit=$(git commit-tree "$tree" ${parent:+-p "$parent"} -m "assets: $folder")
fi

if [ "$commit" != "$parent" ]; then
    if [ "$dry_run" = 1 ]; then
        echo "dry-run: git push $remote $commit:refs/heads/$branch" >&2
    else
        # A fast-forward through the pre-push hook; a concurrent upload makes it
        # fail, and a rerun builds on the new tip.
        git push --quiet "$remote" "$commit:refs/heads/$branch" ||
            die "push to $branch refused; run it again"
    fi
fi
for i in "${!names[@]}"; do
    printf '%s\thttps://raw.githubusercontent.com/%s/%s/%s/%s\n' "${files[$i]}" "$repo" "$commit" "$folder" "${names[$i]}"
done
