#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
export ODDOT_IOS_DERIVED="${ODDOT_IOS_DERIVED:-$HOME/Library/Developer/Xcode/DerivedData/OddotMobile-local}"
python3 Tools/project.py
xcodebuild -quiet -project OddotMobile.xcodeproj -scheme OddotMobile \
  -sdk iphonesimulator -destination 'generic/platform=iOS Simulator' \
  -configuration Debug -derivedDataPath "$ODDOT_IOS_DERIVED" build
app="$ODDOT_IOS_DERIVED/Build/Products/Debug-iphonesimulator/OddotMobile.app"
service="$app/PlugIns/OddotNotificationService.appex"
test -x "$app/OddotMobile"
test -x "$service/OddotNotificationService"
test "$(plutil -extract NSExtension.NSExtensionPointIdentifier raw "$service/Info.plist")" = com.apple.usernotifications.service
printf 'Built app: %s\nEmbedded service: %s\n' "$app" "$service"
