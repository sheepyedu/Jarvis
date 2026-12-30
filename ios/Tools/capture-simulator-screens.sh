#!/bin/bash
# Capture each scene from a clean process on the selected iPhone. No simulator resets.
set -euo pipefail
cd "$(dirname "$0")/.."
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
export JARVIS_IOS_DERIVED="${JARVIS_IOS_DERIVED:-$HOME/Library/Developer/Xcode/DerivedData/JarvisMobile-local}"
out="$(cd .. && pwd)/output/ios-visual-audit"
mkdir -p "$out"
bash build.sh
app="$JARVIS_IOS_DERIVED/Build/Products/Debug-iphonesimulator/JarvisMobile.app"
id=local.jarvis.mobile
device="$(xcrun simctl list devices available -j | python3 -c '
import json, os, sys
requested = os.environ.get("JARVIS_SIMULATOR", "iPhone 18 Pro")
devices = [d for runtime, rows in json.load(sys.stdin)["devices"].items() if ".iOS-" in runtime
           for d in rows if requested in (d["name"], d["udid"]) and d["isAvailable"]]
if not devices:
    sys.exit("Missing simulator: " + requested)
print(sorted(devices,key=lambda d:d["state"]!="Booted")[0]["udid"])')"
xcrun simctl bootstatus "$device" -b
xcrun simctl install "$device" "$app"
echo "Installed $id on $device"
cleanup() { xcrun simctl terminate "$device" "$id" >/dev/null 2>&1 || true; }
trap cleanup EXIT
manifest="$out/captures.tsv"
printf 'file\troute\tappearance\tlocale\tpid\tudid\n' > "$manifest"
capture() {
    local route=$1 scheme=$2 locale=$3 pid file
    file="${route}-${scheme}-${locale}.png"
    pid="$(xcrun simctl launch --terminate-running-process "$device" "$id" --demo --ui-route "$route" --color-scheme "$scheme" --locale "$locale" | awk '/local.jarvis.mobile:/{print $NF}')"
    [[ "$pid" =~ ^[0-9]+$ ]] || { echo "Launch failed: $file"; exit 1; }
    if [[ "$route" == "onboarding-welcome" ]]; then sleep 1.5; fi
    sleep "${JARVIS_CAPTURE_DELAY:-1.85}"
    # Check the exact process before and after IO, even if SpringBoard relaunches a crashed app.
    kill -0 "$pid"
    xcrun simctl io "$device" screenshot --type=png "$out/$file" >/dev/null
    test -s "$out/$file"
    kill -0 "$pid"
    printf '%s\t%s\t%s\t%s\t%s\t%s\n' "$file" "$route" "$scheme" "$locale" "$pid" "$device" >> "$manifest"
    xcrun simctl terminate "$device" "$id"
}
routes=(onboarding-welcome onboarding-pair onboarding-ready tour-home home-aurora home-chat
        home-voice-listening home-voice-high-latency home-todos home-review home-dream
        tour-review tour-memory tour-settings memory-overview memory-people
        settings guides weak-network-banner sync-conflict outbox-held diagnostics connection)
for scheme in light dark; do
    for route in "${routes[@]}"; do capture "$route" "$scheme" zh; done
done
for route in home-aurora home-chat home-todos home-voice-high-latency tour-memory tour-settings memory-overview guides; do
    capture "$route" dark en
done
xcrun swift Tools/VerifyScreens.swift "$out"
echo "Verified screenshots and manifest in $out"
