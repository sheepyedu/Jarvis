#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"/..
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
out="$(mktemp -d)"
trap 'rm -rf "$out"' EXIT
# Build all production connector dependencies, replacing only the main entry point.
sed '/@main struct JarvisDesktop/,/^}/d' Jarvis/JarvisApp.swift > "$out/Root.swift"
xcrun swiftc -parse-as-library -whole-module-optimization -Onone -swift-version 5 -target "$(uname -m)-apple-macos26.0" \
    $(find Jarvis -name '*.swift' ! -name 'JarvisApp.swift') "$out/Root.swift" Tools/OrbitChecks.swift -o "$out/orbit"
"$out/orbit"
