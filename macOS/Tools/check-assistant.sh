#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"/..
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
mkdir -p .build
dir=$(mktemp -d "$PWD/.build/assistant-test.XXXXXX")
trap 'rm -rf "$dir"' EXIT
mkdir -p "$dir/sources"
cp Jarvis/*.swift "$dir/sources/"
sed '/@main struct JarvisDesktop/,/^}/d' Jarvis/JarvisApp.swift > "$dir/Root.swift"
mkdir -p "$dir/connectors"
touch "$dir/connectors/CONNECTORS.md"
export JARVIS_PROJECT_ROOT="$dir"
cp Tools/mock-assistant.py "$dir/mock-assistant"
chmod 700 "$dir/mock-assistant"
mkdir "$dir/tests" "$dir/profile"
cp Tools/{WorkScope,MultiAccount,Consolidation,DreamInput,Edit,Dispatch,Channel,Notification,Question,Runtime,Completion,Transaction,RecoveryBoundary,Setup,FirstDream,Assistant}Checks.swift "$dir/tests/"
xcrun swiftc -parse-as-library -D JARVIS_ASSISTANT_FIXTURE -D JARVIS_MEMORY_TEST -whole-module-optimization -Onone -swift-version 5 -target "$(uname -m)-apple-macos26.0" $(find "$dir/sources" -name '*.swift' ! -name 'JarvisApp.swift') "$dir"/Root.swift "$dir"/tests/*.swift -o "$dir/Test Assistant"
if [[ -n "${JARVIS_TEST_COPY:-}" ]]; then cp "$dir/Test Assistant" "$JARVIS_TEST_COPY/"; fi
HOME="$dir/profile" CFFIXED_USER_HOME="$dir/profile" "$dir/Test Assistant" "$@"
