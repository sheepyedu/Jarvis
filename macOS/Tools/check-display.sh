#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"/..
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
src="${1:-Jarvis}"
base="$PWD/Tools"
mkdir -p .build
dest=$(mktemp -d "$PWD/.build/display.XXXXXX")
trap 'rm -rf "$dest"' EXIT
cp "$src"/*.swift "$dest/"
cd "$dest"
sed -i '' '/@main struct JarvisDesktop/,/^}/d' JarvisApp.swift
/usr/bin/python3 - <<'PY'
from pathlib import Path
# No user account loading, bootstrapping, background sync, app activation, or model calls.
p=Path("JarvisApp.swift")
s=p.read_text()
p.write_text(s[:s.index("        .task { await GitHubIdentity.shared.bootstrap() }")]+s[s.index("\n    }\n}\n\nstruct ToolGlyph"):])
p=Path("ConnectorHub.swift")
p.write_text(p.read_text()+"""
extension ConnectorHub {
    func installBenchmark() {
        items = Array(ConnectorInfo.catalog.prefix(18))
        let now = Date()
        for i in items.indices { items[i].connected = true; items[i].lastSync = now }
        recent = items.map { ConnectorUpdate($0, at:now, "示例","Test") }
    }
}
""")
p=Path('AuroraView.swift')
s=p.read_text().replace('self.front = active','self.front = true')
s=s.replace('        gpu.draw(to:', '        drawable.addPresentedHandler { d in FrameMeter.shared.shown(d.presentedTime) }\n        gpu.draw(to:')
s=s.replace('        // Hold the filament','''        let sampleTime = CACurrentMediaTime()-FrameMeter.shared.start
        if sampleTime >= 3.5 && sampleTime < 6.2 {
            motion.aim(CGPoint(x:465+300*cos(sampleTime*3),y:355+203*sin(sampleTime*3)),pressure:1.2)
            interact()
        }
        // Hold the filament''')
p.write_text(s)
p=Path('UpdateCloud.swift')
s=p.read_text().replace('                    let stage = progress(now, editing)','                    let _ = FrameMeter.shared.badge(t)\n                    let stage = progress(now, editing)')
p.write_text(s)
p=Path('OrbitSurface.swift')
if p.exists():
    s=p.read_text().replace('let flight = UpdateFlight(', 'FrameMeter.shared.badge(motion.clock)\n        let flight = UpdateFlight(')
    p.write_text(s)
PY
xcrun swiftc -parse-as-library -O -swift-version 5 -target arm64-apple-macos26.0 -j 5 *.swift "$base/DisplayChecks.swift" -o bench
if [[ -n "${BENCH_OUTPUT:-}" ]]; then
    cp bench "$BENCH_OUTPUT"
else
    ./bench
fi
