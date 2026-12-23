#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"/..
umask 077
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
tmp=$(mktemp -d "${TMPDIR:-/tmp}/JarvisTiming.XXXXXXXX")
trap 'rm -rf "$tmp"' EXIT
out="${1:-$PWD/.build/timing-people}"
mkdir -p "$tmp/home" "$tmp/src" "$out"
cp Jarvis/*.swift "$tmp/src/"
sed '/@main struct JarvisDesktop/,/^}/d' Jarvis/JarvisApp.swift > "$tmp/src/JarvisApp.swift"
xcrun swiftc -parse-as-library -D JARVIS_MEMORY_TEST -whole-module-optimization -Onone -swift-version 5 -target "$(uname -m)-apple-macos26.0" "$tmp/src/"*.swift Tools/TimingPeopleChecks.swift -o "$tmp/check"
HOME="$tmp/home" CFFIXED_USER_HOME="$tmp/home" "$tmp/check" "$out"
