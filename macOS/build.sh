#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
DEVELOPER_DIR="$(bash Tools/developer-dir.sh)"
export DEVELOPER_DIR
# To test a registered client set JARVIS_SIGNING_XCCONFIG to an absolute,
# untracked .xcconfig with DEVELOPMENT_TEAM, CODE_SIGN_IDENTITY,
# PROVISIONING_PROFILE_SPECIFIER, JARVIS_FINANCE_CLIENT_ID and JARVIS_FINANCE_CALLBACK_PATH.
options=(-quiet)
trial=0
if [[ "${CONFIGURATION:-Debug}" == Debug && -z "${JARVIS_SIGNING_XCCONFIG:-}" ]]; then
  trial="${JARVIS_FINANCE_WORK_TEST:-1}"
  if [[ "$trial" == 0 ]]; then
    options+=(JARVIS_FINANCE_CLIENT_ID= JARVIS_FINANCE_CALLBACK_PATH=)
  fi
elif [[ "${JARVIS_FINANCE_WORK_TEST:-0}" == 1 ]]; then
  echo 'The temporary Work client is restricted to ad hoc Debug builds' >&2
  exit 1
fi
if [[ -n "${JARVIS_SIGNING_XCCONFIG:-}" ]]; then
  if [[ "$JARVIS_SIGNING_XCCONFIG" != /* || ! -f "$JARVIS_SIGNING_XCCONFIG" ]]; then
    echo 'JARVIS_SIGNING_XCCONFIG must name an existing absolute file' >&2
    exit 1
  fi
  mkdir -p .build
  signed_entitlements=.build/JarvisSigned.entitlements
  /usr/bin/plutil -insert keychain-access-groups -json '["$(AppIdentifierPrefix)$(PRODUCT_BUNDLE_IDENTIFIER)"]' \
    -o "$signed_entitlements" Jarvis.entitlements
  options+=(-xcconfig "$JARVIS_SIGNING_XCCONFIG" CODE_SIGN_STYLE=Manual
           CODE_SIGN_INJECT_BASE_ENTITLEMENTS=YES "CODE_SIGN_ENTITLEMENTS=$signed_entitlements")
fi
ZSTD_LIBRARY="${ZSTD_LIBRARY:-${JARVIS_ZSTD_LIBRARY:-}}"
if [[ -z "$ZSTD_LIBRARY" ]]; then
  ZSTD_LIBRARY=/opt/homebrew/opt/zstd/lib/libzstd.a
  [[ -f "$ZSTD_LIBRARY" ]] || ZSTD_LIBRARY=/usr/local/opt/zstd/lib/libzstd.a
fi
if [[ "$ZSTD_LIBRARY" != /* || ! -f "$ZSTD_LIBRARY" ]]; then
  echo 'Install zstd (brew install zstd) or set ZSTD_LIBRARY or JARVIS_ZSTD_LIBRARY to the absolute path to libzstd.a' >&2
  exit 1
fi
options+=("JARVIS_ZSTD_LIBRARY=$ZSTD_LIBRARY")
(cd ../connectors && .venv/bin/python -B -m jarvis_connectors.jarvis.pack ../macOS/.build/Connector)
/usr/bin/python3 Tools/project.py
/usr/bin/xcodebuild -project Jarvis.xcodeproj -scheme Jarvis -configuration "${CONFIGURATION:-Debug}" -destination "platform=macOS,arch=$(uname -m)" -derivedDataPath "$PWD/.build/Derived" "${options[@]}" build
app="$PWD/.build/Derived/Build/Products/${CONFIGURATION:-Debug}/MemoraX Work.app"
/usr/bin/codesign --verify --strict "$app"
for key in CFBundleDisplayName CFBundleName CFBundleExecutable; do
  if [[ "$(/usr/bin/plutil -extract "$key" raw "$app/Contents/Info.plist")" != "MemoraX Work" ]]; then
    echo "Unexpected $key in $app" >&2
    exit 1
  fi
done
icon="$(/usr/bin/plutil -extract CFBundleIconFile raw "$app/Contents/Info.plist")"
/usr/bin/cmp Resources/MemoraXWork.icns "$app/Contents/Resources/$icon"
if [[ "$trial" == 1 ]]; then
  signature="$(/usr/bin/codesign -dv "$app" 2>&1)"
  if ! grep -Fxq 'Signature=adhoc' <<< "$signature"; then
    echo 'The temporary Work client requires an ad hoc signature' >&2
    exit 1
  fi
fi
if [[ -n "${JARVIS_SIGNING_XCCONFIG:-}" ]]; then
  /usr/bin/python3 - "$app" <<'PY'
import plistlib, re, subprocess, sys
from pathlib import Path

app = Path(sys.argv[1])
info = plistlib.loads((app / 'Contents/Info.plist').read_bytes())
signature = subprocess.run(['/usr/bin/codesign', '-dv', '--entitlements', '-', '--xml', str(app)],
                           capture_output=True, check=True)
team = re.search(rb'^TeamIdentifier=([A-Z0-9]{10})$', signature.stderr, re.MULTILINE)
if not team or not signature.stdout:
    sys.exit('Signed MemoraX Work requires a team signature and entitlements')
team = team[1].decode()
entitlements = plistlib.loads(signature.stdout)
bundle = 'local.jarvis.desktop'
group = team + '.' + bundle
if (info.get('CFBundleIdentifier') != bundle
        or entitlements.get('com.apple.developer.team-identifier') != team
        or entitlements.get('com.apple.application-identifier') != group
        or entitlements.get('keychain-access-groups') != [group]):
    sys.exit('Unexpected MemoraX Work application identity or Keychain entitlement')
client = info.get('FinanceClientID', '')
path = info.get('FinanceCallbackPath', '')
if (not re.fullmatch(r'[a-zA-Z0-9_-]{1,128}', client) or client == 'memorax-work-macos'
        or not re.fullmatch(r'/[a-zA-Z0-9_/-]{1,200}', path) or '//' in path):
    sys.exit('Provide the registered MemoraX Work Finance client ID and callback path')
PY
fi
# SwiftUI's overlay alone can fail during player metadata initialization in Release.
linked="$(xcrun otool -L "$app/Contents/MacOS/MemoraX Work")"
if ! grep -Fq '/AVKit.framework/' <<< "$linked"; then
  echo 'Missing native AVKit dependency in MemoraX Work' >&2
  exit 1
fi
test -d "$app/Contents/Resources/Guides"
diff -qr Resources/DemoLibrary "$app/Contents/Resources/DemoLibrary"
if [[ "${CONFIGURATION:-Debug}" = Release ]]; then
  /usr/bin/python3 ../connectors/tools/check_distribution.py "$app"
  /usr/bin/python3 ../connectors/tools/check_runtime_dependencies.py "$app"
fi
echo "$app"
