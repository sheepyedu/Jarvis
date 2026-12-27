#!/bin/bash
# Invoked by check-watch.sh with an isolated executable, home and scratch directory.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$ROOT"
out="$ROOT/output/interop72/watch"
if [[ "${WATCH_SIZE:-42}" == 40 ]]; then out="$out/40mm"; fi
mkdir -p "$3" "$out"
exchange="$3"
# Limit simctl operations to the disposable named Watch used by watch-screens.sh.
STOP_WATCH=0 MODES=idle bash watchOS/Tools/watch-screens.sh > "$out/setup.log" 2>&1
d="$(cat "$out/device.txt")"
app="$(cat "$out/bundle-id.txt")"
xcrun simctl terminate "$d" "$app"
data="$(xcrun simctl get_app_container "$d" "$app" data)"
[[ "$data" == */"$d"/data/Containers/Data/Application/* ]]
support="$data/Library/Application Support"
todos="$support/JarvisWatchOfflineMirror/Documents/Todos"
mkdir -p "$todos/actions"
HOME="$2" CFFIXED_USER_HOME="$2" WATCH_EXCHANGE_ROOT="$exchange" "$1" &
pid=$!
trap 'kill "$pid" 2>/dev/null || true' EXIT
for i in {1..100}; do
    [[ ! -s "$exchange/ready" ]] || break
    kill -0 "$pid" && sleep 0.2 || { wait "$pid"; exit 1; }
done
id="$(cat "$exchange/ready")"
cp "$exchange/initial.json" "$todos/snapshot-v1.json"
xcrun simctl launch "$d" "$app" -AppleLanguages '(zh-Hans)' -AppleLocale zh_CN --check-complete "$id" --check-route jarvispulse://todos
python3 - "$todos/actions" "$id" "$exchange" <<'PY'
import json, sys, time
from pathlib import Path
root, todo, exchange = Path(sys.argv[1]), sys.argv[2], Path(sys.argv[3])
for _ in range(100):
    for path in root.glob("*.json"):
        item = json.loads(path.read_bytes())
        if item["todoId"] == todo and item["completed"]:
            assert item["id"] == path.stem
            (exchange/"staged").write_bytes(path.read_bytes())
            (exchange/"staged").replace(exchange/"action.json")
            print("PASS Simulator created completion through WatchAppModel + WatchTodoSyncEngine")
            sys.exit(0)
    time.sleep(.2)
sys.exit("No completion produced")
PY
wait "$pid"
trap - EXIT
sleep 1
xcrun simctl io "$d" screenshot "$out/pending.png"
cp "$exchange/ack.json" "$todos/snapshot-v1.json"
xcrun simctl launch --terminate-running-process "$d" "$app" -AppleLanguages '(zh-Hans)' -AppleLocale zh_CN --check-route jarviswatch://todos
python3 - "$support/JarvisWatchSync" "$exchange" <<'PY'
import json, sys, time
from pathlib import Path
root, exchange = map(Path, sys.argv[1:])
action = json.loads((exchange/"action.json").read_bytes())
for _ in range(100):
    snapshot = json.loads((root/"cached-snapshot-v1.json").read_bytes())
    pending = json.loads((root/"pending-actions-v1.json").read_bytes())
    if action["id"] in snapshot["acknowledgedActionIds"] and action["id"] not in [x["id"] for x in pending]:
        assert any(t["id"]==action["todoId"] and t.get("finishedAt") for t in snapshot["items"])
        print("PASS Simulator accepted Mac receipt, removed pending UUID and displayed completed state")
        break
    time.sleep(.2)
else:
    sys.exit("Simulator ACK timeout")
PY
sleep 1
xcrun simctl io "$d" screenshot "$out/ack.png"
