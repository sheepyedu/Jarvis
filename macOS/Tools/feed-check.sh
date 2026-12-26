#!/bin/bash
set -euo pipefail
umask 077
root="$(cd "$(dirname "$0")"/.. && pwd)"
DEVELOPER_DIR="$(bash "$root/Tools/developer-dir.sh")"
export DEVELOPER_DIR
work="$(mktemp -d "${TMPDIR:-/tmp}/jarvis-feed-check.XXXXXXXX")"
trap '/bin/rm "$work/check" 2>/dev/null || true; /bin/rmdir "$work" 2>/dev/null || true' EXIT
/usr/bin/xcrun swiftc -parse-as-library -swift-version 5 -D RELEASE_FEED_CHECK "$root/Jarvis/ReleaseFeed.swift" \
    "$root/Tools/publish-update.swift" "$root/Tools/feed-check.swift" -o "$work/check"
/usr/bin/sandbox-exec -f "$root/Tools/check-preferences.sb" "$work/check"
