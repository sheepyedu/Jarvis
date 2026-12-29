#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
testdir=$(mktemp -d "${TMPDIR:-/tmp}/jarvis-materials.XXXXXXXX")
trap 'find "$testdir" -depth -delete' EXIT
xcrun swiftc -parse-as-library -swift-version 5 -target "$(uname -m)-apple-macos26.0" \
  Jarvis/MaterialStore.swift Tools/MaterialStoreChecks.swift -o "$testdir/checks"
"$testdir/checks"
