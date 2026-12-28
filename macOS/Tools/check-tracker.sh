#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"/..
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
mkdir -p .build
sed '/@main struct OddotDesktop/,/^}/d' Oddot/OddotApp.swift >.build/TrackerRoot.swift
xcrun swiftc -D ODDOT_TRACKER_TEST -parse-as-library -whole-module-optimization -Onone -swift-version 5 -target "$(uname -m)-apple-macos26.0" $(find Oddot -name '*.swift' ! -name 'OddotApp.swift') .build/TrackerRoot.swift Tools/TrackerChecks.swift -o .build/tracker-check
.build/tracker-check
