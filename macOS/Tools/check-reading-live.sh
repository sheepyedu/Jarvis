#!/bin/bash
# Separate from ./check. Never pointed at a user library, cache or fixture directory.
set -euo pipefail
if [[ $# != 2 || $1 != --live-synthetic ]]; then
    echo "Usage: bash macOS/Tools/check-reading-live.sh --live-synthetic /path/to/Jarvis.app" >&2
    exit 2
fi
runtime=$(cd "$2/Contents/Resources/Connector" && pwd -P)
cd "$(dirname "$0")/.."
export DEVELOPER_DIR="$(bash Tools/developer-dir.sh)"
umask 077
area=$(mktemp -d /private/tmp/jarvis-synthetic.XXXXXXXX)
trap 'find "$area" -depth -delete' EXIT
mkdir "$area/src" "$area/home" "$area/temp"
cp Jarvis/*.swift "$area/src/"
sed '/@main struct JarvisDesktop/,/^}/d' Jarvis/JarvisApp.swift > "$area/src/JarvisApp.swift"
xcrun swiftc -parse-as-library -swift-version 5 -whole-module-optimization -Onone \
    -target "$(uname -m)-apple-macos26.0" "$area/src/"*.swift Tools/ReadingLiveChecks.swift -o "$area/check"
codex_home="${CODEX_HOME:-$HOME/.codex}"
cd "$area"
env -i HOME="$area/home" CFFIXED_USER_HOME="$area/home" TMPDIR="$area/temp/" CODEX_HOME="$codex_home" \
    PATH="/usr/bin:/bin" LANG=en_US.UTF-8 "$area/check" --live-synthetic "$runtime"
