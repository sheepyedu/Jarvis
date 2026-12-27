#!/bin/bash
set -euo pipefail
umask 077
cd "$(dirname "$0")"
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
export LAB_NODE="$(command -v node)"
node -e 'if (parseInt(process.versions.node)<20) throw Error("Node.js 20+ required")'
mkdir -p ../output/mobile-e2e
python3 stage.py
swift build -j 4
result=0
python3 invoke.py "$(swift build --show-bin-path)/MobileE2E" || result=$?
python3 report.py
exit "$result"
