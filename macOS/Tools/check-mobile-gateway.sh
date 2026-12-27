#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"/..
DEVELOPER_DIR="$(bash Tools/developer-dir.sh)"
export DEVELOPER_DIR
umask 077
tmp=$(mktemp -d "${TMPDIR:-/tmp}/JarvisMobileChecks.XXXXXXXX")
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/home" "$tmp/run" "$tmp/src"
# Take a consistent build input while other app targets may still be editing.
# Retain all app types and strip only the application's competing entry point.
cp Jarvis/*.swift Tools/MobileGatewayChecks.swift "$tmp/src/"
sed '/@main struct JarvisDesktop/,/^}/d' Jarvis/JarvisApp.swift > "$tmp/src/JarvisApp.swift"
sources=("$tmp/src/"*.swift)
core=../ios/Packages/JarvisMobileCore/Sources/JarvisMobileCore
if [[ -f "$core/RelayTransportClient.swift" && -f "$core/SyncOutboxEngine.swift" ]]; then
    mkdir "$tmp/core"
    cp "$core/"*.swift "$tmp/core/"
    xcrun swiftc -parse-as-library -whole-module-optimization -Onone -swift-version 6 \
        -target "$(uname -m)-apple-macos26.0" -module-name JarvisMobileCore -emit-library -static \
        -emit-module -emit-module-path "$tmp/JarvisMobileCore.swiftmodule" "$tmp/core/"*.swift -o "$tmp/libJarvisMobileCore.a"
    sources+=(-I "$tmp" -L "$tmp" -lJarvisMobileCore)
fi
xcrun swiftc -parse-as-library -whole-module-optimization -num-threads 4 -Onone -swift-version 5 \
    -target "$(uname -m)-apple-macos26.0" "${sources[@]}" -o "$tmp/check"
unset JARVIS_MOBILE_TEST_NODE JARVIS_MOBILE_TEST_RELAY
if command -v node >/dev/null && [[ -r ../relay/server/server.mjs ]] && node -e 'process.exit(+process.versions.node.split(".")[0] < 20 ? 1 : 0)'; then
    export JARVIS_MOBILE_TEST_NODE="$(command -v node)"
    export JARVIS_MOBILE_TEST_RELAY="$PWD/../relay/server/server.mjs"
fi
HOME="$tmp/home" CFFIXED_USER_HOME="$tmp/home" TMPDIR="$tmp/run" "$tmp/check" "$tmp/home"
