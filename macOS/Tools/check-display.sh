#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"/..
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
src="${1:-Oddot}"
base="$PWD/Tools"
dest=$(mktemp -d "${TMPDIR:-/tmp}/oddot-display.XXXXXXXX")
trap 'rm -rf "$dest"' EXIT
mkdir -p "$dest/home"
export HOME="$dest/home" CFFIXED_USER_HOME="$dest/home"
cp "$src"/*.swift "$dest/"
cd "$dest"
sed -i '' '/@main struct OddotDesktop/,/^}/d' OddotApp.swift
/usr/bin/python3 - <<'PY'
from pathlib import Path
# No user account loading, bootstrapping, background sync, app activation, or model calls.
p=Path("OddotApp.swift")
s=p.read_text()
start=s.index("        #if !ODDOT_SANDBOX\n        .task { await GitHubIdentity.shared.bootstrap() }")
p.write_text(s[:start]+s[s.index("\n    }\n}", start):])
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
def replace_once(file, marker, replacement):
    path = Path(file)
    text = path.read_text()
    if text.count(marker) != 1:
        raise SystemExit(f"Expected one benchmark hook in {file}: {marker}")
    path.write_text(text.replace(marker, replacement))

replace_once('AuroraView.swift', 'self.front = active', 'self.front = true')
replace_once('AuroraView.swift', '        gpu.draw(to:',
             '        drawable.addPresentedHandler { d in FrameMeter.shared.shown(d.presentedTime) }\n        gpu.draw(to:')
replace_once('OrbitSurface.swift', '        let flight = UpdateFlight(',
             '        FrameMeter.shared.badge(motion.clock)\n        let flight = UpdateFlight(')
PY
xcrun swiftc -parse-as-library -O -swift-version 5 -target arm64-apple-macos26.0 -j 5 *.swift "$base/DisplayChecks.swift" -o bench
if [[ -n "${BENCH_OUTPUT:-}" ]]; then
    cp bench "$BENCH_OUTPUT"
else
    ./bench
fi
