#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"/..
umask 077
DEVELOPER_DIR="$(bash Tools/developer-dir.sh)"
export DEVELOPER_DIR
area=$(mktemp -d "${TMPDIR:-/tmp/}/JarvisWindow.XXXXXX")
trap 'rm -rf "$area"' EXIT
out="${1:-$PWD/.build/chat-window}"
mkdir -p "$area"/{src,home} "$out"
if [[ "${CHAT_POINTER_TESTS:-0}" == 1 ]]; then
    xcrun swiftc Tools/ChatWindowAX.swift -o "$area/chat-ax"
    export CHAT_AX="$area/chat-ax" CHAT_DRAG=1
fi
cp Jarvis/*.swift "$area/src/"
sed '/@main struct JarvisDesktop/,/^}/d' Jarvis/JarvisApp.swift > "$area/src/JarvisApp.swift"
cp Tools/mock-assistant.py "$area/mock-assistant"
chmod 700 "$area/mock-assistant"
cp ../connectors/jarvis_connectors/jarvis/illustrations/jarvis.png "$out/Sample.png"
xcrun swiftc -parse-as-library -swift-version 5 -D JARVIS_ASSISTANT_FIXTURE -D JARVIS_MEMORY_TEST -whole-module-optimization -Onone -target "$(uname -m)-apple-macos26.0" "$area/src/"*.swift Tools/ChatWindowChecks.swift -o "$area/ChatWindow"
if [[ -n "${JARVIS_TEST_COPY:-}" ]];then cp "$area/ChatWindow" "$area/mock-assistant" "$JARVIS_TEST_COPY/";fi
HOME="$area/home" CFFIXED_USER_HOME="$area/home" "$area/ChatWindow" "$out"
