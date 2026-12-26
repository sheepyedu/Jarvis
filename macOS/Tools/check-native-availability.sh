#!/bin/bash
# Read-only scan of running client windows. No text, titles or session IDs in output.
# With --inspect, Electron may temporarily expose a dormant web tree during the scan.
set -euo pipefail
cd "$(dirname "$0")"/..
DEVELOPER_DIR="$(bash Tools/developer-dir.sh)"
export DEVELOPER_DIR
umask 077
mkdir -p .build
d=$(mktemp -d "$PWD/.build/AXAvailability.XXXXXXXX")
trap 'rm -rf "$d"' EXIT
python3 - "$d" <<'PY'
from pathlib import Path
import sys
s=Path("Jarvis/NativeDestinations.swift").read_text()
code=s[s.index("    static func verified("):s.index("struct NativeTargetPicker:")]
digest=Path("Jarvis/WorkChain.swift").read_text()
code+="\nenum WorkLaunch {\n"+digest[digest.index("    static func digest("):digest.index("    func page(")]+"}\n"
provider=Path("Jarvis/WorkBridge.swift").read_text().split("/// Passed to a single provider process")[0]
Path(sys.argv[1],"Availability.swift").write_text(provider+"""
import ApplicationServices
import CryptoKit
enum WorkIssue:Error {case authorization,notInstalled,failed,noAnswer}
@MainActor enum NativeDestinations {
""" + code + """
@main @MainActor enum CapabilityCheck {
    static func flag(_ app: NSRunningApplication) -> Bool? {
        DesktopRoute.attribute(AXUIElementCreateApplication(app.processIdentifier),"AXManualAccessibility") as? Bool
    }
    static func probe(_ provider:WorkAgent) async {
        let routes=CommandLine.arguments.contains("--inspect") ? await DesktopRoute.inspect(provider):DesktopRoute.scan(provider)
        print(provider.rawValue,"routes",routes.count,"confirmed",routes.filter{(try? $0.composer()) != nil}.count)
    }
    static func main() async {
        guard AXIsProcessTrusted() else {print("Accessibility permission unavailable");exit(1)}
        for provider in WorkAgent.allCases {
            let processes=NSRunningApplication.runningApplications(withBundleIdentifier:provider.applicationIdentifier)
            let initial=processes.map(flag)
            print(provider.rawValue,"running",processes.count)
            await probe(provider)
            try? await Task.sleep(for:.milliseconds(450))
            guard initial==processes.map(flag) else {print("Manual accessibility changed");exit(1)}
            print("PASS temporary visibility restored")
        }
    }
}
""")
PY
xcrun swiftc -parse-as-library -swift-version 5 "$d/Availability.swift" -o "$d/check"
"$d/check" "$@"
