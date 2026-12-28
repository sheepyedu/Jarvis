#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"/..
umask 077
DEVELOPER_DIR="$(bash Tools/developer-dir.sh)"
export DEVELOPER_DIR
area=$(mktemp -d "${TMPDIR:-/tmp/}/OddotStream.XXXXXX")
trap 'rm -rf "$area"' EXIT
out="${1:-$PWD/.build/stream-check}"
mkdir -p "$area"/{src,home} "$out"
ln -s "$PWD/Resources/Math" "$area/Math"
cp Oddot/*.swift "$area/src/"
sed '/@main struct OddotDesktop/,/^}/d' Oddot/OddotApp.swift > "$area/src/OddotApp.swift"
cp Tools/mock-assistant.py "$area/mock-assistant"
chmod 700 "$area/mock-assistant"
xcrun swiftc -parse-as-library -swift-version 5 -D ODDOT_ASSISTANT_FIXTURE -D ODDOT_MEMORY_TEST -whole-module-optimization -Onone -target "$(uname -m)-apple-macos26.0" "$area/src/"*.swift Tools/ChatStreamChecks.swift -o "$area/StreamCheck"
if [[ -n "${ODDOT_TEST_COPY:-}" ]]; then cp "$area/StreamCheck" "$area/mock-assistant" "$ODDOT_TEST_COPY/";fi
HOME="$area/home" CFFIXED_USER_HOME="$area/home" "$area/StreamCheck" "$out" "$area/home"
