#!/bin/bash
# Opt in by piping one private JSON object with relay and token. Never put
# credentials in argv, environment variables, the build, or the report.
set +x
set -euo pipefail
umask 077
[[ $# == 0 && ! -t 0 ]] || { echo 'Provide private provisioning JSON via stdin.' >&2; exit 64; }
cd "$(dirname "$0")"/..
out="${JARVIS_RELAY_REPORT_DIR:-$PWD/../output/relay-public}"
mkdir -p "$out"
tmp=$(mktemp -d /private/tmp/JarvisRelayPublic.XXXXXXXX)
trap 'rm -rf -- "$tmp"' EXIT
trap 'exit 130' HUP INT TERM
mkdir "$tmp/home" "$tmp/run" "$tmp/src" "$tmp/core"
export DEVELOPER_DIR="$(bash Tools/developer-dir.sh </dev/null)"
{
  cp Jarvis/*.swift Tools/RelayPublicChecks.swift "$tmp/src/"
  sed '/@main struct JarvisDesktop/,/^}/d' Jarvis/JarvisApp.swift > "$tmp/src/JarvisApp.swift"
  cp ../ios/Packages/JarvisMobileCore/Sources/JarvisMobileCore/*.swift "$tmp/core/"
  target="$(uname -m)-apple-macos26.0"
  (cd "$tmp" && shasum -a 256 core/*.swift src/*.swift) > "$tmp/sources.sha256"
  xcrun swiftc -parse-as-library -whole-module-optimization -Onone -swift-version 6 \
    -target "$target" -module-name JarvisMobileCore -emit-library -static \
    -emit-module -emit-module-path "$tmp/JarvisMobileCore.swiftmodule" "$tmp/core/"*.swift -o "$tmp/libJarvisMobileCore.a"
  xcrun swiftc -parse-as-library -whole-module-optimization -num-threads 4 -Onone -swift-version 5 \
    -target "$target" "$tmp/src/"*.swift -I "$tmp" -L "$tmp" -lJarvisMobileCore -o "$tmp/check"
} </dev/null
# Keep the production pairing store (which persists its config) in a private,
# disposable HOME outside the checkout. Only fd 3 carries typed measurements.
stamp="$(date -u +%Y%m%dT%H%M%SZ)-$$"
cp "$tmp/sources.sha256" "$out/$stamp.sha256"
ulimit -c 0
env -i HOME="$tmp/home" CFFIXED_USER_HOME="$tmp/home" TMPDIR="$tmp/run" \
  PATH=/usr/bin:/bin OS_ACTIVITY_MODE=disable "$tmp/check" \
  3>&1 >/dev/null 2>/dev/null | tee "$out/$stamp.jsonl"
cp "$out/$stamp.jsonl" "$out/checks.jsonl"
cp "$out/$stamp.sha256" "$out/sources.sha256"
