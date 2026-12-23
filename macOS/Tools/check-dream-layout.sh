#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"/..
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
tmp=$(mktemp -d "${TMPDIR:-/tmp}/JarvisLayoutChecks.XXXXXX")
trap 'rm -r "$tmp"' EXIT
out="${1:-$PWD/.build/layout}"
cp Jarvis/*.swift "$tmp/"
sed '/@main struct JarvisDesktop/,/^}/d' Jarvis/JarvisApp.swift > "$tmp/Root.swift"
xcrun swiftc -parse-as-library -D JARVIS_MEMORY_TEST -whole-module-optimization -Onone -swift-version 5 \
    -target "$(uname -m)-apple-macos26.0" $(find "$tmp" -name '*.swift' ! -name 'JarvisApp.swift' ! -name 'Root.swift') \
    "$tmp/Root.swift" Tools/DreamLayoutChecks.swift -o "$tmp/DreamLayoutChecks"
mkdir -p "$tmp/project/connectors"
touch "$tmp/project/connectors/CONNECTORS.md"
mkdir -p "$tmp/home"
CFFIXED_USER_HOME="$tmp/home" HOME="$tmp/home" JARVIS_PROJECT_ROOT="$tmp/project" "$tmp/DreamLayoutChecks" "$out"
