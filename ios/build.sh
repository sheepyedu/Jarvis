#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
export JARVIS_IOS_DERIVED="${JARVIS_IOS_DERIVED:-$HOME/Library/Developer/Xcode/DerivedData/JarvisMobile-local}"
python3 Tools/project.py
xcodebuild -quiet -project JarvisMobile.xcodeproj -scheme JarvisMobile \
  -sdk iphonesimulator -destination 'generic/platform=iOS Simulator' \
  -configuration Debug -derivedDataPath "$JARVIS_IOS_DERIVED" build
app="$JARVIS_IOS_DERIVED/Build/Products/Debug-iphonesimulator/JarvisMobile.app"
service="$app/PlugIns/JarvisNotificationService.appex"
test -x "$app/JarvisMobile"
test -x "$service/JarvisNotificationService"
test "$(plutil -extract NSExtension.NSExtensionPointIdentifier raw "$service/Info.plist")" = com.apple.usernotifications.service
printf 'Built app: %s\nEmbedded service: %s\n' "$app" "$service"
