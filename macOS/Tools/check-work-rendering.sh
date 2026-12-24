#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"/..
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
umask 077
tmp=$(mktemp -d "${TMPDIR:-/tmp}/JarvisRendering.XXXXXXXX")
trap 'rm -rf "$tmp"' EXIT
out="${1:-$PWD/.build/work-rendering}"
mkdir -p "$tmp/src" "$tmp/home" "$tmp/project/connectors" "$out"
touch "$tmp/project/connectors/CONNECTORS.md"
ln -s "$PWD/Resources/Math" "$tmp/Math"
cp Jarvis/*.swift Tools/WorkRenderingChecks.swift "$tmp/src/"
sed '/@main struct JarvisDesktop/,/^}/d' Jarvis/JarvisApp.swift > "$tmp/src/JarvisApp.swift"
xcrun swiftc -parse-as-library -D JARVIS_MEMORY_TEST -whole-module-optimization -Onone -swift-version 5 \
    -target "$(uname -m)-apple-macos26.0" "$tmp/src/"*.swift -o "$tmp/check"
HOME="$tmp/home" CFFIXED_USER_HOME="$tmp/home" JARVIS_PROJECT_ROOT="$tmp/project" \
    /usr/bin/python3 - "$tmp/check" "$out" <<'PY'
import os
import subprocess
import sys
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

received = []


class Observe(BaseHTTPRequestHandler):
    def do_GET(self):
        received.append(self.path)
        self.send_response(204)
        self.end_headers()

    def log_message(self, *args):
        pass


with ThreadingHTTPServer(("127.0.0.1", 0), Observe) as server:
    worker = threading.Thread(target=server.serve_forever, daemon=True)
    worker.start()
    env = dict(os.environ, PROBE_PORT=str(server.server_port), NSUnbufferedIO="YES")
    subprocess.run(sys.argv[1:], env=env, check=True, timeout=90)
    server.shutdown()
    if received:
        raise RuntimeError("Unexpected HTTP requests")
    print("PASS no requests to the loopback observer.")
PY
