#!/bin/bash
# Explicit opt-in only. The two documents and the question are compiled into the
# probe. No user-provided paths, evaluation corpora or connector roots.
set -euo pipefail
if [[ $# != 1 || $1 != --online ]]; then
    echo 'Usage: bash macOS/Tools/check-material-online.sh --online' >&2
    echo 'Uses the current Codex login and submits a synthetic study and Home question.' >&2
    exit 64
fi
cd "$(dirname "$0")"/..
export DEVELOPER_DIR="$(bash Tools/developer-dir.sh)"
umask 077
area=$(mktemp -d /private/tmp/jarvis-online.XXXXXXXX)
trap 'rm -rf "$area"' EXIT
mkdir -p "$area"/{src,profile,tmp,project/connectors}
touch "$area/project/connectors/CONNECTORS.md"
cp Jarvis/*.swift Tools/MaterialOnlineChecks.swift "$area/src/"
sed '/@main struct JarvisDesktop/,/^}/d' Jarvis/JarvisApp.swift > "$area/src/JarvisApp.swift"
xcrun swiftc -parse-as-library -swift-version 5 -D JARVIS_MEMORY_TEST -whole-module-optimization \
    -Onone -target "$(uname -m)-apple-macos26.0" "$area"/src/*.swift -o "$area/probe"
cd "$area/project"
env -i PATH=/usr/bin:/bin:/usr/sbin:/sbin HOME="$area/profile" CFFIXED_USER_HOME="$area/profile" \
    TMPDIR="$area/tmp/" CODEX_HOME="${CODEX_HOME:-$HOME/.codex}" JARVIS_PROJECT_ROOT="$area/project" \
    LANG=en_US.UTF-8 "$area/probe"
