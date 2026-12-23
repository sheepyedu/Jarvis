#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"/..
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
umask 077
dir=$(mktemp -d "${TMPDIR:-/tmp}/JarvisDreamViews.XXXXXXXX")
trap 'rm -rf "$dir"' EXIT
out="${1:-$PWD/.build/dream-views}"
mkdir -p "$dir/src" "$dir/profile" "$dir/project/connectors" "$out"
touch "$dir/project/connectors/CONNECTORS.md"
cp Jarvis/*.swift "$dir/src"
sed '/@main struct JarvisDesktop/,/^}/d' Jarvis/JarvisApp.swift > "$dir/src/JarvisApp.swift"
for kind in Onboarding Comparison; do
    xcrun swiftc -parse-as-library -D JARVIS_MEMORY_TEST -whole-module-optimization -Onone -swift-version 5 -target "$(uname -m)-apple-macos26.0" "$dir/src/"*.swift "Tools/${kind}ViewChecks.swift" -o "$dir/$kind"
    CFFIXED_USER_HOME="$dir/profile" HOME="$dir/profile" JARVIS_PROJECT_ROOT="$dir/project" "$dir/$kind" "$out/$kind"
done
