#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
DEVELOPER_DIR="$(bash Tools/developer-dir.sh)"
export DEVELOPER_DIR
umask 077
mkdir -p .build
dir=$(mktemp -d "$PWD/.build/memory-dialog.XXXXXX")
trap 'rm -rf "$dir"' EXIT
mkdir -p "$dir/sources"
cp Jarvis/*.swift "$dir/sources/"
sed '/@main struct JarvisDesktop/,/^}/d' "$dir/sources/JarvisApp.swift" > "$dir/Root.swift"
cp Tools/mock-memory-chat.py "$dir/mock-assistant"
chmod 700 "$dir/mock-assistant"
xcrun swiftc -parse-as-library -D JARVIS_ASSISTANT_FIXTURE -D JARVIS_MEMORY_TEST -whole-module-optimization -Onone -swift-version 5 -target "$(uname -m)-apple-macos26.0" $(find "$dir/sources" -name '*.swift' ! -name 'JarvisApp.swift') "$dir/Root.swift" Tools/MemoryChatChecks.swift -o "$dir/Test Memory Chat"
"$dir/Test Memory Chat" "$PWD/.build/memory-chat-views"
