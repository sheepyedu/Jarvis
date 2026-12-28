#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"/..
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
tmp=$(mktemp -d "${TMPDIR:-/tmp}/OddotTopicChecks.XXXXXX")
trap 'rm -r "$tmp"' EXIT
out="${1:-$PWD/.build/topics}"
sed '/@main struct OddotDesktop/,/^}/d' Oddot/OddotApp.swift > "$tmp/Root.swift"
xcrun swiftc -parse-as-library -D ODDOT_MEMORY_TEST -whole-module-optimization -Onone -swift-version 5 \
    -target "$(uname -m)-apple-macos26.0" $(find Oddot -name '*.swift' ! -name 'OddotApp.swift') \
    "$tmp/Root.swift" Tools/TopicChecks.swift -o "$tmp/TopicChecks"
mkdir -p "$tmp/project/connectors"
touch "$tmp/project/connectors/CONNECTORS.md"
ODDOT_PROJECT_ROOT="$tmp/project" "$tmp/TopicChecks" "$out"
