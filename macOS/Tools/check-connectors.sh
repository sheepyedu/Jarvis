#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"/..
DEVELOPER_DIR="$(bash Tools/developer-dir.sh)"
export DEVELOPER_DIR
snapshot=$(mktemp -d "${TMPDIR:-/tmp}/OddotConnectors.XXXXXX")
trap 'rm -rf "$snapshot"' EXIT
# Resolve the actual interpreter. Invoking the /usr/bin developer-tool shim
# under the bundled python3.12 name can open the macOS installer.
python="$(xcrun --find python3)"
"$python" ../connectors/tools/package_wechat.py --fixture "$snapshot/Oddot-WeChat.zip"
"$python" -B Tools/Exchange/build.py --stage "$snapshot/catalog"
if [[ "${1:-}" != --swift-only ]]; then
    ../connectors/.venv/bin/python Tools/check-connector-guides.py
fi
cp Oddot/*.swift "$snapshot/"
sed '/@main struct OddotDesktop/,/^}/d' Oddot/OddotApp.swift > "$snapshot/OddotApp.swift"
xcrun swiftc -parse-as-library -whole-module-optimization -Onone -swift-version 5 -target "$(uname -m)-apple-macos26.0" "$snapshot"/*.swift Tools/ConnectorChecks.swift Tools/LocalConnectorChecks.swift Tools/WeChatSnapshotChecks.swift -o "$snapshot/run"
mkdir -p "$snapshot/home" "$snapshot/Contents/Resources/OddotID" "$snapshot/Contents/Resources/Connector/python/bin"
cp Resources/OddotID/connector_sources.py "$snapshot/Contents/Resources/OddotID/"
ln -s "$python" "$snapshot/Contents/Resources/Connector/python/bin/python3.12"
HOME="$snapshot/home" CFFIXED_USER_HOME="$snapshot/home" /usr/bin/sandbox-exec -f Tools/check-preferences.sb "$snapshot/run"
