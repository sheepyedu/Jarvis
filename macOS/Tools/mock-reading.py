#!/usr/bin/python3 -I
"""A synthetic Codex CLI. A log outside the test library records each outbound prompt."""
import json
import sys
import time
from pathlib import Path

args = sys.argv
assert args[1] == "exec" and "--ephemeral" in args and "--ignore-user-config" in args
assert args[args.index("--sandbox") + 1] == "read-only" and "features.shell_tool=false" in args
assert 'web_search="disabled"' in args
text = sys.stdin.read().strip()
if not text:
    sys.exit(1)
root = Path(__file__).parent
with (root / "wire.log").open("a") as log:
    print(json.dumps(text, ensure_ascii=False), file=log)
mode = (root / "mode").read_text()
if mode in ("login", "blocked"):
    print(json.dumps(dict(type="turn.failed", message="login required" if mode == "login" else "content_policy_violation")))
    sys.exit(1)
if mode == "slow":
    time.sleep(10)
data = json.loads(text.rsplit("\n", 1)[-1])
if "passages" in data:
    answer = {"notes": [{"title": item["file"], "text": item["text"], "sources": [item["id"]]}
                        for item in data["passages"]]}
elif "list" in data:
    answer = [int(row.split("|")[0]) for row in data["list"].splitlines()][:data["limit"]]
else:
    assert 'model_reasoning_effort="high"' in args
    answer = []
print(json.dumps({"type": "item.completed", "item": {"type": "agent_message",
                                                       "text": json.dumps(answer)}}))
