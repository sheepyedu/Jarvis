#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"/..
DEVELOPER_DIR="$(bash Tools/developer-dir.sh)"
export DEVELOPER_DIR
umask 077
tmp=$(mktemp -d "${TMPDIR:-/tmp}/OddotMobileChecks.XXXXXXXX")
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/home" "$tmp/run" "$tmp/src"
# Take a consistent build input while other app targets may still be editing.
# Retain all app types and strip only the application's competing entry point.
cp Oddot/*.swift Tools/MobileGatewayChecks.swift "$tmp/src/"
sed '/@main struct OddotDesktop/,/^}/d' Oddot/OddotApp.swift > "$tmp/src/OddotApp.swift"
sources=("$tmp/src/"*.swift)
core=../ios/Packages/OddotMobileCore/Sources/OddotMobileCore
if [[ -f "$core/RelayTransportClient.swift" && -f "$core/SyncOutboxEngine.swift" ]]; then
    mkdir "$tmp/core"
    cp "$core/"*.swift "$tmp/core/"
    xcrun swiftc -parse-as-library -whole-module-optimization -Onone -swift-version 6 \
        -target "$(uname -m)-apple-macos26.0" -module-name OddotMobileCore -emit-library -static \
        -emit-module -emit-module-path "$tmp/OddotMobileCore.swiftmodule" "$tmp/core/"*.swift -o "$tmp/libOddotMobileCore.a"
    sources+=(-I "$tmp" -L "$tmp" -lOddotMobileCore)
fi
xcrun swiftc -parse-as-library -whole-module-optimization -num-threads 4 -Onone -swift-version 5 \
    -target "$(uname -m)-apple-macos26.0" "${sources[@]}" -o "$tmp/check"
unset ODDOT_MOBILE_TEST_NODE ODDOT_MOBILE_TEST_RELAY
if command -v node >/dev/null && [[ -r ../relay/server/server.mjs ]] && node -e 'process.exit(+process.versions.node.split(".")[0] < 20 ? 1 : 0)'; then
    export ODDOT_MOBILE_TEST_NODE="$(command -v node)"
    export ODDOT_MOBILE_TEST_RELAY="$PWD/../relay/server/server.mjs"
fi
HOME="$tmp/home" CFFIXED_USER_HOME="$tmp/home" TMPDIR="$tmp/run" "$tmp/check" "$tmp/home"
