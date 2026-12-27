#!/bin/bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$ROOT"
export DEVELOPER_DIR="$(bash macOS/Tools/developer-dir.sh)"
work="$(mktemp -d "${TMPDIR:-/tmp}/jarvis-watch-matrix.XXXXXX")"
trap 'rm -rf "$work"' EXIT
xcrun swiftc -parse-as-library -swift-version 5 -Onone watchOS/SharedCore/WatchSyncModels.swift \
    watchOS/SharedCore/WatchTodoSyncStore.swift watchOS/Tools/WatchMatrix.swift -o "$work/matrix"
"$work/matrix" "${WATCH_MATRIX_OUTPUT:-$ROOT/output/interop72/watch}"
