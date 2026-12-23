#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"/..
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
mkdir -p .build
dir=$(mktemp -d "$PWD/.build/home-test.XXXXXX")
trap 'rm -rf "$dir"' EXIT
sed '/@main struct JarvisDesktop/,/^}/d' Jarvis/JarvisApp.swift > "$dir/Root.swift"
xcrun swiftc -parse-as-library -D JARVIS_MEMORY_TEST -whole-module-optimization -Onone -swift-version 5 -target "$(uname -m)-apple-macos26.0" $(find Jarvis -name '*.swift' ! -name 'JarvisApp.swift') "$dir"/Root.swift Tools/HomeChatChecks.swift -o "$dir/Test Home"
"$dir/Test Home" "$@"
