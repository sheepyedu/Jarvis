#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"/..
DEVELOPER_DIR="$(bash Tools/developer-dir.sh)"
export DEVELOPER_DIR
umask 077
tmp=$(mktemp -d "${TMPDIR:-/tmp}/JarvisFilterChecks.XXXXXXXX")
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/home"
xcrun swiftc -parse-as-library -whole-module-optimization -Onone -swift-version 5 \
    -target "$(uname -m)-apple-macos26.0" Jarvis/JarvisHooks.swift Jarvis/ConnectorFilterServer.swift \
    Tools/FilterServerChecks.swift -o "$tmp/check"
HOME="$tmp/home" CFFIXED_USER_HOME="$tmp/home" "$tmp/check" "$tmp/home"
