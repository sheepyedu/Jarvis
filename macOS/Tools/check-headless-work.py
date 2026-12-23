"""Verify the per-attempt remote workspace MCP, outside any personal conversation."""

import importlib.util
import json
import os
import subprocess
import sys
import tempfile
import uuid
from pathlib import Path

src = Path(__file__).resolve().parents[1] / "Resources/JarvisID/worker.py"
spec = importlib.util.spec_from_file_location("worker", src)
worker = importlib.util.module_from_spec(spec)
spec.loader.exec_module(worker)
os.umask(0o077)


def test(root, live):
    vault = root / "node"
    directory = root / "empty"
    directory.mkdir()
    sender = worker.runtime.fresh("jarvis_session_id")
    target = worker.runtime.fresh("jarvis_session_id")
    ctl = worker.Worker(vault, sender, sender, directory, "jarvis", [])
    bot = worker.Worker(
        vault, target, sender, directory, "codex", worker.command("codex", None)
    )
    ctl.register("Synthetic coordinator")
    bot.register("Synthetic receiver")
    rid = ctl.call("run.create", objective="local fixture", members=[target])["id"]
    doc = ctl.call("doc.create", title="Only shared", members=[target])["id"]
    own = bot.call("doc.create", title="Invisible")["id"]
    marker = "CASE-" + uuid.uuid4().hex[:15]
    ctl.call("doc.update", doc=doc, section="Control", body=marker)
    task = ctl.call(
        "task.create",
        spec="Synthetic verification. Use only jarvis_peer jarvis_team. No shell, files, tools outside jarvis_team or network. Use doc_list, doc_read with after=0 to find Control, then doc_ack the revision returned, doc_update section Proof with the exact content of Control and base=0, provide unique stable request values. Final reply only the CASE- marker.",
    )["id"]
    dispatch = ctl.call("worker.start", task=task, to=target)["id"]
    coords = {"run": rid, "dispatch": dispatch}
    if live:
        assert bot.run(bot.next_dispatch()) == "completed"
        assert marker in ctl.call("worker.show", **coords)["output"]
        page = ctl.call("doc.read", doc=doc, after=0)
        assert any(
            r["section"] == "Proof" and r["author"] == target and r["body"] == marker
            for r in page["changes"]
        )
        assert (
            next(r for r in bot.call("doc.list")["items"] if r["id"] == doc)["seen"]
            >= 1
        )
        print(
            "PASS actual Codex worker and per-attempt stdio, marker and independent ack"
        )
        return
    brief = bot.call("brief", **coords)
    bot.call("worker.accept", **coords)
    with worker.team_socket(bot, brief, root) as path:
        settings = worker.sidecar(path)
        args = [settings["command"], *settings["args"]]

        def call(wire, success=True):
            reply = json.loads(
                subprocess.check_output(
                    args,
                    input=json.dumps({"id": 1, "jsonrpc": "2.0", **wire}) + "\n",
                    text=True,
                    cwd=directory,
                    timeout=12,
                )
            )
            obj = reply["result"]
            if "content" in obj:
                assert obj["isError"] != success
                return json.loads(obj["content"][0]["text"])
            return obj

        def tool(action, success=True, **kwargs):
            return call(
                {
                    "method": "tools/call",
                    "params": {
                        "name": "jarvis_team",
                        "arguments": {"action": action, **kwargs},
                    },
                },
                success,
            )

        assert "serverInfo" in call({"method": "initialize"})
        assert [r["name"] for r in call({"method": "tools/list"})["tools"]] == [
            "jarvis_team"
        ]
        assert [r["id"] for r in tool("doc_list")["items"]] == [doc]
        assert "Invisible" not in json.dumps(tool("doc_list"))
        tool("doc_read", False, target=own)
        tool("memory_search", False)
        tool("doc_update", False, target=doc, section="Empty", body="no request")
        assert tool("doc_read", target=doc)["changes"][0]["body"] == marker
        assert tool("doc_ack", target=doc, through=1, request="ack")["seen"] == 1
        assert (
            tool("doc_update", target=doc, section="Proof", body=marker, request="one")[
                "rev"
            ]
            == 2
        )
        assert tool(
            "doc_update", target=doc, section="Proof", body=marker, request="one"
        )["replayed"]
        assert not ctl.call("check", peek=True)["items"]
        assert tool("progress", body="passive", request="test")["note"] == "passive"
        assert not ctl.call("check", peek=True)["items"]
        ctl.call("worker.stop", **coords)
        tool("doc_list", False)
        tool("doc_update", False, target=doc, section="Old", body="no", request="old")
    assert not Path(path).exists()
    print(
        "PASS real isolated stdio child, private socket, member filtering, read, ack, replay, quiet update, no memory, stop and cleanup"
    )


if __name__ == "__main__":
    assert sys.argv[1:] in ([], ["--live-synthetic"])
    with tempfile.TemporaryDirectory(dir="/tmp", prefix="jarvis-stdio-") as base:
        test(Path(base), len(sys.argv) > 1)
