#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"/..
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
tmp=$(mktemp -d "${TMPDIR:-/tmp}/OddotLayoutChecks.XXXXXX")
trap 'rm -r "$tmp"' EXIT
out="${1:-$PWD/.build/layout}"
cp Oddot/*.swift "$tmp/"
sed '/@main struct OddotDesktop/,/^}/d' Oddot/OddotApp.swift > "$tmp/Root.swift"
xcrun swiftc -parse-as-library -D ODDOT_MEMORY_TEST -whole-module-optimization -Onone -swift-version 5 \
    -target "$(uname -m)-apple-macos26.0" $(find "$tmp" -name '*.swift' ! -name 'OddotApp.swift' ! -name 'Root.swift') \
    "$tmp/Root.swift" Tools/DreamLayoutChecks.swift -o "$tmp/DreamLayoutChecks"
mkdir -p "$tmp/project/connectors"
touch "$tmp/project/connectors/CONNECTORS.md"
mkdir -p "$tmp/home"
CFFIXED_USER_HOME="$tmp/home" HOME="$tmp/home" ODDOT_PROJECT_ROOT="$tmp/project" "$tmp/DreamLayoutChecks" "$out"
