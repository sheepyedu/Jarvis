#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"/..
DEVELOPER_DIR="$(bash Tools/developer-dir.sh)"
export DEVELOPER_DIR
umask 077
ulimit -c 0
dir=$(mktemp -d "$TMPDIR/OddotInteractions.XXXXXXXX")
trap 'rm -rf "$dir"' EXIT
mkdir -p "$dir/src" "$dir/home" "$dir/project/connectors"
touch "$dir/project/connectors/CONNECTORS.md"
cp Resources/OddotID/runtime.py "$dir/runtime.py"
cp Tools/mock-assistant.py "$dir/mock-assistant"
chmod 700 "$dir/mock-assistant"
cp Oddot/*.swift Tools/ConversationInteractionChecks.swift "$dir/src/"
sed '/@main struct OddotDesktop/,/^}/d' Oddot/OddotApp.swift > "$dir/src/OddotApp.swift"
sed '/^struct AuroraStill/,$d' Tools/AuroraChecks.swift > "$dir/src/Snapshot.swift"
xcrun swiftc -parse-as-library -D ODDOT_WORK_TEST -D ODDOT_MEMORY_TEST -D ODDOT_ASSISTANT_FIXTURE -whole-module-optimization -Onone -swift-version 5 -target "$(uname -m)-apple-macos26.0" "$dir/src/"*.swift -o "$dir/interactions"
out="$PWD/.build/interaction-views"
if [[ $# -gt 0 ]]; then out="$1"; fi
ODDOT_WORK_FIXTURE="$dir" CFFIXED_USER_HOME="$dir/home" HOME="$dir/home" ODDOT_PROJECT_ROOT="$dir/project" "$dir/interactions" "$out"

