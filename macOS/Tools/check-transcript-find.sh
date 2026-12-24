#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"/..
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
umask 077
dir=$(mktemp -d "$TMPDIR/JarvisFind.XXXXXXXX")
trap 'rm -rf "$dir"' EXIT
mkdir "$dir/home"
sed 's/private struct TranscriptFindKeys:/struct TranscriptFindKeys:/' Jarvis/TranscriptFind.swift >"$dir/TranscriptFind.swift"
{ echo 'import SwiftUI'; echo 'class WorkTabs { static let shared=WorkTabs(); var current:WorkTabs {self}; var address=UUID() }'; echo 'struct ReplyDestination:Equatable { let id:UUID }'; echo 'extension Notification.Name { static let revealJarvisReply=Notification.Name("Jarvis.RevealReplyTail") }'; sed -n '/^struct WorkScrollFollow:/,$p' Jarvis/WorkFollowUps.swift; } >"$dir/WorkScrollFollow.swift"
xcrun swiftc -parse-as-library -swift-version 5 -target "$(uname -m)-apple-macos26.0" "$dir/"*.swift Tools/TranscriptFindChecks.swift -o "$dir/probe"
HOME="$dir/home" CFFIXED_USER_HOME="$dir/home" "$dir/probe" "$@"
