#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"/..
umask 077
DEVELOPER_DIR="$(bash Tools/developer-dir.sh)"
export DEVELOPER_DIR
area=$(mktemp -d "${TMPDIR:-/tmp/}/JarvisOrganization.XXXXXX")
trap 'rm -rf "$area"' EXIT
out="${1:-$PWD/.build/organization}"
mkdir -p "$area"/{src,home} "$out"
cp Jarvis/*.swift "$area/src/"
sed '/@main struct JarvisDesktop/,/^}/d' Jarvis/JarvisApp.swift > "$area/src/JarvisApp.swift"
xcrun swiftc -parse-as-library -swift-version 5 -D JARVIS_ASSISTANT_FIXTURE -D JARVIS_MEMORY_TEST -whole-module-optimization -Onone -target "$(uname -m)-apple-macos26.0" "$area/src/"*.swift Tools/OrganizationChecks.swift -o "$area/OrganizationCheck"
if [[ -n "${JARVIS_TEST_COPY:-}" ]]; then cp "$area/OrganizationCheck" "$JARVIS_TEST_COPY/";fi
HOME="$area/home" CFFIXED_USER_HOME="$area/home" /usr/bin/sandbox-exec -f Tools/check-preferences.sb "$area/OrganizationCheck" "$out" "$area/home"
