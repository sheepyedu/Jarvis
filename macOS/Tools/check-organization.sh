#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"/..
umask 077
DEVELOPER_DIR="$(bash Tools/developer-dir.sh)"
export DEVELOPER_DIR
area=$(mktemp -d "${TMPDIR:-/tmp/}/OddotOrganization.XXXXXX")
trap 'rm -rf "$area"' EXIT
out="${1:-$PWD/.build/organization}"
mkdir -p "$area"/{src,home} "$out"
cp Oddot/*.swift "$area/src/"
sed '/@main struct OddotDesktop/,/^}/d' Oddot/OddotApp.swift > "$area/src/OddotApp.swift"
# Reuse the offscreen checks in the regular Swift suite, without a second app entry point.
cp Tools/PeopleChecks.swift "$area/src/"
sed 's/^@main struct OrbitChecks/struct OrbitChecks/' Tools/OrbitChecks.swift > "$area/src/OrbitChecks.swift"
xcrun swiftc -parse-as-library -swift-version 5 -D ODDOT_ASSISTANT_FIXTURE -D ODDOT_MEMORY_TEST -whole-module-optimization -Onone -target "$(uname -m)-apple-macos26.0" "$area/src/"*.swift Tools/OrganizationChecks.swift -o "$area/OrganizationCheck"
if [[ -n "${ODDOT_TEST_COPY:-}" ]]; then cp "$area/OrganizationCheck" "$ODDOT_TEST_COPY/";fi
HOME="$area/home" CFFIXED_USER_HOME="$area/home" /usr/bin/sandbox-exec -f Tools/check-preferences.sb "$area/OrganizationCheck" "$out" "$area/home"
