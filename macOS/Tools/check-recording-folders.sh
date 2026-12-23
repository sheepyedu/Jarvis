#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
output="${1:-$PWD/.build/recording-folder-previews}"
mkdir -p .build
testdir=$(mktemp -d "$PWD/.build/recording-checks.XXXXXXXX")
trap 'rm -rf "$testdir"' EXIT
testdir=$(cd "$testdir" && pwd -P)
mkdir -p "$testdir/home" "$testdir/project/connectors"
mkdir -p "$testdir/project/macOS"
ln -s "$PWD/Resources" "$testdir/project/macOS/Resources"
sed '/@main struct JarvisDesktop/,/^}/d' Jarvis/JarvisApp.swift > "$testdir/Root.swift"
sources=()
for file in Jarvis/*.swift; do
  if [[ "$file" != "Jarvis/JarvisApp.swift" ]]; then sources+=("$file"); fi
done
xcrun swiftc -parse-as-library -D JARVIS_ASSISTANT_FIXTURE -D JARVIS_MEMORY_TEST \
  -whole-module-optimization -Onone -swift-version 5 -target "$(uname -m)-apple-macos26.0" \
  "${sources[@]}" "$testdir/Root.swift" Tools/RecordingFolderChecks.swift -o "$PWD/.build/RecordingFolderTests"
HOME="$testdir/home" CFFIXED_USER_HOME="$testdir/home" JARVIS_TEST_RECORDING_HOME="$testdir/home" \
  JARVIS_PROJECT_ROOT="$testdir/project" "$PWD/.build/RecordingFolderTests" "$output"
