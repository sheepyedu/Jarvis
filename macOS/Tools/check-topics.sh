#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"/..
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
tmp=$(mktemp -d "${TMPDIR:-/tmp}/JarvisTopicChecks.XXXXXX")
trap 'rm -r "$tmp"' EXIT
out="${1:-$PWD/.build/topics}"
sed '/@main struct JarvisDesktop/,/^}/d' Jarvis/JarvisApp.swift > "$tmp/Root.swift"
xcrun swiftc -parse-as-library -D JARVIS_MEMORY_TEST -whole-module-optimization -Onone -swift-version 5 \
    -target "$(uname -m)-apple-macos26.0" $(find Jarvis -name '*.swift' ! -name 'JarvisApp.swift') \
    "$tmp/Root.swift" Tools/TopicChecks.swift -o "$tmp/TopicChecks"
mkdir -p "$tmp/project/connectors"
touch "$tmp/project/connectors/CONNECTORS.md"
JARVIS_PROJECT_ROOT="$tmp/project" "$tmp/TopicChecks" "$out"
