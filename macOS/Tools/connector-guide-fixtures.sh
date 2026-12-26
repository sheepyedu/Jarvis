#!/bin/bash
# Generate only synthetic examples. Never attach the installed app or read the user's data.
set -euo pipefail
cd "$(dirname "$0")/.."
umask 077
DEVELOPER_DIR="$(bash Tools/developer-dir.sh)"
export DEVELOPER_DIR
dest="$PWD/.build/guide-audit/fixtures"
dir=$(mktemp -d "$TMPDIR/JarvisGuideFixtures.XXXXXXXX")
trap 'rm -rf "$dir"' EXIT
mkdir -p "$dir/src" "$dir/home" "$dir/tmp" "$dir/project/connectors" "$dir/out"
touch "$dir/project/connectors/CONNECTORS.md"
cp Jarvis/*.swift "$dir/src/"
sed '/@main struct JarvisDesktop/,/^}/d' Jarvis/JarvisApp.swift > "$dir/src/JarvisApp.swift"
# Expose private view fragments only to this temporary executable. The visible buttons,
# cards, wording, and inventory UI come directly from the product sources.
python3 - "$dir/src" <<'PY'
from pathlib import Path
import sys
folder=Path(sys.argv[1])
def replace(file, source, target, single=False):
    path=folder/file
    s=path.read_text()
    assert source in s and (not single or s.count(source)==1), (file,source[:90])
    path.write_text(s.replace(source,target))
replace("ConnectorViews.swift",', "wechat": "WeChat"','',True)
replace("ConnectorViews.swift",'EKEventStore.authorizationStatus(for: .event) == .fullAccess','false')
# Keep the live header, status, folder, sync controls and action strip. Omit the guide it
# would otherwise be embedded in and do not mount the production alert or refresh task.
path=folder/'ConnectorViews.swift'
s=path.read_text()
panel=s.index('struct ConnectorPanel: View')
start=s.index('    var body: some View {',panel)
guide=s.index('            HStack {\n                Picker("", selection: $agent)',start)
controls=s.index('            Divider()\n            HStack {\n                Button {\n                    let guide',guide)
end=s.index('        }.padding(24).frame(width: 720, height:',controls)
before=s.index('    private func chooseFile()',end)
sample=s[start:guide]+s[controls:end]+'''        }.padding(24).frame(width: 680).tint(app.accent)
    }

'''
path.write_text(s[:start]+sample+s[before:])
# AppKit never composites Liquid Glass in a hidden window. Keep each real
# button label/action but render it with the corresponding standard macOS border.
for f in ("ConnectorViews.swift", "WorkAccount.swift"):
    p=folder/f
    p.write_text(p.read_text().replace('.buttonStyle(.glassProminent)', '.buttonStyle(.borderedProminent)').replace('.buttonStyle(.glass)', '.buttonStyle(.bordered)'))
# Provide the "installed" visual state only. No helper or Python runtime is present.
replace("ConnectorViews.swift",'return ConnectorInfo.helperInstalled ? ["jarvis", id, "sync"] : nil',
        'return ["jarvis", id, "sync"]',True)
# No external probes. Nothing here applies to a packaged build.
replace("WorkAccount.swift",'.task { await refresh() }\n    }\n    private var status: String {',
        '.task { snapshot = WorkAccount(signedIn:false) }\n    }\n    private var status: String {',True)
replace("WorkAccount.swift",'if WorkBridge.resolve(agent.command) == nil { return app.t("未安装 CLI", "CLI not installed") }','',True)
with (folder/'ConnectorHub.swift').open('a') as f:
    f.write('''\nextension ConnectorHub {
    func installGuideItems(_ rows: [ConnectorInfo]) {
        precondition(rows.allSatisfy { $0.id != "wechat" })
        items = rows
    }
}\n''')
PY
xcrun swiftc -parse-as-library -D JARVIS_MEMORY_TEST -D JARVIS_GUIDE_FIXTURES \
    -whole-module-optimization -Onone -swift-version 5 -target "$(uname -m)-apple-macos26.0" \
    "$dir/src/"*.swift Tools/ConnectorGuideFixtures.swift -o "$dir/probe"
env -i HOME="$dir/home" CFFIXED_USER_HOME="$dir/home" TMPDIR="$dir/tmp/" \
    PATH=/usr/bin:/bin LANG=zh_CN.UTF-8 JARVIS_PROJECT_ROOT="$dir/project" JARVIS_SYNTHETIC_FIXTURE="$dir" \
    "$dir/probe"
xcrun swiftc Tools/CheckConnectorGuideFixtures.swift -o "$dir/check"
"$dir/check" "$dir/out" | tee "$PWD/.build/guide-audit/fixtures-verification.log"
mkdir -p "$dest"
cp -R "$dir/out/." "$dest/"
echo "Synthetic PNGs in $dest"
