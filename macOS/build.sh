#!/bin/bash
set -euo pipefail
unset PYTHONPATH PYTHONHOME
cd "$(dirname "$0")"
DEVELOPER_DIR="$(bash Tools/developer-dir.sh)"
export DEVELOPER_DIR
(cd ../connectors && .venv/bin/python -B -m jarvis_connectors.jarvis.pack ../macOS/.build/Connector)
/usr/bin/python3 Tools/project.py
/usr/bin/xcodebuild -project Jarvis.xcodeproj -scheme Jarvis -configuration "${CONFIGURATION:-Debug}" -destination "platform=macOS,arch=$(uname -m)" -derivedDataPath "$PWD/.build/Derived" -quiet build
app="$PWD/.build/Derived/Build/Products/${CONFIGURATION:-Debug}/Jarvis.app"
/usr/bin/codesign --verify --strict "$app"
# SwiftUI's overlay alone can fail during player metadata initialization in Release.
linked="$(xcrun otool -L "$app/Contents/MacOS/Jarvis")"
if ! grep -Fq '/AVKit.framework/' <<< "$linked"; then
  echo 'Missing native AVKit dependency in Jarvis' >&2
  exit 1
fi
test -d "$app/Contents/Resources/Guides"
if [[ "${CONFIGURATION:-Debug}" = Release ]]; then
  /usr/bin/python3 ../connectors/tools/check_distribution.py "$app"
  /usr/bin/python3 ../connectors/tools/check_runtime_dependencies.py "$app"
fi
echo "$app"
