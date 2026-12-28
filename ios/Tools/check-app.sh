#!/bin/bash
# Exercise actual app, extension and Core code without a signing profile or an external Mac.
set -euo pipefail
cd "$(dirname "$0")/.."
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
export ODDOT_IOS_DERIVED="${ODDOT_IOS_DERIVED:-$HOME/Library/Developer/Xcode/DerivedData/OddotMobile-local}"
device="${ODDOT_SIMULATOR:-iPhone 18 Pro}"
bash build.sh
products="$ODDOT_IOS_DERIVED/Build/Products/Debug-iphonesimulator"
xcrun --sdk iphonesimulator swiftc -swift-version 5 -parse-as-library -target "$(uname -m)-apple-ios18.0-simulator" \
  -sdk "$(xcrun --sdk iphonesimulator --show-sdk-path)" -I "$products" -L "$products" -lOddotMobileCore \
  OddotMobile/{DemoDesk,MobileAppStore,PushDelivery,VoiceController,FirstUseTourOverlay}.swift \
  OddotMobile/Visuals/{MobileTheme,MobileBriefingArt}.swift OddotNotificationService/NotificationService.swift \
  Tools/AppChecks.swift -o "$products/OddotAppChecks"
xcrun simctl bootstatus "$device" -b
runner="$products/OddotAppChecks"
# A simulator process cannot always open a standalone binary in a protected desktop
# folder. Stage only the synthetic checks on the selected simulator when requested.
if [[ "${ODDOT_STAGE_CHECKS:-0}" == 1 ]]; then
    bundle="local.oddot.mobile.appchecks.$(uuidgen)"
    fixture="$products/OddotAppChecks.app"
    mkdir -p "$fixture"
    cp "$runner" "$fixture/"
    cp "$products/OddotMobile.app/Info.plist" "$fixture/"
    for key in CFBundleExecutable CFBundleName CFBundleDisplayName; do
        plutil -replace "$key" -string OddotAppChecks "$fixture/Info.plist"
    done
    plutil -replace CFBundleIdentifier -string "$bundle" "$fixture/Info.plist"
    plutil -remove CFBundleURLTypes "$fixture/Info.plist"
    xcrun simctl install "$device" "$fixture"
    trap 'xcrun simctl uninstall "$device" "$bundle" >/dev/null 2>&1 || true' EXIT
    runner="$(xcrun simctl get_app_container "$device" "$bundle" app)/OddotAppChecks"
fi
xcrun simctl spawn "$device" "$runner"
