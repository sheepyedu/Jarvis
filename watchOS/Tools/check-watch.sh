#!/bin/bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
REPO_ROOT="$(cd "$ROOT/.." && pwd)"
export DEVELOPER_DIR="$(bash "$REPO_ROOT/macOS/Tools/developer-dir.sh")"

TMP="$(mktemp -d "${TMPDIR:-/tmp}/oddot-watch-checks.XXXXXX")"
trap 'rm -rf "$TMP"' EXIT
export WATCH_AUDIO_FIXTURE_DIR="$TMP/synthetic-pairs"

echo "==> 1. Watch SharedCore speech-gate, interruption & todo sync checks"
xcrun swiftc \
  -parse-as-library \
  -swift-version 5 \
  -Onone \
  -target "$(uname -m)-apple-macos15.0" \
  "$ROOT/SharedCore/WatchSyncModels.swift" \
  "$ROOT/SharedCore/AcousticSpeechDSP.swift" \
  "$ROOT/SharedCore/SpeechGateEngine.swift" \
  "$ROOT/SharedCore/WatchClipTransfer.swift" \
  "$ROOT/SharedCore/WatchTodoSyncStore.swift" \
  "$ROOT/Tools/WatchCoreChecks.swift" \
  -o "$TMP/watch-core-checks"
"$TMP/watch-core-checks"

echo "==> 2. macOS OddotWatchSync bidirectional integration checks"
SRC="$TMP/mac-src"
cp -R "$REPO_ROOT/macOS/Oddot" "$SRC"
sed '/@main struct OddotDesktop/,/^}/d' "$REPO_ROOT/macOS/Oddot/OddotApp.swift" > "$SRC/OddotApp.swift"
cp "$REPO_ROOT/macOS/Tools/WatchMacSyncChecks.swift" "$ROOT/SharedCore/WatchSyncModels.swift" "$ROOT/SharedCore/WatchTodoSyncStore.swift" "$SRC/"

ZSTD=""
for candidate in /opt/homebrew/opt/zstd/lib/libzstd.a /usr/local/opt/zstd/lib/libzstd.a; do
  if [[ -f "$candidate" ]]; then ZSTD="$candidate"; break; fi
done

SWIFTC_FLAGS=(-parse-as-library -swift-version 5 -Onone -whole-module-optimization -target "$(uname -m)-apple-macos26.0" -D WATCH_SHARED_INTEROP -D ODDOT_MEMORY_TEST -D ODDOT_ASSISTANT_FIXTURE)
if [[ -n "$ZSTD" ]]; then
  SWIFTC_FLAGS+=(-D ODDOT_ZSTD "$ZSTD")
fi

xcrun swiftc "${SWIFTC_FLAGS[@]}" "$SRC"/*.swift -o "$TMP/watch-mac-checks"
mkdir -p "$TMP/mac-home"
if [[ "${WATCH_SIM_INTEROP:-0}" == 1 ]]; then
    bash "$ROOT/Tools/watch-exchange.sh" "$TMP/watch-mac-checks" "$TMP/mac-home" "$TMP/exchange"
else
    HOME="$TMP/mac-home" CFFIXED_USER_HOME="$TMP/mac-home" "$TMP/watch-mac-checks"
fi

echo "==> 3. Python Watch sidecar & timeline mapping tests"
PYTHONDONTWRITEBYTECODE=1 "$REPO_ROOT/connectors/.venv/bin/python" -m pytest -p no:cacheprovider -q "$REPO_ROOT/connectors/tests/test_watch_recordings.py"

echo "==> 4. watchOS Simulator & Device SDK compile verification"
DERIVED_DIR="$TMP/Derived" bash "$ROOT/build.sh" >/dev/null
DERIVED_DIR="$TMP/Derived" SDK=watchos bash "$ROOT/build.sh" >/dev/null

# Verify Info.plist has concrete expanded iCloud container key (no unexpanded $(VAR))
PLIST="$TMP/Derived/Build/Products/Debug-watchos/OddotWatch.app/Info.plist"
python3 - "$PLIST" <<'PY'
import plistlib, sys
info = plistlib.loads(open(sys.argv[1], "rb").read())
containers = info.get("NSUbiquitousContainers") or {}
assert containers and all("$(" not in k for k in containers), f"Unexpanded iCloud container key: {containers}"
assert "audio" in (info.get("UIBackgroundModes") or []), "Missing audio background mode"
assert info.get("WKWatchOnly") is True, "Standalone watch-only app must set WKWatchOnly=true"
assert "WKRunsIndependentlyOfCompanionApp" not in info, "Must not combine WKWatchOnly with WKRunsIndependentlyOfCompanionApp"
print("PASS Watch Info.plist verified:", list(containers.keys()))
PY

echo "ALL ODDOT WATCH CHECKS PASSED"
