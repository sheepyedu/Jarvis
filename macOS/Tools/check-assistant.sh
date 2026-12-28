#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"/..
DEVELOPER_DIR="$(bash Tools/developer-dir.sh)"
export DEVELOPER_DIR
umask 077
dir=$(mktemp -d "${TMPDIR:-/tmp}/assistant-test.XXXXXX")
trap 'rm -rf "$dir"' EXIT
mkdir -p "$dir/sources"
cp Oddot/*.swift "$dir/sources/"
sed '/@main struct OddotDesktop/,/^}/d' Oddot/OddotApp.swift > "$dir/sources/OddotApp.swift"
mkdir -p "$dir/connectors"
touch "$dir/connectors/CONNECTORS.md"
export ODDOT_PROJECT_ROOT="$dir"
cp Tools/mock-assistant.py "$dir/mock-assistant"
chmod 700 "$dir/mock-assistant"
mkdir "$dir/tests" "$dir/profile"
cp Tools/{ModelInputHook,HookObservation,ProfileMigration}Checks.swift "$dir/tests/"
cp Tools/{WorkScope,MultiAccount,Consolidation,DreamInput,Edit,Dispatch,Channel,Notification,Question,Runtime,Completion,Transaction,RecoveryBoundary,Setup,FirstDream,Assistant}Checks.swift "$dir/tests/"
xcrun swiftc -parse-as-library -D ODDOT_ASSISTANT_FIXTURE -D ODDOT_MEMORY_TEST -whole-module-optimization -Onone -swift-version 5 -target "$(uname -m)-apple-macos26.0" "$dir"/sources/*.swift "$dir"/tests/*.swift -o "$dir/Test Assistant"
if [[ -n "${ODDOT_TEST_COPY:-}" ]]; then cp "$dir/Test Assistant" "$ODDOT_TEST_COPY/"; fi
command=("$dir/Test Assistant" "$@")
if [[ "${1:-}" == --recovery-only ]]; then
    command=(/usr/bin/sandbox-exec -f Tools/check-preferences.sb "${command[@]}")
fi
HOME="$dir/profile" CFFIXED_USER_HOME="$dir/profile" "${command[@]}"
