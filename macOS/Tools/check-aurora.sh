#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
base="${1:-.build/gpu19/Original.swift}"
candidate="${2:-Jarvis/Aurora.swift}"
if [[ ! -f "$base" || ! -f "$candidate" ]]; then
    echo "Usage: $0 previous-Aurora.swift [candidate-Aurora.swift]" >&2
    exit 2
fi
mkdir -p .build
out="$(mktemp -d .build/aurora-compare.XXXXXX)"
trap 'rm -rf "$out"' EXIT
sed -e 's/AuroraGPU/OriginalGPU/g' -e 's/AuroraFrame/OriginalFrame/g' "$base" > "$out/Original.swift"
shasum -a 256 "$base" "$candidate"
xcrun swiftc -parse-as-library -whole-module-optimization -O -swift-version 5 -target "$(uname -m)-apple-macos26.0" "$out/Original.swift" "$candidate" Tools/AuroraBenchmark.swift -o "$out/compare"
"$out/compare"
