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
cp Oddot/*.swift "$dir/sources/"
sed '/@main struct OddotDesktop/,/^}/d' "$dir/sources/OddotApp.swift" > "$dir/Root.swift"
cp Tools/mock-memory-chat.py "$dir/mock-assistant"
chmod 700 "$dir/mock-assistant"
xcrun swiftc -parse-as-library -D ODDOT_ASSISTANT_FIXTURE -D ODDOT_MEMORY_TEST -whole-module-optimization -Onone -swift-version 5 -target "$(uname -m)-apple-macos26.0" $(find "$dir/sources" -name '*.swift' ! -name 'OddotApp.swift') "$dir/Root.swift" Tools/MemoryChatChecks.swift -o "$dir/Test Memory Chat"
"$dir/Test Memory Chat" "$PWD/.build/memory-chat-views"
