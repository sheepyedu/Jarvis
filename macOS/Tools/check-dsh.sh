#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"/..
: "${ODDOT_DSH_TEST_MODEL:?Opt-in: set ODDOT_DSH_TEST_MODEL to provider/model from your configured DSH ACP profile}"
umask 077
export DEVELOPER_DIR="$(bash Tools/developer-dir.sh)"
dir="$(mktemp -d "${TMPDIR:-/tmp}/OddotDSHChecks.XXXXXXXX")"
probe=''
cleanup() {
  if [[ "$probe" == OddotDSHChecks-* ]]; then /usr/bin/defaults delete "$probe" 2>/dev/null || true; fi
  rm -rf "$dir"
}
trap cleanup EXIT
mkdir -p "$dir/src"
cp Oddot/*.swift Tools/DSHChecks.swift "$dir/src/"
sed '/@main struct OddotDesktop/,/^}/d' Oddot/OddotApp.swift > "$dir/src/OddotApp.swift"
zstd=/opt/homebrew/opt/zstd/lib/libzstd.a
[[ -f "$zstd" ]] || zstd=/usr/local/opt/zstd/lib/libzstd.a
xcrun swiftc -parse-as-library -D ODDOT_MEMORY_TEST -D ODDOT_WORK_TEST -D ODDOT_ZSTD -whole-module-optimization -Onone -num-threads 4 -swift-version 5 -target "$(uname -m)-apple-macos26.0" "$dir/src/"*.swift "$zstd" -o "$dir/check"
if [[ -n "${ODDOT_DSH_COPY:-}" ]]; then cp "$dir/check" "$ODDOT_DSH_COPY"; fi
export DSH_HOME="${DSH_HOME:-$HOME/.dsh}"
if [[ ${1:-all} == all ]]; then
  set -- errors catalog invalid chat limited steer desktop timer goal cancel
fi
for sample in "$@"; do
  case "$sample" in
    errors|catalog|invalid|chat|reject|limited|steer|desktop|timer|goal|cancel) ;;
    *) echo "Unknown DSH case" >&2; exit 2 ;;
  esac
  run="$(mktemp -d "$dir/$sample.XXXXXXXX")"
  mkdir -p "$run/home" "$run/project/connectors"
  touch "$run/project/connectors/CONNECTORS.md"
  # cfprefsd can share a process-name domain across temporary home directories.
  # Give each test an independent, disposable preference domain as well.
  probe="OddotDSHChecks-$(/usr/bin/uuidgen)"
  ln "$dir/check" "$run/$probe"
  HOME="$run/home" CFFIXED_USER_HOME="$run/home" ODDOT_PROJECT_ROOT="$run/project" NSUnbufferedIO=YES "$run/$probe" "$sample"
  /usr/bin/defaults delete "$probe" 2>/dev/null || true
  probe=''
done
