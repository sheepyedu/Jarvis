#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"/..
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
tmp=$(mktemp -d "${TMPDIR:-/tmp}/JarvisUpdateControls.XXXXXX")
trap 'rm -r "$tmp"' EXIT
out="${1:-$PWD/.build/update-controls}"
mkdir "$tmp/home" "$tmp/src"
cp Jarvis/*.swift "$tmp/src/"
cp Tools/UpdateControlChecks.swift "$tmp/UpdateControlChecks.swift"
sed '/@main struct JarvisDesktop/,/^}/d' Jarvis/JarvisApp.swift > "$tmp/Root.swift"
sed 's/AppUpdater/UpdateUIStub/g;s/Bundle.main.infoDictionary/UpdateUIStub.bundleInfo/' Jarvis/UpdateControls.swift > "$tmp/Controls.swift"
xcrun swiftc -parse-as-library -D JARVIS_MEMORY_TEST -whole-module-optimization -Onone -swift-version 5 \
    -target "$(uname -m)-apple-macos26.0" $(find "$tmp/src" -name '*.swift' ! -name 'JarvisApp.swift' ! -name 'UpdateControls.swift') \
    "$tmp/Root.swift" "$tmp/Controls.swift" "$tmp/UpdateControlChecks.swift" -o "$tmp/UpdateControlChecks"
HOME="$tmp/home" CFFIXED_USER_HOME="$tmp/home" "$tmp/UpdateControlChecks" "$out"
