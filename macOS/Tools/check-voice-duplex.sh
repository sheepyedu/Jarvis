#!/bin/bash
# Synthetic speech and recorded assistant output in an offline graph. No live microphone or playback.
set -euo pipefail
cd "$(dirname "$0")"/..
umask 077
ulimit -c 0
export DEVELOPER_DIR="$(bash Tools/developer-dir.sh)"
area="$(mktemp -d "${TMPDIR:-/tmp}/JarvisBargeIn.XXXXXXXX")"
trap 'rm -rf "$area"' EXIT
xcrun swiftc -O -swift-version 5 -parse-as-library -target "$(uname -m)-apple-macos26.0" \
    Jarvis/VoiceAudioEngine.swift Tools/VoiceDuplexChecks.swift -o "$area/check"
# Supply a directory containing route1_turn1_greeting.wav and route1_input_interrupt.wav.
samples="${JARVIS_DUPLEX_SAMPLES:-$PWD/../voice-lab/audio-tests}"
for clip in route1_turn1_greeting.wav route1_input_interrupt.wav; do
    [[ -f "$samples/$clip" ]] || { echo "Set JARVIS_DUPLEX_SAMPLES to the directory containing $clip" >&2; exit 2; }
done
args=("$samples")
for source in ../voice-lab/route2-open/models/sherpa-onnx-sense-voice-*/test_wavs/zh.wav; do
    [ -f "$source" ] || continue
    afconvert -f WAVE -d LEI16@24000 "$source" "$area/zh.wav"
    args+=("$area/zh.wav")
    break
done
python="$PWD/../connectors/.venv/bin/python"
[ -x "$python" ] || python=python3
NSUnbufferedIO=YES "$area/check" "${args[@]}" | "$python" -IBu -c '
from pathlib import Path
import base64, importlib.util, sys
spec = importlib.util.spec_from_file_location("bridge", Path("Resources/JarvisVoice/codex_webrtc.py"))
bridge = importlib.util.module_from_spec(spec)
spec.loader.exec_module(bridge)
failures = []
count = 0
for line in sys.stdin:
    if not line.startswith("@PCM\t"):
        print(line.rstrip())
        continue
    _, label, packet, user, encoded = line.rstrip().split("\t")
    frame = 2 * int(packet)
    pcm = base64.b64decode(encoded, validate=True)
    events = []
    bridge.emit = lambda kind, **kw: events.append((kind, now))
    gate = bridge.DuplexGate()
    gate.playing = True
    for offset in range(0, len(pcm), frame):
        now = (offset + frame) / 48000
        gate.listen(pcm[offset:offset + frame], now)
    hits = [round(t * 1000) for kind, t in events if kind == "barge"]
    count += 1
    if len(hits) != int(user) or (not int(user) and events):
        failures.append((label, events))
    elif hits:
        print("  DuplexGate interrupted at", hits[0], "ms from sample start")
if failures or count < 31:
    sys.exit(f"FAIL {count} gate cases, mismatches {failures}")
print(f"PASS {count} PCM scenarios through production DuplexGate")
'
