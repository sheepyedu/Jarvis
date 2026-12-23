#!/bin/bash
set -euo pipefail
umask 077
root="$(cd "$(dirname "$0")"/.. && pwd)"
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
work="$(mktemp -d "${TMPDIR:-/tmp}/jarvis-publisher.XXXXXXXX")"
trap '/bin/rm "$work/publisher" 2>/dev/null || true; /bin/rmdir "$work" 2>/dev/null || true' EXIT
types=()
case "${1:-}" in
  init) types=(-D INITIALIZE_KEY) ;;
  check|publish)
    types=("$root/Jarvis/ReleaseFeed.swift")
    /usr/bin/python3 "$root/../connectors/tools/check_distribution.py" "$2"
    # Compare the actual bundle against a clean, dependency-locked staging directory.
    (cd "$root/../connectors" && .venv/bin/python -B -m jarvis_connectors.jarvis.pack "$root/.build/Connector")
    /usr/bin/diff -qr "$root/.build/Connector" "$2/Contents/Resources/Connector"
    ;;
  *) echo 'Usage: publish-update.sh init | check /path/to/Jarvis.app | publish /path/to/Jarvis.app [notes.txt]' >&2; exit 64 ;;
esac
/usr/bin/xcrun swiftc -parse-as-library -swift-version 5 "$root/Tools/publish-update.swift" "${types[@]}" -o "$work/publisher"
"$work/publisher" "$root/Resources/UpdatePublicKey.txt" "$@"
