#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"/..
DEVELOPER_DIR="$(bash Tools/developer-dir.sh)"
export DEVELOPER_DIR
umask 077
tmp=$(mktemp -d "${TMPDIR:-/tmp}/JarvisMessageChecks.XXXXXXXX")
trap 'rm -rf "$tmp"' EXIT
out="${1:-$PWD/.build/message-actions}"
mkdir -p "$tmp/home" "$out"
mkdir -p "$tmp/src"
cp Jarvis/*.swift "$tmp/src/"
sed '/@main struct JarvisDesktop/,/^}/d' Jarvis/JarvisApp.swift > "$tmp/src/JarvisApp.swift"
ln -s "$PWD/Resources/Math" "$tmp/Math"
xcrun swiftc -parse-as-library -D JARVIS_MEMORY_TEST -D JARVIS_ASSISTANT_FIXTURE \
    -whole-module-optimization -Onone -swift-version 5 -target "$(uname -m)-apple-macos26.0" \
    "$tmp/src/"*.swift Tools/MessageActionsChecks.swift -o "$tmp/check"
HOME="$tmp/home" CFFIXED_USER_HOME="$tmp/home" /usr/bin/sandbox-exec -f Tools/check-preferences.sb "$tmp/check" "$out"
