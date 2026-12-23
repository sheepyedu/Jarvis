#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"/..
umask 077
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
tmp=$(mktemp -d "${TMPDIR:-/tmp}/JarvisRecordingChecks.XXXXXX")
trap 'rm -r "$tmp"' EXIT
mkdir -p "$tmp/home" "$tmp/profile" "$tmp/project/connectors"
touch "$tmp/project/connectors/CONNECTORS.md"
sed '/@main struct JarvisDesktop/,/^}/d' Jarvis/JarvisApp.swift > "$tmp/Root.swift"
xcrun swiftc -parse-as-library -D JARVIS_MEMORY_TEST -whole-module-optimization -Onone -swift-version 5 \
    -target "$(uname -m)-apple-macos26.0" $(find Jarvis -name '*.swift' ! -name JarvisApp.swift) \
    "$tmp/Root.swift" Tools/RecordingMemoryChecks.swift -o "$tmp/Test Recording"
if [[ -n "${JARVIS_TEST_COPY:-}" ]];then cp "$tmp/Test Recording" "$JARVIS_TEST_COPY/";fi
HOME="$tmp/home" CFFIXED_USER_HOME="$tmp/home" JARVIS_PROJECT_ROOT="$tmp/project" "$tmp/Test Recording" \
    "$tmp/profile" "$(command -v python3)" "$PWD/Tools/recording-memory-fixture.py"
