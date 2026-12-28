#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"/..
umask 077
ulimit -c 0
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
dir=$(mktemp -d "${TMPDIR:-/tmp}/OddotBench.XXXXXXXX")
trap 'rm -rf "$dir"' EXIT
mkdir -p "$dir"/{src,home,project/connectors,project/macOS}
touch "$dir/project/connectors/CONNECTORS.md"
ln -s "$PWD/Resources" "$dir/project/macOS/Resources"
ln -s "$PWD/Resources/Math" "$dir/Math"
cp Oddot/*.swift "$dir/src/"
sed '/@main struct OddotDesktop/,/^}/d' Oddot/OddotApp.swift > "$dir/src/OddotApp.swift"
cp Tools/mock-assistant.py "$dir/mock-assistant"
chmod 700 "$dir/mock-assistant"
if [[ "${1:-}" == "--routes" && ( $# -eq 1 || ( $# -eq 2 && "$2" == "--dense" ) ) ]]; then
  cp Tools/ChatPageBench.swift "$dir/src/"
elif [[ "${1:-}" == "--bench" ]]; then
  shift
  if [[ $# -ne 1 || ! -f "$1" ]]; then echo "Usage: $0 --bench path/to/ChatLog.json" >&2; exit 2; fi
  cp Tools/ChatPageBench.swift "$dir/src/"
else
  if [[ $# -eq 0 || "$1" == "--drag" ]];then set -- "$PWD/.build/work-chat-checks" "$@";fi
  cp Tools/{Question,Notification,WorkChat}Checks.swift "$dir/src/"
fi
xcrun swiftc -parse-as-library -D ODDOT_WORK_TEST -D ODDOT_MEMORY_TEST -D ODDOT_ASSISTANT_FIXTURE -whole-module-optimization -Onone -swift-version 5 -target "$(uname -m)-apple-macos26.0" "$dir/src/"*.swift -o "$dir/check"
if [[ -n "${ODDOT_TEST_COPY:-}" ]]; then cp "$dir/check" "$dir/mock-assistant" "$ODDOT_TEST_COPY/";fi
HOME="$dir/home" CFFIXED_USER_HOME="$dir/home" ODDOT_PROJECT_ROOT="$dir/project" NSUnbufferedIO=YES "$dir/check" "$@"
