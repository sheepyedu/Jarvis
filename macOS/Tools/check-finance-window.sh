#!/bin/bash
# Synthetic identity and local stores. Never drive another app or use a real browser.
set -euo pipefail
cd "$(dirname "$0")"/..
umask 077
ulimit -c 0
export DEVELOPER_DIR="$(bash Tools/developer-dir.sh)"
area=$(mktemp -d "${TMPDIR:-/tmp}/JarvisLoginWindow.XXXXXXXX")
trap 'rm -rf "$area"' EXIT
out="${1:-$PWD/.build/finance-window}"
mkdir -p "$area"/{src,home,tmp,project} "$out"
cp Jarvis/*.swift Tools/FinanceLoginWindowChecks.swift "$area/src/"
sed '/@main struct JarvisDesktop/,/^}/d' Jarvis/JarvisApp.swift > "$area/src/JarvisApp.swift"
xcrun swiftc -parse-as-library -swift-version 5 -D JARVIS_ASSISTANT_FIXTURE -D JARVIS_MEMORY_TEST \
    -whole-module-optimization -num-threads 4 -Onone -target "$(uname -m)-apple-macos26.0" \
    "$area/src/"*.swift -o "$area/check"
cp Tools/check-preferences.sb "$area/window.sb"
cat >> "$area/window.sb" <<'SB'
(deny network-outbound)
(deny mach-lookup (global-name "com.apple.securityd"))
(deny file-read* file-write* (regex #"^/Users/[^/]+/Library/Application Support/Jarvis(/|$)"))
SB
env -i HOME="$area/home" CFFIXED_USER_HOME="$area/home" TMPDIR="$area/tmp/" JARVIS_PROJECT_ROOT="$area/project" \
    PATH=/usr/bin:/bin:/usr/sbin:/sbin NSUnbufferedIO=YES \
    /usr/bin/sandbox-exec -f "$area/window.sb" "$area/check" "$area/home" "$PWD/Resources/MemoraXWork.icns" "$out" \
    --verify-installation | tee "$area/result"
test "$(grep -c '^{.*"accessibility".*}$' "$area/result")" = 1
