#!/bin/bash
set -eu
cd "$(dirname "$0")"/..
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
export JARVIS_PROJECT_ROOT="$(cd ..;pwd)"
dir=$(mktemp -d "$PWD/.build/connector-preview.XXXXXX")
trap 'rm -rf "$dir"' EXIT
sed '/@main struct JarvisDesktop/,/^}/d' Jarvis/JarvisApp.swift >"$dir/Root.swift"
B="$dir/GuidePreview.app/Contents"
mkdir -p "$B/MacOS" "$B/Resources"
ln -s "$PWD/.build/Connector" "$B/Resources/Connector"
ln -s "$PWD/Resources/Guides" "$B/Resources/Guides"
xcrun swiftc -parse-as-library -D JARVIS_MEMORY_TEST -whole-module-optimization -Onone -swift-version 5 -target "$(uname -m)-apple-macos26.0" $(find Jarvis -name '*.swift' ! -name 'JarvisApp.swift') "$dir/Root.swift" Tools/ConnectorScreens.swift -o "$B/MacOS/preview"
"$B/MacOS/preview" "${1:-$PWD/.build/first-run/Screens}"
