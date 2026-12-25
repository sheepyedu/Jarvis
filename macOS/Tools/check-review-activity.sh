#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"/..
DEVELOPER_DIR="$(bash Tools/developer-dir.sh)"
export DEVELOPER_DIR
umask 077
tmp=$(mktemp -d "${TMPDIR:-/tmp}/JarvisReview.XXXXXXXX")
trap 'rm -rf "$tmp"' EXIT
out="${1:-$PWD/.build/review-activity}"
mkdir -p "$tmp/profile" "$tmp/src" "$out"
cp Jarvis/*.swift "$tmp/src/"
sed '/@main struct JarvisDesktop/,/^}/d' Jarvis/JarvisApp.swift > "$tmp/src/JarvisApp.swift"
xcrun swiftc -parse-as-library -D JARVIS_MEMORY_TEST -whole-module-optimization -Onone -swift-version 5 \
    -target "$(uname -m)-apple-macos26.0" "$tmp/src/"*.swift Tools/ReviewActivityChecks.swift -o "$tmp/review"
HOME="$tmp/profile" CFFIXED_USER_HOME="$tmp/profile" "$tmp/review" "$out"
