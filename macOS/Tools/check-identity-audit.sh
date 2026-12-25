#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"/..
umask 077
test "$1" = --snapshot
test -f "$2/records.json" && test -f "$2/desk.json"
temp=$(mktemp -d /private/tmp/jarvis-identity.XXXXXXXX)
trap 'rm -rf "$temp"' EXIT
DEVELOPER_DIR="$(bash Tools/developer-dir.sh)"
export DEVELOPER_DIR
cp Jarvis/*.swift Tools/IdentityAudit.swift "$temp/"
sed '/@main struct JarvisDesktop/,/^}/d' Jarvis/JarvisApp.swift >"$temp/JarvisApp.swift"
if [[ "$3" == xhigh ]]; then
  sed -i '' 's/effort=\\"high\\"/effort=\\"xhigh\\"/g' "$temp/DreamingEngine.swift"
  grep -q 'xhigh' "$temp/DreamingEngine.swift"
else
  test "$3" = high
  sed -i '' 's/deepReview:stage.consolidates || stage == .audit/deepReview:false/g' "$temp/DreamPass.swift"
fi
xcrun swiftc -parse-as-library -D JARVIS_MEMORY_TEST -whole-module-optimization -Onone -swift-version 5 -target "$(uname -m)-apple-macos26.0" "$temp"/*.swift -o "$temp/probe"
if [[ -n "${JARVIS_TEST_COPY:-}" ]]; then cp "$temp/probe" "$JARVIS_TEST_COPY/"; fi
"$temp/probe" "$1" "$2" "${4:-}"
