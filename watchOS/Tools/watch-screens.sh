#!/bin/bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$ROOT"
export DEVELOPER_DIR="$(bash macOS/Tools/developer-dir.sh)"
out="$ROOT/output/interop72/watch"
name=Jarvis-Watch-Dev72
type=com.apple.CoreSimulator.SimDeviceType.Apple-Watch-Series-12-42mm
if [[ "${WATCH_SIZE:-42}" == 40 ]]; then
  name=Jarvis-Watch-Dev72-40mm
  type=com.apple.CoreSimulator.SimDeviceType.Apple-Watch-SE-3-40mm
  out="$out/40mm"
fi
mkdir -p "$out"
d="$(xcrun simctl list devices available -j | python3 -c 'import json,sys;print(next((d["udid"] for r,ds in json.load(sys.stdin)["devices"].items() if "watchOS" in r for d in ds if d["name"]==sys.argv[1]),""))' "$name")"
if [[ -z "$d" ]]; then
  d="$(xcrun simctl create "$name" "$type" com.apple.CoreSimulator.SimRuntime.watchOS-27-3)"
fi
if [[ "${STOP_WATCH:-0}" == 1 ]]; then
  trap 'xcrun simctl shutdown "$d"' EXIT
fi
echo "$d" > "$out/device.txt"
xcrun simctl bootstatus "$d" -b > "$out/boot.log"
if [[ "${SKIP_BUILD:-}" != 1 ]]; then
  SDK=watchsimulator CONFIGURATION=Debug bash watchOS/build.sh > "$out/build.log" 2>&1
fi
bundle="${DERIVED_DIR:-$ROOT/watchOS/.build/Derived}/Build/Products/Debug-watchsimulator/MemoraX Work.app"
app="$(plutil -extract CFBundleIdentifier raw "$bundle/Info.plist")"
xcrun simctl install "$d" "$bundle"
printf '%s\n' "$app" > "$out/bundle-id.txt"
for mode in ${MODES:-guide guide2 guide3 idle capturing locked todos offline settings denied}; do
  languages='(zh-Hans)'
  locale=zh_CN
  if [[ "$mode" == *-en ]]; then languages='(en)'; locale=en_US; fi
  xcrun simctl launch --terminate-running-process "$d" "$app" -AppleLanguages "$languages" -AppleLocale "$locale" --ui-preview-state "${mode%-en}"
  sleep 2
  xcrun simctl io "$d" screenshot "$out/$mode.png"
done
