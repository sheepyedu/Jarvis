#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"/..
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
mkdir -p .build/ConnectorChecks
snapshot=$(mktemp -d "$PWD/.build/ConnectorChecks/snapshot.XXXXXX")
trap 'rm -rf "$snapshot"' EXIT
cp Jarvis/*.swift "$snapshot/"
sed '/@main struct JarvisDesktop/,/^}/d' Jarvis/JarvisApp.swift >.build/ConnectorChecks/Root.swift
xcrun swiftc -parse-as-library -whole-module-optimization -Onone -swift-version 5 -target "$(uname -m)-apple-macos26.0" $(find "$snapshot" -name '*.swift' ! -name 'JarvisApp.swift') .build/ConnectorChecks/Root.swift Tools/ConnectorChecks.swift Tools/LocalConnectorChecks.swift Tools/WeChatSnapshotChecks.swift -o .build/ConnectorChecks/run
mkdir -p "$snapshot/home"
HOME="$snapshot/home" CFFIXED_USER_HOME="$snapshot/home" .build/ConnectorChecks/run
../connectors/.venv/bin/python Tools/check-connector-guides.py
