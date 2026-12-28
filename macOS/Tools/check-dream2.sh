#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"/..
DEVELOPER_DIR="$(bash Tools/developer-dir.sh)"
export DEVELOPER_DIR
umask 077
dir=$(mktemp -d "${TMPDIR:-/tmp}/dream2-checks.XXXXXX")
trap 'rm -rf "$dir"' EXIT
mkdir "$dir/sources" "$dir/profile" "$dir/connectors"
touch "$dir/connectors/CONNECTORS.md"
export ODDOT_PROJECT_ROOT="$dir"
cp Oddot/*.swift "$dir/sources/"
sed '/@main struct OddotDesktop/,/^}/d' Oddot/OddotApp.swift > "$dir/sources/OddotApp.swift"
cp Tools/mock-assistant.py "$dir/mock-assistant"
chmod 700 "$dir/mock-assistant"
xcrun swiftc -parse-as-library -D ODDOT_MEMORY_TEST -D ODDOT_ASSISTANT_FIXTURE \
    -whole-module-optimization -Onone -swift-version 5 -target "$(uname -m)-apple-macos26.0" \
    "$dir"/sources/*.swift Tools/Dream2Checks.swift -o "$dir/Dream2Checks"
HOME="$dir/profile" CFFIXED_USER_HOME="$dir/profile" "$dir/Dream2Checks" "$@"
