#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"/..
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
dir=$(mktemp -d "${TMPDIR:-/tmp}/JarvisUpdaterBuild.XXXXXXXX")
trap 'rm -rf -- "$dir"' EXIT
mkdir "$dir/connectors"
touch "$dir/connectors/CONNECTORS.md"
export JARVIS_PROJECT_ROOT="$dir"
cp Jarvis/*.swift Tools/UpdaterChecks.swift "$dir/"
sed '/@main struct JarvisDesktop/,/^}/d' Jarvis/JarvisApp.swift > "$dir/JarvisApp.swift"
xcrun swiftc -parse-as-library -D JARVIS_MEMORY_TEST -whole-module-optimization -Onone -swift-version 5 -target "$(uname -m)-apple-macos26.0" "$dir"/*.swift -o "$dir/UpdaterTests"
"$dir/UpdaterTests"
