#!/bin/bash
# All fixtures are hidden, use a temporary HOME, and load packaged documents and images only.
# --component checks the exact Guide view with minimal stores during editing.
# --online additionally makes public HTTPS requests, without cookies or credentials.
set -euo pipefail
cd "$(dirname "$0")/.."
umask 077
DEVELOPER_DIR="$(bash Tools/developer-dir.sh)"
export DEVELOPER_DIR
component=0
online=0
for arg in "$@"; do
    case "$arg" in
        --component) component=1 ;;
        --online) online=1 ;;
        *) echo "Unknown argument $arg"; exit 64 ;;
    esac
done
out="$PWD/.build/guide-audit/preview"
mkdir -p "$out"
dir=$(mktemp -d "$TMPDIR/JarvisGuideWalkthrough.XXXXXXXX")
trap 'rm -rf "$dir"' EXIT
app="$dir/GuideChecks.app/Contents"
mkdir -p "$dir/src" "$dir/home" "$dir/tmp" "$dir/project" "$app/MacOS" "$app/Resources"
cp -R Resources/GuideImages Resources/Guides Resources/SourceGuides "$app/Resources/"
# Validate the real hand-off in addition to the two explicit audience fixtures.
python3 - <<'PY'
from pathlib import Path
import re
views=Path("Jarvis/ConnectorViews.swift").read_text()
assert re.search(r'ConnectorGuide\(\s*text:\s*guide,\s*raw:\s*raw,\s*source:\s*agent\s*\?\s*nil\s*:\s*id\s*\)',views), "Agent audience must not receive the connector ID"
assert 'agent ? "agent.md" : "human.md"' in views
keys=re.findall(r'\badd\(\s*"([^"]+)"\s*,\s*(\d+)\s*,',Path("Jarvis/ConnectorWalkthrough.swift").read_text())
assert len(keys)==len(set(keys)), "A later figure overwrites an earlier registration"
PY
if [[ $component = 1 ]];then
    # The guide and image viewer share the desktop controls and panel host.
    cp Jarvis/ConnectorWalkthrough.swift \
        Jarvis/Desk{ActionStyle,BarControls,Cursor,Icons,Measurement,Menu,Palette,Panel,ScrollView,Tooltip,Typography}.swift "$dir/src/"
    {
        echo 'import SwiftUI'
        sed -n '/^enum DeskInsets {/,/^}/p' Jarvis/JarvisApp.swift
        sed -n '/^private struct GuideCommand:/,/^struct ConnectorIMAP:/p' Jarvis/ConnectorViews.swift | sed '/^struct ConnectorIMAP:/d'
    } >"$dir/src/Guide.swift"
    cat >"$dir/src/TestStore.swift" <<'SWIFT'
import SwiftUI
@MainActor final class JarvisStore: ObservableObject {
    init(dataFolder:URL) {}
    @Published var english=false
    var locale:Locale {Locale(identifier:english ? "en":"zh-Hans")}
    var accent:Color {.blue}
    func t(_ cn:String, _ en:String)->String {english ? en:cn}
}
enum JarvisLanguage {static func text(_ cn:String,_ en:String) -> String {cn}}
SWIFT
    python3 - >>"$dir/src/TestStore.swift" <<'PYTHON'
from pathlib import Path
import json
ids = sorted(p.name for p in Path("Resources/SourceGuides").iterdir() if p.is_dir())
print("enum ExtraSource { static let ids = Set(" + json.dumps(ids) + ") }")
PYTHON
else
    cp Jarvis/*.swift "$dir/src/"
    sed '/@main struct JarvisDesktop/,/^}/d' Jarvis/JarvisApp.swift >"$dir/src/JarvisApp.swift"
fi
cp Tools/ConnectorWalkthroughChecks.swift "$dir/src/"
xcrun swiftc -parse-as-library -D JARVIS_MEMORY_TEST -whole-module-optimization -Onone \
    -swift-version 5 -target "$(uname -m)-apple-macos26.0" "$dir/src/"*.swift -o "$app/MacOS/GuideChecks"
env -i HOME="$dir/home" CFFIXED_USER_HOME="$dir/home" TMPDIR="$dir/tmp/" \
    PATH=/usr/bin:/bin LANG=zh_CN.UTF-8 JARVIS_PROJECT_ROOT="$dir/project" \
    JARVIS_SYNTHETIC_FIXTURE="$dir" "$app/MacOS/GuideChecks" "$out" | tee "$out/render.log"
if [[ $online = 1 ]];then
    python3 - "$out" <<'PY'
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
import subprocess,sys
root=Path(sys.argv[1])
urls=sorted(set(s.split('\t')[1] for s in (root/'links.tsv').read_text().splitlines() if '\thttps://' in s))
def check(url):
    args=['/usr/bin/curl','-q','-sL','--proto','=https','--proto-redir','=https','--max-redirs','8','--connect-timeout','8',
          '--max-time','20','-o','/dev/null','-w','%{response_code}',url]
    response=subprocess.run(args,capture_output=True,text=True,env={'PATH':'/usr/bin:/bin'})
    code=int(response.stdout.strip() or '0')
    result='reachable' if response.returncode==0 and 200<=code<300 else 'login-or-restricted' if code in (401,403,429) else 'review'
    return str(code)+'\t'+result+'\t'+url
with ThreadPoolExecutor(max_workers=5) as pool:
    results=list(pool.map(check,urls))
(root/'public-links.tsv').write_text('\n'.join(results)+'\n')
print('\n'.join(results))
if any('\treview\t' in r for r in results): raise SystemExit(1)
PY
fi
echo "Preview: $out"
