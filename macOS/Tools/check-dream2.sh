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
export JARVIS_PROJECT_ROOT="$dir"
cp Jarvis/*.swift Tools/Dream2Checks.swift Tools/MaterialLifecycleChecks.swift ../benchmarks/swift_v4/FrozenReadback.swift "$dir/sources/"
sed '/@main struct JarvisDesktop/,/^}/d' Jarvis/JarvisApp.swift > "$dir/sources/JarvisApp.swift"
/usr/bin/python3 -I -B Tools/material-office-fixtures.py "$dir"
cp Tools/mock-assistant.py "$dir/mock-assistant"
chmod 700 "$dir/mock-assistant"
xcrun swiftc -parse-as-library -D JARVIS_MEMORY_TEST -D JARVIS_ASSISTANT_FIXTURE \
    -whole-module-optimization -Onone -swift-version 5 -target "$(uname -m)-apple-macos26.0" \
    "$dir"/sources/*.swift -o "$dir/Dream2Checks"
if [[ -n "${JARVIS_TEST_COPY:-}" ]]; then cp "$dir/Dream2Checks" "$JARVIS_TEST_COPY/"; fi
HOME="$dir/profile" CFFIXED_USER_HOME="$dir/profile" "$dir/Dream2Checks" "$@"
