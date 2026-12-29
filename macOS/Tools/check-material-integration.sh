#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
export DEVELOPER_DIR="$(bash Tools/developer-dir.sh)"
area=$(mktemp -d "${TMPDIR:-/tmp}/jarvis-materials-ui.XXXXXXXX")
trap 'find "$area" -depth -delete' EXIT
mkdir -p "$area/home" "$area/data" "$area/src"
cp Jarvis/*.swift "$area/src/"
sed '/@main struct JarvisDesktop/,/^}/d' Jarvis/JarvisApp.swift > "$area/src/JarvisApp.swift"
xcrun swiftc -parse-as-library -swift-version 5 -D JARVIS_PREVIEW -whole-module-optimization -Onone \
  -target "$(uname -m)-apple-macos26.0" "$area/src/"*.swift \
  Tools/AuroraChecks.swift Tools/SidebarChecks.swift Tools/MaterialIntegrationChecks.swift -o "$area/checks"
if [[ -n "${JARVIS_TEST_COPY:-}" ]]; then cp "$area/checks" "$JARVIS_TEST_COPY/MaterialIntegrationChecks"; fi
HOME="$area/home" CFFIXED_USER_HOME="$area/home" /usr/bin/sandbox-exec -f Tools/check-preferences.sb \
  "$area/checks" "$area/data" "$@"
