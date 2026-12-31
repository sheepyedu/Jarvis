#!/bin/bash
# Opt-in OS integration test. This target and its synthetic data are outside MemoraX Work.app.
set -euo pipefail
cd "$(dirname "$0")"/..
umask 077
DEVELOPER_DIR="$(bash Tools/developer-dir.sh)"
export DEVELOPER_DIR
# A system temporary bundle may be invisible to Launch Services and usernoted.
root=$(mktemp -d "$PWD/Tools/jarvis-alert.XXXXXXXX")
bundle="$root/NotificationCheck.app"
cleanup() {
    /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -u "$bundle" >/dev/null 2>&1 || true
    rm -rf "$root"
}
trap cleanup EXIT
mkdir -p "$bundle/Contents/MacOS" "$root/src" "$root/profile"
cp Jarvis/*.swift "$root/src/"
sed '/@main struct JarvisDesktop/,/^}/d' Jarvis/JarvisApp.swift > "$root/src/JarvisApp.swift"
cat > "$bundle/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleName</key><string>Jarvis Notification QA</string>
<key>CFBundleIdentifier</key><string>local.jarvis.tests.notification-delivery</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleExecutable</key><string>NotificationCheck</string>
<key>CFBundleVersion</key><string>1</string>
<key>LSUIElement</key><true/>
</dict></plist>
PLIST
bin="$bundle/Contents/MacOS/NotificationCheck"
xcrun swiftc -parse-as-library -D JARVIS_MEMORY_TEST -D JARVIS_ASSISTANT_FIXTURE -whole-module-optimization -Onone \
    -swift-version 5 -target "$(uname -m)-apple-macos26.0" "$root/src/"*.swift Tools/NotificationDeliveryChecks.swift -o "$bin"
codesign --force -s - "$bundle"
if [[ -n "${JARVIS_TEST_COPY:-}" ]]; then cp "$bin" "$JARVIS_TEST_COPY/"; fi
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$bundle"
sleep 1
HOME="$root/profile" CFFIXED_USER_HOME="$root/profile" "$bin" "$@"
