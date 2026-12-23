#!/bin/bash
set -eu
cd "$(dirname "$0")"/..
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
mkdir -p .build
sed '/@main struct JarvisDesktop/,/^}/d' Jarvis/JarvisApp.swift >.build/Root.swift
xcrun swiftc -parse-as-library -D JARVIS_PREVIEW -whole-module-optimization -Onone -swift-version 5 -target "$(uname -m)-apple-macos26.0" $(find Jarvis -name '*.swift' ! -name 'JarvisApp.swift') .build/Root.swift Tools/Preview.swift Tools/Checks.swift Tools/AuroraChecks.swift Tools/SignalChecks.swift Tools/TaskChecks.swift Tools/WeChatChecks.swift Tools/LocalConnectorChecks.swift Tools/SidebarChecks.swift Tools/PortraitChecks.swift Tools/PeopleChecks.swift Tools/SkyChecks.swift -o .build/preview
.build/preview .build/previews
