#!/bin/bash
# Native, offscreen SwiftUI rendering with temporary stores. No app install, permissions or real source access.
set -euo pipefail
cd "$(dirname "$0")"/..
umask 077
export DEVELOPER_DIR="$(bash Tools/developer-dir.sh)"
area=$(mktemp -d "$TMPDIR/JarvisSheets.XXXXXX")
trap 'rm -rf "$area"' EXIT
out="${1:-$PWD/.build/sheets}"
mkdir -p "$area"/{src,home,tmp,project} "$out"
cp Jarvis/*.swift Tools/SheetChecks.swift "$area/src/"
sed '/@main struct JarvisDesktop/,/^}/d' Jarvis/JarvisApp.swift > "$area/src/JarvisApp.swift"
# Keep the machine label in screenshots synthetic too.
sed -i '' 's/Host.current().localizedName ?? "Mac"/"Demo Mac"/g' "$area/src/WorkView.swift"
xcrun swiftc -parse-as-library -swift-version 5 -D JARVIS_ASSISTANT_FIXTURE -D JARVIS_MEMORY_TEST \
    -whole-module-optimization -num-threads 4 -Onone -target "$(uname -m)-apple-macos26.0" \
    "$area/src/"*.swift -o "$area/check"
cp Tools/check-preferences.sb "$area/sheet.sb"
cat >> "$area/sheet.sb" <<'SB'
(deny network-outbound)
(deny mach-lookup (global-name "com.apple.securityd"))
(deny file-read* file-write* (regex #"^/Users/[^/]+/Library/Application Support/Jarvis(/|$)"))
SB
env -i HOME="$area/home" CFFIXED_USER_HOME="$area/home" TMPDIR="$area/tmp/" JARVIS_PROJECT_ROOT="$area/project" \
    PATH=/usr/bin:/bin:/usr/sbin:/sbin /usr/bin/sandbox-exec -f "$area/sheet.sb" "$area/check" "$out" "$area/home"
