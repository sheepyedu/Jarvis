#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"/..
export DEVELOPER_DIR="${DEVELOPER_DIR:-$(xcode-select -p)}"
if [[ "${1:-}" == --swift-only ]]; then
    # The Python suite checks the guide grammar separately.
    /usr/bin/python3 ../connectors/tools/package_wechat.py --ensure
else
    ../connectors/.venv/bin/python Tools/check-connector-guides.py
fi
snapshot=$(mktemp -d "${TMPDIR:-/tmp}/JarvisConnectors.XXXXXX")
trap 'rm -rf "$snapshot"' EXIT
cp Jarvis/*.swift "$snapshot/"
sed '/@main struct JarvisDesktop/,/^}/d' Jarvis/JarvisApp.swift > "$snapshot/JarvisApp.swift"
xcrun swiftc -parse-as-library -whole-module-optimization -Onone -swift-version 5 -target "$(uname -m)-apple-macos26.0" "$snapshot"/*.swift Tools/ConnectorChecks.swift Tools/LocalConnectorChecks.swift Tools/WeChatSnapshotChecks.swift -o "$snapshot/run"
mkdir -p "$snapshot/home"
HOME="$snapshot/home" CFFIXED_USER_HOME="$snapshot/home" "$snapshot/run"
