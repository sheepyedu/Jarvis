#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
export DEVELOPER_DIR="$(bash Tools/developer-dir.sh)"
umask 077
area="$2"
mkdir "$area/src" "$area/profile" "$area/temp"
cp Jarvis/*.swift "$area/src/"
sed '/@main struct JarvisDesktop/,/^}/d' Jarvis/JarvisApp.swift > "$area/src/JarvisApp.swift"
cp Tools/mock-reading.py "$area/mock-assistant"
chmod 700 "$area/mock-assistant"
xcrun swiftc -parse-as-library -swift-version 5 -D JARVIS_MEMORY_TEST -D JARVIS_ASSISTANT_FIXTURE \
    -whole-module-optimization -Onone -target "$(uname -m)-apple-macos26.0" \
    "$area/src/"*.swift Tools/ReadingChecks.swift -o "$area/check"
HOME="$area/profile" CFFIXED_USER_HOME="$area/profile" TMPDIR="$area/temp/" \
    "$area/check" "$1/Contents/Resources/Connector" "$area"
