#!/usr/bin/env bash
#
# Tests scripts/ci/check-live-installer.sh against a local stand-in for
# waycar.dev that can answer 404 for a while, as the edge did for a new
# tarball after the 2026-12-02 scheduled deploy. Nothing here reaches the
# network.
#
#   scripts/test-check-live-installer.sh

set -euo pipefail

scripts=$(cd "$(dirname "$0")" && pwd)
check=$scripts/ci/check-live-installer.sh
T=$(mktemp -d "${TMPDIR:-/tmp}/test-check-live-installer.XXXXXX")
server=
cleanup() { [ -z "$server" ] || kill "$server" 2>/dev/null || true; rm -rf "$T"; }
trap cleanup EXIT

# The site: files under $T/site; $T/misses/<path> holds how many more requests
# for that path get a 404 first. Every request is logged.
mkdir -p "$T/site/plugin" "$T/misses"
cat >"$T/server.py" <<'PY'
import http.server, os, sys
root = sys.argv[1]
class Site(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        path = self.path.split("?")[0].lstrip("/")
        open(f"{root}/requests.log", "a").write(path + "\n")
        miss = f"{root}/misses/{path.replace('/', '_')}"
        if os.path.exists(miss):
            left = int(open(miss).read())
            if left > 0:
                open(miss, "w").write(str(left - 1))
                self.send_error(404)
                return
        file = f"{root}/site/{path}"
        if not os.path.isfile(file):
            self.send_error(404)
            return
        body = open(file, "rb").read()
        self.send_response(200)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)
    def log_message(self, *args):
        pass
server = http.server.HTTPServer(("127.0.0.1", 0), Site)
open(f"{root}/port", "w").write(str(server.server_address[1]))
server.serve_forever()
PY
python3 "$T/server.py" "$T" &
server=$!
for _ in $(seq 1 100); do [ -s "$T/port" ] && break; sleep 0.05; done
[ -s "$T/port" ] || { echo "the stand-in site did not start" >&2; exit 1; }
WAYCAR_SITE_URL="http://127.0.0.1:$(cat "$T/port")"
export WAYCAR_SITE_URL LIVE_CHECK_ATTEMPTS=3 LIVE_CHECK_DELAY=0

sha256() { if command -v sha256sum >/dev/null; then sha256sum "$1"; else shasum -a 256 "$1"; fi | cut -d ' ' -f 1; }

# An install.sh as the build writes it: plugin/'s version and four packages.
version=$(sed -n 's/^version = "\(.*\)"$/\1/p' "$scripts/../plugin/herdr-plugin.toml")
{
    echo '#!/bin/sh'
    echo "version='$version'"
    for target in x86_64_linux aarch64_linux aarch64_darwin x86_64_darwin; do
        name="waycar-$version-$target-0123456789ab.tar.gz"
        echo "package $target" >"$T/site/plugin/$name"
        echo "tarball_$target='$name'"
        echo "sha256_$target='$(sha256 "$T/site/plugin/$name")'"
    done
} >"$T/install.sh"
cp "$T/install.sh" "$T/site/install.sh"
late="waycar-$version-x86_64_darwin-0123456789ab.tar.gz"

pass=0
fail=0
ok() { echo "ok: $1"; pass=$((pass + 1)); }
bad() { echo "FAIL: $1 (its last words: $(tail -1 "$T/out" 2>/dev/null))" >&2; fail=$((fail + 1)); }
check() { local name=$1; shift; if "$@"; then ok "$name"; else bad "$name"; fi; }
run() { status=0; : >"$T/requests.log"; sh "$check" "$T/install.sh" >"$T/out" 2>&1 || status=$?; }
requests() { grep -cxF "$1" "$T/requests.log" || true; }

run
check "a site serving this deploy passes" [ "$status" = 0 ]
check "it checked every package" [ "$(grep -c 'matches its sha256' "$T/out")" = 4 ]

echo 2 >"$T/misses/plugin_$late"
run
check "a package the edge serves late passes" [ "$status" = 0 ]
check "it said it was retrying" grep -q "try 2 of 3: .*/plugin/$late could not be downloaded" "$T/out"
check "it fetched that package until it came" [ "$(requests "plugin/$late")" = 3 ]

echo 3 >"$T/misses/plugin_$late"
run
check "a package that never comes fails" [ "$status" = 1 ]
check "it says so" grep -q "/plugin/$late could not be downloaded after 3 tries" "$T/out"

rm "$T/misses/plugin_$late"
echo "tampered" >"$T/site/plugin/$late"
run
check "a package that fails its checksum fails" [ "$status" = 1 ]
check "it names the checksum" grep -q "/plugin/$late has sha256 .*; install.sh says" "$T/out"
check "a checksum failure is not retried" [ "$(requests "plugin/$late")" = 1 ]

echo "# another build" >>"$T/site/install.sh"
run
check "an install.sh from another build fails" [ "$status" = 1 ]
check "it says what serves" grep -q "install.sh still serves plugin $version from another build (other tarballs) after 3 tries" "$T/out"

echo "$pass passed, $fail failed"
[ "$fail" = 0 ]
