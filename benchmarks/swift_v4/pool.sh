#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"/../..
[[ $# == 1 && "$1" = /* && -d "$1" ]] || { echo 'Pass an absolute local corpus directory.' >&2; exit 2; }
umask 077
ulimit -c 0
export DEVELOPER_DIR="$(bash macOS/Tools/developer-dir.sh)"
tmp=$(mktemp -d "${TMPDIR:-/tmp}/JarvisPool.XXXXXXXX")
tmp=$(cd "$tmp" && pwd -P)
trap 'rm -rf "$tmp"' EXIT
mkdir "$tmp"/{src,home,tmp}
touch "$tmp/home/pool-scratch"
cp macOS/Jarvis/*.swift benchmarks/swift_v4/PoolReadback.swift "$tmp/src/"
sed '/@main struct JarvisDesktop/,/^}/d' macOS/Jarvis/JarvisApp.swift > "$tmp/src/JarvisApp.swift"
xcrun swiftc -parse-as-library -swift-version 5 -D JARVIS_MEMORY_TEST -whole-module-optimization -Onone -num-threads 4 -target "$(uname -m)-apple-macos26.0" "$tmp/src/"*.swift -o "$tmp/pool"
chmod 700 "$tmp/pool"
env -i PATH=/usr/bin:/bin HOME="$tmp/home" CFFIXED_USER_HOME="$tmp/home" TMPDIR="$tmp/tmp/" \
    /usr/bin/sandbox-exec -D WORK="$tmp" -D EXE="$tmp/pool" -p '(version 1)
    (allow default)
    (deny network* appleevent-send process-exec file-write*)
    (allow process-exec (literal (param "EXE")))
    (allow file-write* (subpath (param "WORK")))
    (deny file-read* (regex #"^/Users/[^/]+/Library/Application Support/Jarvis"))
    (deny mach-lookup (global-name "com.apple.securityd") (global-name "com.apple.cfprefsd.agent")
                      (global-name "com.apple.cfprefsd.daemon"))' "$tmp/pool" "$1" 2>"$tmp/private-diagnostics"
