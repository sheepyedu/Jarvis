#!/bin/bash
# Keep the user's selection local to this invocation. A CLT installation alone
# can run swiftc but cannot load the SwiftUI macro plugins used by the app.
set -eu
if [[ -n "${DEVELOPER_DIR:-}" ]]; then
    candidates=("$DEVELOPER_DIR")
else
    candidates=("$(/usr/bin/xcode-select -p 2>/dev/null || true)" /Applications/Xcode.app/Contents/Developer)
fi
for directory in "${candidates[@]}"; do
    [[ "$directory" != *.app ]] || directory="$directory/Contents/Developer"
    if [[ -n "$directory" && -x "$directory/usr/bin/xcodebuild" && -x "$directory/Toolchains/XcodeDefault.xctoolchain/usr/bin/swiftc" ]]; then
        printf '%s\n' "$directory"
        exit 0
    fi
done
echo 'Full Xcode required. Try DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer ./check all' >&2
exit 1
