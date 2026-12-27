"""Scripted sandbox model. Ask the running build's own stdio MCP for a real receipt."""

from __future__ import annotations

import json
import os
import select
import subprocess
import time
import uuid
from pathlib import Path

from simulators import ROOT, bounded_read

APP = ROOT / "e2e-sandbox/.build/JarvisSandbox.app/Contents/MacOS/JarvisSandbox"


def _setting(args, key):
    prefix = "mcp_servers.jarvis_dream." + key + "="
    values = [x[len(prefix) :] for x in args if x.startswith(prefix)]
    if len(values) != 1:
        raise ValueError("expected exactly one Dream server setting")
    return json.loads(values[0])


def _command(args):
    # Only invoke this build's dedicated Dream mode. Never execute an arbitrary
    # CLI binary or flags supplied by a model, the dashboard or a profile.
    if (
        os.environ.get("JARVIS_SANDBOX") != "1"
        or os.environ.get("JARVIS_SANDBOX_AGENT_MODE") != "sim"
    ):
        raise ValueError("not an isolated simulation")
    binary = _setting(args, "command")
    flags = _setting(args, "args")
    if (
        not isinstance(binary, str)
        or Path(binary).resolve() != APP
        or APP.resolve() != APP
        or not isinstance(flags, list)
        or len(flags) != 2
        or flags[0] != "--dream-mcp"
        or not isinstance(flags[1], str)
        or str(uuid.UUID(flags[1])).upper() != flags[1]
    ):
        raise ValueError("unrecognized Dream server")
    profile = (
        Path(os.environ["JARVIS_SANDBOX_ROOT"]) / os.environ["JARVIS_SANDBOX_WORLD"]
    )
    if (
        profile.resolve() != profile
        or Path.home().resolve() != profile / "home"
        or Path(os.environ["TMPDIR"]).resolve() != profile / "tmp"
    ):
        raise ValueError("world mismatch")
    work = Path.cwd()
    if work.name != "Jarvis-Dream-" + flags[1] or work.parent != profile / "tmp":
        raise ValueError("unexpected Dream workspace")
    return [str(APP), *flags]


def run_dream(args, audit, write):
    """Do not bypass the Swift completion checks by manufacturing a receipt file."""
    proc = None
    tool = "connect"
    try:
        cmd = _command(args)
        tool = "contract"
        contract = json.loads(
            bounded_read(Path.cwd() / "contract.json", 4 * 1024 * 1024)
        )
        write(type="thread.started", thread_id=str(uuid.uuid4()))
        write(type="turn.started")
        proc = subprocess.Popen(
            cmd,
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            stderr=subprocess.DEVNULL,
        )
        deadline = time.monotonic() + 30
        seq = 0

        def rpc(method, **params):
            nonlocal seq
            seq += 1
            proc.stdin.write(
                json.dumps(
                    {"jsonrpc": "2.0", "id": seq, "method": method, "params": params}
                ).encode()
                + b"\n"
            )
            proc.stdin.flush()
            if not select.select(
                [proc.stdout], [], [], max(0, deadline - time.monotonic())
            )[0]:
                raise TimeoutError()
            packet = json.loads(proc.stdout.readline(4 * 1024 * 1024))
            if packet.get("id") != seq or "error" in packet:
                raise ValueError("MCP request rejected")
            return packet["result"]

        def call(name, **arguments):
            nonlocal tool
            tool = name
            response = rpc("tools/call", name=name, arguments=arguments)
            if response.get("isError") is not False:
                raise ValueError("tool did not succeed")
            result = json.loads(response["content"][0]["text"])
            audit("agent.tool", method="tools/call", tool=name)
            write(
                type="item.completed",
                item={"type": "mcp_tool_call", "tool": name, "status": "completed"},
            )
            return result

        tool = "tools/list"
        names = {t["name"] for t in rpc("tools/list")["tools"]}
        if contract["kind"] == "report":
            complete = call(
                "dream_complete", body="Sandbox review of the simulated activity."
            )
        else:
            for key in ("memory_lookup", "todo_lookup", "timeline_search"):
                if key in names:
                    call(key, limit=24)
            complete = call(
                "dream_complete", summary="Sandbox activity reviewed.", edits=[]
            )
        if complete.get("received") is not True:
            raise ValueError("no receipt")
        proc.stdin.close()
        if proc.wait(timeout=4) != 0:
            raise ValueError("server failed")
        write(
            type="item.completed",
            item={
                "id": "reply",
                "type": "agent_message",
                "text": "Sandbox review submitted.",
            },
        )
        write(type="turn.completed")
        return 0
    except (
        ValueError,
        KeyError,
        TypeError,
        OSError,
        IndexError,
        subprocess.SubprocessError,
    ) as exc:
        audit("agent.tool_result", tool=tool, success=False, reason=type(exc).__name__)
        write(
            type="turn.failed", error={"message": "Sandbox Dream MCP failed at " + tool}
        )
        return 1
    finally:
        if proc is not None:
            if proc.poll() is None:
                proc.kill()
            proc.wait(timeout=5)
            proc.stdin.close()
            proc.stdout.close()
