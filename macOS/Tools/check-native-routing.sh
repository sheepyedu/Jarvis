#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"/..
DEVELOPER_DIR="$(bash Tools/developer-dir.sh)"
export DEVELOPER_DIR
umask 077
mkdir -p .build
d=$(mktemp -d "$PWD/.build/AXRoute.XXXXXXXX")
child=""
finish() {
    if [[ -n "$child" ]]; then
        kill -TERM "$child" 2>/dev/null || true
        wait "$child" 2>/dev/null || true
    fi
    rm -rf "$d"
}
trap finish EXIT
app="$d/PrivateFixture.app/Contents"
mkdir -p "$app/MacOS"
cat >"$app/Info.plist" <<'PLIST'
<plist version="1.0"><dict><key>CFBundleIdentifier</key><string>local.jarvis.tests.receiver</string><key>CFBundleName</key><string>Jarvis AX Test</string><key>CFBundlePackageType</key><string>APPL</string><key>LSUIElement</key><true/><key>CFBundleExecutable</key><string>TestReceiver</string></dict></plist>
PLIST
# Compile the production AX implementation with only an isolated bundle identifier.
python3 - "$d" <<'PY'
from pathlib import Path
import sys
s=Path("Jarvis/NativeDestinations.swift").read_text()
code=s[s.index("    static func verified("):s.index("struct NativeTargetPicker:")]
digest=Path("Jarvis/WorkChain.swift").read_text()
code+="\nenum WorkLaunch {\n"+digest[digest.index("    static func digest("):digest.index("    func page(")]+"}\n"
question=Path("Jarvis/AgentQuestions.swift").read_text()
form=Path("Jarvis/DesktopObservation.swift").read_text()
code+=question[question.index("struct AgentQuestion:"):question.index("@MainActor final class AgentQuestions")]
code+=form[form.index("@MainActor struct DesktopQuestionForm"):]
Path(sys.argv[1],"Route.swift").write_text("""import AppKit
import ApplicationServices
import CryptoKit
enum WorkIssue:Error {case authorization,notInstalled,failed,noAnswer}
enum WorkAgent:String {case test,codex,claude,antigravity
    var applicationIdentifier:String {"local.jarvis.tests.receiver"}
    var title:String {"Test"}
}
@MainActor enum NativeDestinations {
""" + code)
PY
xcrun swiftc -parse-as-library -swift-version 5 -D RECEIVER Tools/NativeRouteChecks.swift -o "$app/MacOS/TestReceiver"
codesign --force -s - "$d/PrivateFixture.app"
xcrun swiftc -parse-as-library -swift-version 5 "$d/Route.swift" Tools/NativeRouteChecks.swift -o "$d/audit"
"$app/MacOS/TestReceiver" "$d" &
child=$!
"$d/audit" "$child" "$d"
