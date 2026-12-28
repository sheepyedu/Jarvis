#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"/..
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
dir=$(mktemp -d "${TMPDIR:-/tmp}/OddotUpdaterBuild.XXXXXXXX")
trap 'rm -rf -- "$dir"' EXIT
mkdir "$dir/connectors"
touch "$dir/connectors/CONNECTORS.md"
export ODDOT_PROJECT_ROOT="$dir"
cp Oddot/*.swift Tools/UpdaterChecks.swift "$dir/"
sed '/@main struct OddotDesktop/,/^}/d' Oddot/OddotApp.swift > "$dir/OddotApp.swift"
xcrun swiftc -parse-as-library -D ODDOT_MEMORY_TEST -whole-module-optimization -Onone -swift-version 5 -target "$(uname -m)-apple-macos26.0" "$dir"/*.swift -o "$dir/UpdaterTests"
"$dir/UpdaterTests"
