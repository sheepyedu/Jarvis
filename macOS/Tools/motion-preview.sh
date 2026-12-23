#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"/..
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
mkdir -p .build Previews
xcrun swiftc -parse-as-library -swift-version 5 -target "$(uname -m)-apple-macos26.0" Jarvis/Aurora.swift Jarvis/AuroraView.swift Jarvis/Orb.swift Tools/AuroraChecks.swift Tools/MotionPreview.swift -o .build/motion-preview
.build/motion-preview | ffmpeg -v error -f rawvideo -pixel_format bgra -video_size 1260x860 -framerate 60 -i - -an -c:v libx264 -pix_fmt yuv420p -crf 16 -preset veryfast -movflags +faststart -y .build/Aurora.mp4
mv .build/Aurora.mp4 Previews/Aurora.mp4
