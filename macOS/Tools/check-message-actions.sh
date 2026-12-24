#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"/..
export DEVELOPER_DIR="${DEVELOPER_DIR:-$(xcode-select -p)}"
umask 077
tmp=$(mktemp -d "${TMPDIR:-/tmp}/JarvisMessageChecks.XXXXXXXX")
trap 'rm -rf "$tmp"' EXIT
out="${1:-$PWD/.build/message-actions}"
mkdir -p "$tmp/home" "$out"
sed '/^extension DreamEvidence/,$d' Jarvis/JarvisLanguage.swift > "$tmp/JarvisLanguage.swift"
xcrun swiftc -parse-as-library -swift-version 5 -target "$(uname -m)-apple-macos26.0" \
    "$tmp/JarvisLanguage.swift" Jarvis/Transcript{Actions,Views}.swift Jarvis/Work{Code,Preview,Markdown}.swift \
    Tools/MessageActionsChecks.swift -o "$tmp/check"
HOME="$tmp/home" CFFIXED_USER_HOME="$tmp/home" /usr/bin/sandbox-exec -f Tools/check-preferences.sb "$tmp/check" "$out"
