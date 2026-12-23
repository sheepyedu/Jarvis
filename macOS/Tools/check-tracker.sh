#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"/..
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
mkdir -p .build
sed '/@main struct JarvisDesktop/,/^}/d' Jarvis/JarvisApp.swift >.build/TrackerRoot.swift
xcrun swiftc -D JARVIS_TRACKER_TEST -parse-as-library -whole-module-optimization -Onone -swift-version 5 -target "$(uname -m)-apple-macos26.0" $(find Jarvis -name '*.swift' ! -name 'JarvisApp.swift') .build/TrackerRoot.swift Tools/TrackerChecks.swift -o .build/tracker-check
.build/tracker-check
