#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"/..
umask 077
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
tmp=$(mktemp -d "${TMPDIR:-/tmp}/OddotRecordingChecks.XXXXXX")
trap 'rm -r "$tmp"' EXIT
mkdir -p "$tmp/home" "$tmp/profile" "$tmp/project/connectors"
touch "$tmp/project/connectors/CONNECTORS.md"
sed '/@main struct OddotDesktop/,/^}/d' Oddot/OddotApp.swift > "$tmp/Root.swift"
xcrun swiftc -parse-as-library -D ODDOT_MEMORY_TEST -whole-module-optimization -Onone -swift-version 5 \
    -target "$(uname -m)-apple-macos26.0" $(find Oddot -name '*.swift' ! -name OddotApp.swift) \
    "$tmp/Root.swift" Tools/RecordingMemoryChecks.swift -o "$tmp/Test Recording"
if [[ -n "${ODDOT_TEST_COPY:-}" ]];then cp "$tmp/Test Recording" "$ODDOT_TEST_COPY/";fi
HOME="$tmp/home" CFFIXED_USER_HOME="$tmp/home" ODDOT_PROJECT_ROOT="$tmp/project" "$tmp/Test Recording" \
    "$tmp/profile" "$(command -v python3)" "$PWD/Tools/recording-memory-fixture.py"
