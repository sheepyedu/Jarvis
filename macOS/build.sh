#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
(cd ../connectors && .venv/bin/python -B -m jarvis_connectors.jarvis.pack ../macOS/.build/Connector)
/usr/bin/python3 Tools/project.py
/usr/bin/xcodebuild -project Jarvis.xcodeproj -scheme Jarvis -configuration "${CONFIGURATION:-Debug}" -destination "platform=macOS,arch=$(uname -m)" -derivedDataPath "$PWD/.build/Derived" -quiet build
app="$PWD/.build/Derived/Build/Products/${CONFIGURATION:-Debug}/Jarvis.app"
/usr/bin/codesign --verify --strict "$app"
test -d "$app/Contents/Resources/Guides"
if [[ "${CONFIGURATION:-Debug}" = Release ]]; then
  /usr/bin/python3 ../connectors/tools/check_distribution.py "$app"
  /usr/bin/python3 ../connectors/tools/check_runtime_dependencies.py "$app"
fi
echo "$app"
