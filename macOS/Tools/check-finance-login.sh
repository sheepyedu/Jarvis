#!/bin/bash
# No browser, keychain entries, Finance account, or external server required.
set -euo pipefail
cd "$(dirname "$0")"/..
umask 077
ulimit -c 0
export DEVELOPER_DIR="$(bash Tools/developer-dir.sh)"
area=$(mktemp -d "${TMPDIR:-/tmp}/JarvisFinance.XXXXXXXX")
trap 'rm -rf "$area"' EXIT
check_login() {
  local mode="$1"
  shift
  mkdir "$area/$mode"
  xcrun swiftc -parse-as-library -swift-version 5 -warnings-as-errors "$@" \
    -target "$(uname -m)-apple-macos26.0" \
    Jarvis/Finance{Types,Storage,Proof,Keychain,BrowserLogin,AuthClient,Engine,Session}.swift \
    Tools/Finance{Proof,Transport,Auth}Checks.swift -o "$area/$mode/check"
  "$area/$mode/check" "$area/$mode"
}
check_login Release
check_login Debug -D DEBUG
