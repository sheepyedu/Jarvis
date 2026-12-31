#!/bin/bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "$ROOT/.." && pwd)"
if [[ -f "$REPO_ROOT/macOS/Tools/developer-dir.sh" ]]; then
  export DEVELOPER_DIR="$(bash "$REPO_ROOT/macOS/Tools/developer-dir.sh")"
elif [[ -z "${DEVELOPER_DIR:-}" && -d /Applications/Xcode.app/Contents/Developer ]]; then
  export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi

CONFIGURATION="${CONFIGURATION:-Debug}"
SDK="${SDK:-watchsimulator}"
DERIVED="${DERIVED_DIR:-$ROOT/.build/Derived}"

python3 "$ROOT/Tools/project.py"

# The system Bash 3.2 raises an unbound-variable error when an empty
# array is expanded under set -u. A signed build still needs its destination.
BUILD_ARGS=(-jobs "${WATCH_JOBS:-2}")
case "$SDK" in
  watchsimulator*) BUILD_ARGS+=(-destination 'generic/platform=watchOS Simulator') ;;
  watchos*) BUILD_ARGS+=(-destination 'generic/platform=watchOS') ;;
esac
if [[ -z "${JARVIS_WATCH_TEAM_ID:-}" && ! -f "$ROOT/Signing.local.xcconfig" ]]; then
  BUILD_ARGS+=(CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO)
fi

xcodebuild \
  -project "$ROOT/JarvisWatch.xcodeproj" \
  -scheme JarvisWatch \
  -configuration "$CONFIGURATION" \
  -sdk "$SDK" \
  -derivedDataPath "$DERIVED" \
  "${BUILD_ARGS[@]}" \
  build

echo "Built MemoraX Work.app ($CONFIGURATION / $SDK) at $DERIVED/Build/Products/${CONFIGURATION}-${SDK}/MemoraX Work.app"
