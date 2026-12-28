#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"/..
DEVELOPER_DIR="$(bash Tools/developer-dir.sh)"
export DEVELOPER_DIR
umask 077
ulimit -c 0
dir=$(mktemp -d "${TMPDIR:-/tmp}/OddotTourCheck.XXXXXXXX")
trap 'rm -rf "$dir"' EXIT
mkdir -p "$dir/src" "$dir/home" "$dir/project/connectors" "$dir/project/macOS"
touch "$dir/project/connectors/CONNECTORS.md"
ln -s "$PWD/Resources" "$dir/project/macOS/Resources"
cp Oddot/*.swift Tools/FirstUseTourChecks.swift "$dir/src/"
sed '/@main struct OddotDesktop/,/^}/d' Oddot/OddotApp.swift > "$dir/src/OddotApp.swift"
xcrun swiftc -parse-as-library -D ODDOT_WORK_TEST -D ODDOT_MEMORY_TEST -D ODDOT_ASSISTANT_FIXTURE -whole-module-optimization -Onone -swift-version 5 -target "$(uname -m)-apple-macos26.0" "$dir/src/"*.swift -o "$dir/tour"
if [[ -n "${ODDOT_TEST_COPY:-}" ]]; then cp "$dir/tour" "$ODDOT_TEST_COPY/"; fi
HOME="$dir/home" CFFIXED_USER_HOME="$dir/home" ODDOT_PROJECT_ROOT="$dir/project" /usr/bin/sandbox-exec -f Tools/check-preferences.sb "$dir/tour" "${1:-$PWD/.build/tour-previews}" "${@:2}"
