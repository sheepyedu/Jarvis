#!/bin/bash
# Offline by default, synthetic audio and a real signed-in Codex session only with --live.
set -euo pipefail
cd "$(dirname "$0")"/..
umask 077
DEVELOPER_DIR="$(bash Tools/developer-dir.sh)"
export DEVELOPER_DIR
area=$(mktemp -d "${TMPDIR:-/tmp}/JarvisVoice.XXXXXX")
trap 'rm -rf "$area"' EXIT
mkdir -p "$area"/{src,home,tmp,connectors}
touch "$area/connectors/CONNECTORS.md"
scripts="$PWD/Resources/JarvisVoice"
live=false
barge=false
args=("$area/home")
for arg in "$@"; do
    case "$arg" in
        --screenshots) args+=("$PWD/../voice-lab/ui-previews");;
        --live) live=true;;
        --barge) barge=true;;
        *) echo "Usage: $0 [--screenshots] [--live] [--barge]" >&2; exit 2;;
    esac
done
if grep -En '原生 Codex|本地极速流|Codex 实时|本地 Melo|Native Codex|Local Pulse|activeEngine|settings\.engine' Jarvis/{VoiceBarView,Conversation}.swift; then
    echo "Voice engine identification leaked into Home chat" >&2
    exit 1
fi
python="$PWD/../connectors/.venv/bin/python"
"$python" -IB "$scripts/local_voice.py" --self-check
"$python" -IB "$scripts/codex_webrtc.py" --self-check
"$python" -IB Tools/check-voice-turns.py
"$python" -IB "$scripts/setup_local_voice.py" --check --root "$area/local" > "$area/status"
"$python" -IB -c 'import json,sys
s=json.load(open(sys.argv[1]))
assert s["ok"] and not s["ready"] and len(s["components"])==4 and not s["total_bytes"]
assert all(c["source_url"].startswith("https://github.com/k2-fsa/sherpa-onnx/") for c in s["components"][1:])' "$area/status"
if "$live"; then
    "$python" -IBu "$scripts/setup_local_voice.py" --install --root "$area/local"
    "$python" -IBu "$scripts/setup_local_voice.py" --check --root "$area/local"
    "$python" -IBu "$scripts/setup_codex_rt.py" --root "$area/rt"
    "$area/local/venv/bin/python" -IBu Tools/VoiceLive.py "$area"
fi
if "$barge"; then
    if ! "$live"; then
        installed="$HOME/Library/Application Support/Jarvis/voice"
        for component in local codex-rt; do
            [[ -x "$installed/$component/venv/bin/python" ]] || {
                echo "Prepare Jarvis voice component $component or run with --live --barge." >&2
                exit 1
            }
        done
        ln -s "$installed/local" "$area/local"
        ln -s "$installed/codex-rt" "$area/rt"
    fi
    "$area/local/venv/bin/python" -IBu Tools/VoiceLive.py "$area" --barge
    export JARVIS_VOICE_REPLAY="$area/barge-events.json"
fi
cp Jarvis/*.swift "$area/src/"
sed '/@main struct JarvisDesktop/,/^}/d' Jarvis/JarvisApp.swift > "$area/src/JarvisApp.swift"
cp Tools/mock-assistant.py "$area/mock-assistant"
chmod 700 "$area/mock-assistant"
xcrun swiftc -parse-as-library -swift-version 5 -D JARVIS_MEMORY_TEST -D JARVIS_ASSISTANT_FIXTURE \
    -D JARVIS_VOICE_CHECKS -D JARVIS_PREVIEW -whole-module-optimization -Onone -target "$(uname -m)-apple-macos26.0" \
    "$area"/src/*.swift Tools/AuroraChecks.swift Tools/VoiceChecks.swift Tools/VoicePreview.swift -o "$area/VoiceChecks"
HOME="$area/home" CFFIXED_USER_HOME="$area/home" TMPDIR="$area/tmp/" JARVIS_PROJECT_ROOT="$area" \
    JARVIS_VOICE_RESOURCES="$scripts" "$area/VoiceChecks" "${args[@]}"
