#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"/..
umask 077
DEVELOPER_DIR="$(bash Tools/developer-dir.sh)"
export DEVELOPER_DIR
dir=$(mktemp -d "$TMPDIR/OddotFirstSources.XXXXXXXX")
trap 'rm -rf "$dir"' EXIT
mkdir "$dir/home" "$dir/src" "$dir/project" "$dir/tmp"
cp Oddot/*.swift "$dir/src/"
sed '/@main struct OddotDesktop/,/^}/d' Oddot/OddotApp.swift > "$dir/src/OddotApp.swift"
xcrun swiftc -parse-as-library -whole-module-optimization -Onone -D ODDOT_MEMORY_TEST \
    -swift-version 5 -target "$(uname -m)-apple-macos26.0" "$dir/src/"*.swift \
    Tools/FirstSourceRefreshChecks.swift -o "$dir/probe"
env -i HOME="$dir/home" CFFIXED_USER_HOME="$dir/home" TMPDIR="$dir/tmp/" LANG=en_US.UTF-8 \
    PATH=/usr/bin:/bin ODDOT_PROJECT_ROOT="$dir/project" "$dir/probe" "$dir/home"
