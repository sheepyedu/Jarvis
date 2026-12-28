#!/bin/bash
# No access to an actual WeCom account. Use disposable home + CLI and the real reader.
set -euo pipefail
umask 077
cd "$(dirname "$0")"/..
export DEVELOPER_DIR
DEVELOPER_DIR="$(bash Tools/developer-dir.sh)"
src="${ODDOT_WECOM_TEST_SOURCE:-Oddot}"
dir=$(mktemp -d "${TMPDIR:-/tmp}/OddotWeComTests.XXXXXXXX")
trap 'rm -rf -- "$dir"' EXIT
mkdir -p "$dir"/{swift,home,connectors,data}
touch "$dir/connectors/CONNECTORS.md"
cp "$src"/*.swift "$dir/swift/"
sed '/@main struct OddotDesktop/,/^}/d' "$src/OddotApp.swift" > "$dir/swift/OddotApp.swift"
host="$dir/WeComTests.app/Contents"
res="$host/Resources"
mkdir -p "$res/Connector/modules" "$res/OddotID" "$res/Connector/wecom" "$host/MacOS"
cat > "$host/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict><key>CFBundleExecutable</key><string>WeComTests</string>
<key>CFBundleIdentifier</key><string>local.oddot.tests.wecom</string><key>CFBundlePackageType</key><string>APPL</string></dict></plist>
PLIST
cp Resources/OddotID/connector_sources.py "$res/OddotID"
cp -R ../connectors/oddot_connectors "$res/Connector/modules/"
mkdir -p "$res/Connector/python/bin"
ln -s "$(command -v python3)" "$res/Connector/python/bin/python3.12"
cat > "$res/Connector/wecom/wecom-cli" <<'FAKE'
#!/bin/sh
case "$1 $2" in
  "auth show")
    test -s "$WECOM_CLI_CONFIG_DIR/credentials.enc" || { echo 'Status: unauthorized'; exit; }
    printf "Status: authorized\nBot ID: fixture-only\n";;
  "todo list")
    printf '%s\n' '{"items":[{"todo_id":"A","title":"Fixture","description":"fixture detail","update_time":"2026-12-24T14:00:00+00:00"}]}';;
  *) printf '%s\n' '{"error":{"type":"Permission"}}';exit 1;;
esac
FAKE
chmod 700 "$res/Connector/wecom/wecom-cli"
xcrun swiftc -parse-as-library -D ODDOT_MEMORY_TEST -D ODDOT_ASSISTANT_FIXTURE \
    -whole-module-optimization -Onone -swift-version 5 -target "$(uname -m)-apple-macos26.0" \
    "$dir"/swift/*.swift Tools/WeComChecks.swift -o "$host/MacOS/WeComTests"
env HOME="$dir/home" CFFIXED_USER_HOME="$dir/home" ODDOT_PROJECT_ROOT="$dir" WECOM_TEST_ROOT="$dir/data" "$host/MacOS/WeComTests"
