#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"/..
DEVELOPER_DIR="$(bash Tools/developer-dir.sh)"
export DEVELOPER_DIR
umask 077
dir=$(mktemp -d "$TMPDIR/JarvisWorkDispatch.XXXXXXXX")
trap 'rm -rf "$dir"' EXIT
mkdir -p "$dir/src" "$dir/home" "$dir/project/connectors"
touch "$dir/project/connectors/CONNECTORS.md"
cp Resources/JarvisID/runtime.py "$dir/runtime.py"
cp Tools/mock-work-orca.py "$dir/mock-orca"
chmod 700 "$dir/mock-orca"
cp Tools/mock-assistant.py "$dir/mock-assistant"
chmod 700 "$dir/mock-assistant"
cp Jarvis/*.swift Tools/WorkDispatchViewChecks.swift "$dir/src/"
sed '/@main struct JarvisDesktop/,/^}/d' Jarvis/JarvisApp.swift >"$dir/src/JarvisApp.swift"
xcrun swiftc -parse-as-library -D JARVIS_WORK_TEST -D JARVIS_MEMORY_TEST -D JARVIS_ASSISTANT_FIXTURE -whole-module-optimization -Onone -swift-version 5 -target "$(uname -m)-apple-macos26.0" "$dir/src/"*.swift -o "$dir/view-test"
out="$PWD/.build/work-dispatch"
if [[ $# -gt 0 ]]; then out="$1";fi
JARVIS_WORK_FIXTURE="$dir" CFFIXED_USER_HOME="$dir/home" HOME="$dir/home" JARVIS_PROJECT_ROOT="$dir/project" "$dir/view-test" "$out"
