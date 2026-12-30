#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"/..
DEVELOPER_DIR="$(bash Tools/developer-dir.sh)"
export DEVELOPER_DIR
umask 077
ulimit -c 0
tmp=$(mktemp -d "${TMPDIR:-/tmp}/JarvisAgentDispatch.XXXXXXXX")
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/src" "$tmp/home" "$tmp/tmp" "$tmp/project/connectors"
touch "$tmp/project/connectors/CONNECTORS.md"
cp Jarvis/*.swift "$tmp/src/"
sed '/@main struct JarvisDesktop/,/^}/d' Jarvis/JarvisApp.swift > "$tmp/src/JarvisApp.swift"
xcrun swiftc -parse-as-library -D JARVIS_MEMORY_TEST -whole-module-optimization -Onone -swift-version 5 \
    -target "$(uname -m)-apple-macos26.0" "$tmp/src/"*.swift Tools/AgentDispatchChecks.swift -o "$tmp/check"
HOME="$tmp/home" CFFIXED_USER_HOME="$tmp/home" TMPDIR="$tmp/tmp/" JARVIS_PROJECT_ROOT="$tmp/project" \
    "$tmp/check" "$tmp/home"
