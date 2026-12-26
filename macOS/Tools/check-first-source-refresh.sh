#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"/..
umask 077
DEVELOPER_DIR="$(bash Tools/developer-dir.sh)"
export DEVELOPER_DIR
dir=$(mktemp -d "$TMPDIR/JarvisFirstSources.XXXXXXXX")
trap 'rm -rf "$dir"' EXIT
mkdir "$dir/home" "$dir/src" "$dir/project" "$dir/tmp"
cp Jarvis/*.swift "$dir/src/"
sed '/@main struct JarvisDesktop/,/^}/d' Jarvis/JarvisApp.swift > "$dir/src/JarvisApp.swift"
xcrun swiftc -parse-as-library -whole-module-optimization -Onone -D JARVIS_MEMORY_TEST \
    -swift-version 5 -target "$(uname -m)-apple-macos26.0" "$dir/src/"*.swift \
    Tools/FirstSourceRefreshChecks.swift -o "$dir/probe"
env -i HOME="$dir/home" CFFIXED_USER_HOME="$dir/home" TMPDIR="$dir/tmp/" LANG=en_US.UTF-8 \
    PATH=/usr/bin:/bin JARVIS_PROJECT_ROOT="$dir/project" "$dir/probe" "$dir/home"
