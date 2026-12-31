#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"/..
DEVELOPER_DIR="$(bash Tools/developer-dir.sh)"
export DEVELOPER_DIR
umask 077
dir=$(mktemp -d "${TMPDIR:-/tmp}/JarvisFind.XXXXXXXX")
trap 'rm -rf "$dir"' EXIT
mkdir "$dir/home"
cp Jarvis/Desk{Icons,Typography,ActionStyle,BarControls,Cursor,Measurement,Search,Tooltip}.swift "$dir/"
{ echo 'import SwiftUI'; sed -n '/^enum DeskSurfaceStyle {/,/^}/p' Jarvis/DeskPanel.swift; } >"$dir/SurfaceStyle.swift"
{ echo 'import Foundation'; sed -n '/^enum JarvisLanguage {/,/^}/p' Jarvis/JarvisLanguage.swift; } >"$dir/Language.swift"
{ echo 'import SwiftUI'; sed -n '/^private struct ScrollSeekKey:/,/^}/p; /^extension EnvironmentValues {/,/^}/p' Jarvis/DeskScrollView.swift; } >"$dir/ScrollSeek.swift"
sed 's/private struct TranscriptFindKeys:/struct TranscriptFindKeys:/' Jarvis/TranscriptFind.swift >"$dir/TranscriptFind.swift"
{ echo 'import SwiftUI'; echo 'struct ReplyDestination:Equatable { let id:UUID }'; echo 'extension Notification.Name { static let revealJarvisReply=Notification.Name("Jarvis.RevealReplyTail") }'; sed -n '/^struct WorkScrollFollow:/,$p' Jarvis/WorkFollowUps.swift; } >"$dir/WorkScrollFollow.swift"
xcrun swiftc -parse-as-library -swift-version 5 -target "$(uname -m)-apple-macos26.0" "$dir/"*.swift Tools/TranscriptFindChecks.swift -o "$dir/probe"
HOME="$dir/home" CFFIXED_USER_HOME="$dir/home" /usr/bin/sandbox-exec -f Tools/check-preferences.sb "$dir/probe" "$@"
