#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"/..
DEVELOPER_DIR="$(bash Tools/developer-dir.sh)"
export DEVELOPER_DIR
umask 077
ulimit -c 0
dir=$(mktemp -d "${TMPDIR:-/tmp}/JarvisTourCheck.XXXXXXXX")
trap 'rm -rf "$dir"' EXIT
mkdir -p "$dir/src" "$dir/home" "$dir/project/connectors" "$dir/project/macOS"
touch "$dir/project/connectors/CONNECTORS.md"
ln -s "$PWD/Resources" "$dir/project/macOS/Resources"
cp Jarvis/*.swift Tools/FirstUseTourChecks.swift "$dir/src/"
sed '/@main struct JarvisDesktop/,/^}/d' Jarvis/JarvisApp.swift > "$dir/src/JarvisApp.swift"
xcrun swiftc -parse-as-library -D JARVIS_WORK_TEST -D JARVIS_MEMORY_TEST -D JARVIS_ASSISTANT_FIXTURE -whole-module-optimization -Onone -swift-version 5 -target "$(uname -m)-apple-macos26.0" "$dir/src/"*.swift -o "$dir/tour"
if [[ -n "${JARVIS_TEST_COPY:-}" ]]; then cp "$dir/tour" "$JARVIS_TEST_COPY/"; fi
HOME="$dir/home" CFFIXED_USER_HOME="$dir/home" JARVIS_PROJECT_ROOT="$dir/project" /usr/bin/sandbox-exec -f Tools/check-preferences.sb "$dir/tour" "${1:-$PWD/.build/tour-previews}" "${@:2}"
