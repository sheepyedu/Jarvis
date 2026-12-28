#!/bin/bash
set -eu
cd "$(dirname "$0")"/..
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
mkdir -p .build
sed '/@main struct OddotDesktop/,/^}/d' Oddot/OddotApp.swift >.build/Root.swift
xcrun swiftc -parse-as-library -D ODDOT_PREVIEW -whole-module-optimization -Onone -swift-version 5 -target "$(uname -m)-apple-macos26.0" $(find Oddot -name '*.swift' ! -name 'OddotApp.swift') .build/Root.swift Tools/Preview.swift Tools/Checks.swift Tools/AuroraChecks.swift Tools/SignalChecks.swift Tools/TaskChecks.swift Tools/WeChatChecks.swift Tools/LocalConnectorChecks.swift Tools/SidebarChecks.swift Tools/PortraitChecks.swift Tools/PeopleChecks.swift Tools/SkyChecks.swift -o .build/preview
.build/preview .build/previews
