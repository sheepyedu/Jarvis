#!/usr/bin/python3
"""Isolated memory conversation test double. Never invokes a real CLI."""
from pathlib import Path
import json
import subprocess
import sys
import time
import uuid

args = sys.argv[1:]
# Exercise compatibility when an older server declines streaming before any turn.
if args[0] == "app-server":
    start=json.loads(sys.stdin.readline())
    assert start["method"]=="initialize"
    print(json.dumps({"id":start["id"],"error":{"code":-32601,"message":"legacy host"}}),flush=True)
    sys.exit(0)
prompt = sys.stdin.read()
assert args[0] == "exec" and "--ignore-user-config" in args and args[-1] == "-"
assert "--ephemeral" in args and args[args.index("--sandbox") + 1] == "read-only"
assert "features.shell_tool=false" in args and 'web_search="disabled"' in args
assert args[args.index("--model") + 1] == "gpt-6.3-astra" and 'model_reasoning_effort="high"' in args
assert (
    "HOME_SENTINEL" not in prompt
    and "work_send" not in prompt
    and "agent_spawn" not in prompt
    and "agent_status" not in prompt
    and "database_search" not in prompt
)


def setting(name):
    key = "mcp_servers.jarvis_memory." + name + "="
    return json.loads(next(x[len(key):] for x in args if x.startswith(key)))


def event(kind, **data):
    print(json.dumps(dict(type=kind, **data)), flush=True)


def result(text):
    event("item.completed", item=dict(type="agent_message", text=text))


server = setting("args")
root = Path(next(x.split("=", 1)[1] for x in server if x.startswith("--memory-root=")))
assert "MemoryChatTest-" in root.name and "--memory-only" in server
assert (
    "--agent-callback" not in server
    and "--agent-final" not in server
    and "--agent-memory-channel" not in server
    and "--sources=" in server
)
full = "--include-private" in server
reads = {"memory_get", "memory_catalog", "memory_search", "memory_related"}
writes = {"memory_create", "memory_update", "memory_delete", "memory_merge"}
approvals = {a.split(".tools.")[1].split(".")[0] for a in args if '.approval_mode=' in a}
assert approvals == (writes if full else set())
assert not any(x.startswith("approval_policy=") for x in args)
question = json.loads(prompt.rsplit("Current question (JSON): ", 1)[1])
if question == "CANCEL":
    event("item.started", item=dict(type="mcp_tool_call", tool="memory_search"))
    time.sleep(20)
    result("SHOULD_NOT_APPEAR")
    sys.exit(0)
if question == "FAIL":
    sys.exit(2)

process = subprocess.Popen([setting("command")] + server, stdin=subprocess.PIPE,
                           stdout=subprocess.PIPE, text=True)


def rpc(method, **params):
    req = dict(jsonrpc="2.0", id=str(uuid.uuid4()), method=method, params=params)
    process.stdin.write(json.dumps(req) + "\n")
    process.stdin.flush()
    return json.loads(process.stdout.readline())["result"]


def call(name, failure=False, **params):
    reply = rpc("tools/call", name=name, arguments=params)
    raw = json.loads(reply["content"][0]["text"])
    assert reply["isError"] == failure, (name, raw)
    if not failure:
        event("item.completed", item=dict(type="mcp_tool_call", tool=name, status="completed"))
    return raw


try:
    tools = {tool["name"] for tool in rpc("tools/list")["tools"]}
    assert tools == (reads | writes if full else reads)
    for forbidden in [
        "database_search",
        "work_send",
        "agent_spawn",
        "agent_status",
        "desktop_search",
        "dream_first",
        "file_search",
        "todo_create",
    ]:
        assert call(forbidden, failure=True).get("error")
    cat = call("memory_catalog")
    assert "desktop" not in cat and "database_sources" not in cat
    assert cat["includes_private"] == full
    records = {row["title"]: row for row in call("memory_search", limit=20)["items"]}
    assert ("HIDDEN" in records) == full
    if not full:
        assert "未改动手动添加的记录。" not in prompt and "SHOULD_NOT_APPEAR" not in prompt
        assert call("memory_create", failure=True, title="refused", category="knowledge").get("error")
        result("READ_ONLY")
    elif question.startswith(("请帮我对记忆进行整理","帮我优化记忆内容，保留重要细节。","找找重复的记忆，告诉我哪些适合合并。","回顾最近的工作，看看哪些任务有了新进展。","检查记忆中的项目归属，标出需要核实的地方。","梳理近期的决定和承诺，列出还需要跟进的事。")):
        assert "routine cleanup" in prompt
        # Forged IPC bypassing the child must still be rejected by the app.
        name = next(x.split("=", 1)[1] for x in server if x.startswith("--assistant-channel="))
        turn = root / "desktop" / "assistant-turns" / name
        base = turn / str(uuid.uuid4())
        tmp = base.with_suffix(".temp")
        tmp.write_text(json.dumps({"name": "todo_create", "args": {"text": "FORBIDDEN"}}))
        tmp.rename(base.with_suffix(".request"))
        for _ in range(180):
            if base.with_suffix(".reply").exists():
                break
            time.sleep(.04)
        assert json.loads(base.with_suffix(".reply").read_text()).get("error")
        manual = call("memory_get", id=records["HIDDEN"]["id"])
        assert call("memory_delete", failure=True, id=manual["id"],
                    expectedRevision=manual["revision"], reason="Simulate an unsafe proposal").get("error")
        assert call("memory_update", failure=True, id=manual["id"],
                    expectedRevision=manual["revision"], body="overwrite").get("error")
        result("### 整理完成\n\n|分类|结果|\n|---|---|\n|知识|已保留|\n\n未改动手动添加的记录。")
    elif question == "CHANGE":
        assert "未改动手动添加的记录。" in prompt and "READ_ONLY" not in prompt
        assert "approved direct edits" in prompt and "routine cleanup" not in prompt
        assert call("memory_create", failure=True, title="retired", category="life").get("error")
        target = call("memory_create", title="展厅手册", category="knowledge", body="A")
        src = call("memory_create", title="展厅手册补充", category="knowledge", body="B")
        target = call("memory_get", id=target["id"])
        call("memory_update", id=target["id"], expectedRevision=target["revision"], importance=2)
        target = call("memory_get", id=target["id"])
        src = call("memory_get", id=src["id"])
        merged = call("memory_merge", id=target["id"], expectedRevision=target["revision"],
                      sourceID=src["id"], sourceRevision=src["revision"], body="A + B", reason="duplicate")
        assert merged["removed"] == src["id"]
        old = call("memory_get", id=records["OLD"]["id"])
        assert call("memory_delete", id=old["id"], expectedRevision=old["revision"], reason="obsolete")["ok"]
        result("CHANGED")
    else:
        raise AssertionError("unexpected question")
finally:
    process.stdin.close()
    assert process.wait(timeout=5) == 0
