#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"/..
: "${JARVIS_DSH_TEST_MODEL:?Opt-in: set JARVIS_DSH_TEST_MODEL to provider/model from your configured DSH ACP profile}"
umask 077
export DEVELOPER_DIR="$(bash Tools/developer-dir.sh)"
dir="$(mktemp -d "${TMPDIR:-/tmp}/JarvisDSHChecks.XXXXXXXX")"
probe=''
cleanup() {
  if [[ "$probe" == JarvisDSHChecks-* ]]; then /usr/bin/defaults delete "$probe" 2>/dev/null || true; fi
  rm -rf "$dir"
}
trap cleanup EXIT
mkdir -p "$dir/src"
cp Jarvis/*.swift Tools/DSHChecks.swift "$dir/src/"
sed '/@main struct JarvisDesktop/,/^}/d' Jarvis/JarvisApp.swift > "$dir/src/JarvisApp.swift"
zstd=/opt/homebrew/opt/zstd/lib/libzstd.a
[[ -f "$zstd" ]] || zstd=/usr/local/opt/zstd/lib/libzstd.a
xcrun swiftc -parse-as-library -D JARVIS_MEMORY_TEST -D JARVIS_WORK_TEST -D JARVIS_ZSTD -whole-module-optimization -Onone -num-threads 4 -swift-version 5 -target "$(uname -m)-apple-macos26.0" "$dir/src/"*.swift "$zstd" -o "$dir/check"
if [[ -n "${JARVIS_DSH_COPY:-}" ]]; then cp "$dir/check" "$JARVIS_DSH_COPY"; fi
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
  probe="JarvisDSHChecks-$(/usr/bin/uuidgen)"
  ln "$dir/check" "$run/$probe"
  HOME="$run/home" CFFIXED_USER_HOME="$run/home" JARVIS_PROJECT_ROOT="$run/project" NSUnbufferedIO=YES "$run/$probe" "$sample"
  /usr/bin/defaults delete "$probe" 2>/dev/null || true
  probe=''
done
