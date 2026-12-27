"""Jarvis CLI doubles. Script steps may be strings or dictionaries with type
reasoning/delta/tool/wait/final, text, delayMs, tool and arguments. A method and
params step sends a raw notification. Dynamic tools wait for a matching receipt.
"""

import http.client
import json
import math
import os
import shlex
import shutil
import sys
import threading
import time
import uuid
from pathlib import Path

if __package__ in (None, ""):
    sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from simulators import (
    bounded_read,
    local_path,
    local_request,
    loopback_port,
    private_write,
    strict_json,
)

AGENTS = ("codex", "claude", "dsh", "orca", "agy", "antigravity")
DEFAULT = {"mode": "sim", "fault": None, "steerAccept": True, "script": []}
MODEL = "gpt-6.3-astra"
QUOTA = {"code": -32000, "message": "quota exceeded", "data": {"code": "usage_limit_reached", "status": 429}}


def configure(current, changes):
    if set(changes) - set(DEFAULT):
        raise ValueError("unknown agent setting")
    cfg = {**current, **changes}
    if cfg["mode"] not in ("sim", "real") or cfg["fault"] not in (None, "404", "quota", "slow", "crash"):
        raise ValueError("invalid mode or fault")
    if type(cfg["steerAccept"]) is not bool or not isinstance(cfg["script"], list):
        raise ValueError("invalid script or steerAccept")
    for step in cfg["script"]:
        if isinstance(step, str):
            continue
        if not isinstance(step, dict) or not isinstance(step.get("params", {}), dict):
            raise TypeError("expected a string or script step")
        kind = step.get("type", step.get("kind", "delta"))
        if kind not in (
            "wait",
            "delay",
            "sleep",
            "tool",
            "tool_call",
            "toolCall",
            "summary",
            "reasoning",
            "delta",
            "final",
            "result",
        ):
            raise ValueError("invalid script step")
        if "method" in step:
            method = step["method"]
            if not isinstance(method, str) or not method or "method" in step.get("params", {}):
                raise ValueError("invalid notification")
        if not isinstance(step.get("text", step.get("delta", "")), str):
            raise TypeError("invalid text")
        if (
            kind in ("tool", "tool_call", "toolCall")
            or "tool" in step
            or step.get("method") == "item/tool/call"
        ):
            spec = step.get("params", step)
            tool = spec.get("tool", spec.get("name"))
            if (
                not isinstance(tool, str)
                or not tool.strip()
                or not isinstance(spec.get("arguments", {}), dict)
            ):
                raise ValueError("invalid tool step")
        delay = step.get("delayMs", step.get("ms", 0))
        if type(delay) not in (int, float) or not math.isfinite(delay) or not 0 <= delay <= 3600000:
            raise ValueError("invalid delay")
    return cfg


def install_shims(world_dir):
    folder = local_path(world_dir, "tmp/shims")
    for name in AGENTS:
        argv = [
            str(Path(sys.executable).resolve()),
            "-IBu",
            str(Path(__file__).resolve()),
            str(Path(world_dir).resolve()),
            name,
        ]
        private_write(folder / name, "#!/bin/sh\nexec " + shlex.join(argv) + ' "$@"\n', 0o700)
    return folder


def exec_real(world, name, args):
    shim = local_path(world, "tmp/shims")
    paths = [part for part in os.get_exec_path() if part and Path(part).resolve() != shim.resolve()]
    os.environ["PATH"] = os.pathsep.join(paths)
    binary = shutil.which(name)
    if not binary or Path(binary).resolve().parent == shim.resolve():
        print(f"Real {name} executable not found outside sandbox shims", file=sys.stderr)
        return 127
    # An interactive simulator command is not a grant to execute an
    # installed client. Only an explicit real launch may leave the fixture.
    if os.getenv("JARVIS_SANDBOX_AGENT_MODE") != "real" and not Path(binary).resolve().is_relative_to(
        Path(world).resolve()
    ):
        print("A real agent requires an explicit real-agent launch", file=sys.stderr)
        return 126
    os.execv(binary, [binary, *args])


class Audit:
    def __init__(self, world, name):
        self.agent = name
        self.cfg = dict(DEFAULT, mode=os.getenv("JARVIS_SANDBOX_AGENT_MODE", "sim"))
        self.endpoint = None
        url, token = (os.getenv("JARVIS_SANDBOX_SIM_URL"), os.getenv("JARVIS_SANDBOX_SIM_TOKEN"))
        if os.getenv("SIMULATED_REMOTE_NODE") == "1":
            # Remote doubles have a dedicated event-only token. They cannot
            # read the world control manifest or the other nodes' credentials.
            manifest = local_path(world, "tmp/shims/agent-control.json")
        else:
            manifest = local_path(world, "tmp/sandboxd.json")
        if url == token == "":
            return  # Standalone --no-sim deliberately overrides a stale manifest.
        if bool(url) != bool(token):
            raise ValueError("incomplete simulator endpoint")
        if manifest.is_file():
            data = strict_json(bounded_read(manifest, 65536, credential=True))
            if url and (data["url"] != url or data["token"] != token):
                raise ValueError("simulator endpoint belongs to a different world")
            self.endpoint = (loopback_port(data["url"]), data["token"])
        elif url:
            raise ValueError("missing simulator manifest")

    def __call__(self, kind, **fields):
        if self.endpoint:
            try:
                status, _, raw = local_request(
                    *self.endpoint,
                    "/v1/agents/event",
                    dict(kind=kind, agent=self.agent, pid=os.getpid(), **fields),
                    timeout=2,
                )
                if status == 200:
                    self.cfg = json.loads(raw)
            except (OSError, ValueError, http.client.HTTPException):
                # No real CLI fallback when a simulator goes away.
                pass
        return self.cfg


def write(**event):
    print(json.dumps(event, ensure_ascii=False), flush=True)


def steps(config):
    plan = config["script"] or [
        {"type": "reasoning", "text": "Checking the sandbox fixtures."},
        {"type": "delta", "text": "Sandbox ", "delayMs": 240},
        {"type": "delta", "text": "response ready.", "delayMs": 240},
    ]
    if config["fault"] == "slow":
        yield {"type": "wait", "delayMs": 21000}
    for row in plan:
        yield ({"type": "delta", "text": row, "delayMs": 45} if isinstance(row, str) else row)


def acp_config():
    pair = json.dumps(["deepseek-official", "deepseek-v4-flash"], separators=(",", ":"))
    return [
        {
            "id": "model",
            "category": "model",
            "type": "select",
            "currentValue": pair,
            "options": [{"name": "DeepSeek Flash", "value": pair}],
        },
        {
            "id": "reasoning_effort",
            "type": "select",
            "currentValue": "high",
            "options": [{"name": v, "value": v} for v in ("low", "medium", "high", "xhigh", "max")],
        },
    ]


class RPC:
    def __init__(self, audit, acp):
        self.audit = audit
        self.acp = acp
        self.lock = threading.RLock()
        self.session = str(uuid.uuid4())
        self.options = acp_config()
        self.turn = self.worker = self.prompt = None
        self.stop = threading.Event()
        self.tools = {}
        self.guidance = []

    def send(self, **row):
        if self.acp:
            row["jsonrpc"] = "2.0"
        with self.lock:
            write(**row)

    def reply(self, key, result=None, error=None):
        if key is not None:
            self.send(id=key, **({"error": error} if error else {"result": result or {}}))

    def notify(self, method, **params):
        self.send(method=method, params=params)

    def finish(self, status, error=None):
        if self.acp:
            self.reply(
                self.prompt, {"stopReason": "end_turn" if status == "completed" else "cancelled"}, error
            )
        else:
            turn = {"id": self.turn, "status": status}
            if error:
                turn["error"] = error
            self.notify("turn/completed", threadId=self.session, turn=turn)
        self.turn = None
        self.stop.set()
        for event in self.tools.values():
            event.set()
        self.tools.clear()

    def handle(self, packet):
        method, key = packet.get("method"), packet.get("id")
        p = packet.get("params") or {}
        cfg = self.audit(
            "agent.rpc" if method else "agent.tool_result",
            method=method,
            requestId=key,
            threadId=p.get("threadId"),
            turnId=p.get("turnId") or p.get("expectedTurnId"),
        )
        if cfg["fault"] == "crash":
            raise SystemExit(70)
        if not method:
            if key in self.tools:
                result = packet.get("result")
                success = isinstance(result, dict) and result.get("success") is True and "error" not in packet
                if not success:
                    self.finish(
                        "failed", {"code": -32000, "message": "Tool failed or returned no success receipt"}
                    )
                else:
                    self.tools.pop(key).set()
            return
        if self.turn and method in (
            "thread/start",
            "thread/resume",
            "session/new",
            "session/load",
            "session/resume",
        ):
            self.reply(key, error={"code": -32600, "message": "turn already running"})
            return
        if method == "initialize":
            caps = {
                "promptCapabilities": {"image": True},
                "loadSession": True,
                "sessionCapabilities": {"list": {}, "resume": {}},
            }
            self.reply(key, {"userAgent": "sandboxd/1", "protocolVersion": 1, "agentCapabilities": caps})
        elif method in ("initialized", "thread/inject_items", "session/set_model", "session/set_mode"):
            self.reply(key)
        elif method == "config/read":
            self.reply(key, {"config": {"mcp_servers": {}}})
        elif method == "model/list":
            self.reply(
                key,
                {
                    "data": [
                        {
                            "model": MODEL,
                            "displayName": "GPT-6.3-Astra",
                            "inputModalities": ["text", "image"],
                            "serviceTiers": [{"id": "priority", "name": "Fast"}],
                            "defaultReasoningEffort": "high",
                            "supportedReasoningEfforts": [
                                {"reasoningEffort": e} for e in ("low", "medium", "high", "xhigh")
                            ],
                        }
                    ]
                },
            )
        elif method == "account/read":
            self.reply(
                key,
                {
                    "account": {"type": "chatgpt", "email": "sandbox@example.invalid", "planType": "plus"},
                    "requiresOpenaiAuth": False,
                },
            )
        elif method in ("session/new", "session/resume", "session/load", "session/set_config_option"):
            self.session = p.get("sessionId") or self.session
            for option in self.options:
                if option["id"] == p.get("configId"):
                    option["currentValue"] = p.get("value")
            self.reply(key, {"sessionId": self.session, "configOptions": self.options})
        elif method in ("session/list", "thread/list"):
            self.reply(key, {"sessions": []} if self.acp else {"data": [], "nextCursor": None})
        elif method in ("thread/start", "thread/resume", "thread/read"):
            if method == "thread/read":
                requested = p.get("threadId", self.session)
            else:
                self.session = p.get("threadId") or str(uuid.uuid4())
                requested = self.session
            sandbox = {"workspace-write": "workspaceWrite", "danger-full-access": "dangerFullAccess"}
            self.reply(
                key,
                {
                    "thread": {
                        "id": requested,
                        "ephemeral": p.get("ephemeral", False),
                        "turns": [],
                        "canAcceptDirectInput": True,
                        "status": {"type": "active" if self.turn and requested == self.session else "idle"},
                    },
                    "model": p.get("model") or MODEL,
                    "modelProvider": p.get("modelProvider") or "openai",
                    "isolatedDynamicTools": p.get("isolatedDynamicTools", False),
                    "sandbox": {"type": sandbox.get(p.get("sandbox"), "readOnly")},
                },
            )
        elif method == "thread/realtime/listVoices":
            self.reply(key, {"voices": {"v3": ["marin", "cedar"]}})
        elif method == "thread/realtime/start":
            if cfg["fault"] == "404":
                self.reply(
                    key, error={"code": 404, "message": "Realtime websocket handshake failed: 404 Not Found"}
                )
            else:
                self.reply(key)
                self.notify(
                    "thread/realtime/started",
                    threadId=self.session,
                    sessionId=str(uuid.uuid4()),
                    version=p.get("version", "v3"),
                )
        elif method in ("thread/realtime/stop", "thread/realtime/appendAudio", "thread/realtime/appendText"):
            self.reply(key)
            if method.endswith("/stop"):
                self.notify("thread/realtime/closed", threadId=self.session)
        elif method in ("turn/start", "session/prompt"):
            if self.turn:
                self.reply(key, error={"code": -32600, "message": "turn already running"})
                return
            self.session = p.get("sessionId") or p.get("threadId") or self.session
            self.prompt = key
            self.turn = str(uuid.uuid4())
            self.stop = threading.Event()
            self.guidance = []
            if not self.acp:
                turn = {"id": self.turn, "status": "inProgress", "items": []}
                self.reply(key, {"turn": turn})
                self.notify("turn/started", threadId=self.session, turn=turn)
            if cfg["fault"] == "quota":
                self.finish("failed", QUOTA)
                return
            self.worker = threading.Thread(target=self.stream, args=(self.stop, self.turn, cfg), daemon=True)
            self.worker.start()
        elif method == "turn/steer":
            text = "\n".join(item.get("text", "") for item in p.get("input", []) if isinstance(item, dict))
            ok = bool(
                self.turn
                and p.get("threadId") == self.session
                and self.turn == p.get("expectedTurnId")
                and cfg["steerAccept"]
            )
            self.audit("agent.steer", method=method, text=text, accepted=ok, turnId=self.turn)
            if ok:
                self.guidance.append(text)
                self.reply(key, {"turnId": self.turn})
            else:
                self.reply(key, error={"code": -32602, "message": "Steer rejected for this turn"})
        elif method in ("turn/interrupt", "session/cancel"):
            if (
                not self.turn
                or p.get("turnId", self.turn) != self.turn
                or p.get("threadId", p.get("sessionId", self.session)) != self.session
            ):
                self.reply(key, error={"code": -32602, "message": "No matching turn"})
            else:
                self.reply(key)
                self.finish("interrupted")
        else:
            self.reply(key, error={"code": -32601, "message": "Method not found"})

    def stream(self, stop, turn, cfg):
        origin = {"threadId": self.session, "turnId": turn}
        message_id = "message-" + turn
        answer = ""
        for step in steps(cfg):
            if stop.wait(step.get("delayMs", step.get("ms", 0)) / 1000):
                return
            wait = None
            with self.lock:
                if stop.is_set():
                    return
                kind = step.get("type", step.get("kind", "delta"))
                text = str(step.get("text", step.get("delta", "")))
                method = step.get("method")
                if kind in ("wait", "sleep", "delay"):
                    continue
                if method == "item/tool/call" or kind in ("tool", "tool_call", "toolCall") or "tool" in step:
                    spec = step.get("params", step)
                    tool = spec.get("tool", spec.get("name", "memory_catalog"))
                    call = str(uuid.uuid4())
                    self.audit("agent.tool", method="item/tool/call", tool=tool, callId=call, turnId=turn)
                    if self.acp:
                        self.notify(
                            "session/update",
                            sessionId=self.session,
                            update={
                                "sessionUpdate": "tool_call",
                                "toolCallId": call,
                                "title": tool,
                                "status": "completed",
                            },
                        )
                    else:
                        wait = self.tools[call] = threading.Event()
                        self.send(
                            id=call,
                            method="item/tool/call",
                            params=dict(
                                **origin, callId=call, tool=tool, arguments=spec.get("arguments", {})
                            ),
                        )
                elif method:
                    self.notify(method, **{**origin, **step.get("params", {})})
                elif self.acp:
                    thought = kind in ("summary", "reasoning")
                    self.notify(
                        "session/update",
                        sessionId=self.session,
                        update={
                            "sessionUpdate": "agent_thought_chunk" if thought else "agent_message_chunk",
                            "content": {"type": "text", "text": text},
                        },
                    )
                elif kind in ("summary", "reasoning"):
                    item = str(uuid.uuid4())
                    self.notify(
                        "item/reasoning/summaryTextDelta", **origin, itemId=item, summaryIndex=0, delta=text
                    )
                    self.notify(
                        "item/completed", **origin, item={"type": "reasoning", "id": item, "summary": [text]}
                    )
                elif kind in ("final", "result"):
                    answer = text
                else:
                    if not answer:
                        self.notify(
                            "item/started",
                            **origin,
                            item={"type": "agentMessage", "id": message_id, "phase": "final_answer"},
                        )
                    self.notify("item/agentMessage/delta", **origin, itemId=message_id, delta=text)
                    answer += text
            if wait and not wait.wait(30):
                with self.lock:
                    if not stop.is_set():
                        self.finish("failed", {"code": -32000, "message": "Tool response timed out"})
                return
        with self.lock:
            if stop.is_set():
                return
            if not self.acp:
                if self.guidance:
                    answer += "\n" + "\n".join(self.guidance)
                self.notify(
                    "item/completed",
                    **origin,
                    item={
                        "type": "agentMessage",
                        "id": message_id,
                        "phase": "final_answer",
                        "text": answer or "Done.",
                    },
                )
            self.finish("completed")

    def run(self):
        for line in sys.stdin:
            try:
                packet = json.loads(line)
                with self.lock:
                    self.handle(packet)
            except (ValueError, TypeError, AttributeError, RecursionError):
                self.send(id=None, error={"code": -32700, "message": "Invalid JSON-RPC request"})
        if self.worker:
            self.worker.join(3)
        return 0


def one_shot(name, args, audit):
    claude = name == "claude"
    if "--input-format" in args or "--replay-user-messages" in args:
        sys.stdin.readline()
    elif not sys.stdin.isatty():
        sys.stdin.read()
    cfg = audit("agent.exec", method="exec" if name == "codex" else "prompt")
    # Failure mode may have changed while the shim waited on stdin.
    if cfg["fault"] == "crash":
        return 70
    if cfg["fault"] in ("quota", "404"):
        error = QUOTA if cfg["fault"] == "quota" else {"code": 404, "message": "404 Not Found"}
        if claude:
            write(type="result", subtype="error_during_execution", is_error=True, result=error["message"])
        elif name == "codex":
            write(type="turn.failed", error=error)
        else:
            write(status="ERROR", error=error)
        return 1
    if name == "codex" and any(arg.startswith("mcp_servers.jarvis_dream.command=") for arg in args):
        from simulators.dream_mcp import run_dream

        if cfg["fault"] == "slow":
            time.sleep(21)
        return run_dream(args, audit, write)
    if name == "codex":
        write(type="thread.started", thread_id=str(uuid.uuid4()))
        write(type="turn.started")
    answer = ""
    for step in steps(cfg):
        time.sleep(step.get("delayMs", step.get("ms", 0)) / 1000)
        kind = step.get("type", step.get("kind", "delta"))
        text = str(step.get("text", step.get("delta", "")))
        if kind in ("tool", "tool_call", "toolCall") or "tool" in step:
            tool = step.get("tool", step.get("name"))
            audit("agent.tool", tool=tool, method="tools/call")
            if name == "codex":
                write(
                    type="item.completed", item={"type": "mcp_tool_call", "tool": tool, "status": "completed"}
                )
        elif kind in ("summary", "reasoning"):
            if name == "codex":
                write(type="item.completed", item={"type": "reasoning", "text": text})
        elif kind not in ("wait", "sleep", "delay"):
            answer = text if kind in ("final", "result") else answer + text
            if name == "codex":
                write(type="item.updated", item={"id": "reply", "type": "agent_message", "text": answer})
            elif claude and "stream-json" in args:
                write(
                    type="stream_event",
                    event={
                        "type": "content_block_delta",
                        "index": 0,
                        "delta": {"type": "text_delta", "text": text},
                    },
                )
    if name == "codex":
        write(type="item.completed", item={"id": "reply", "type": "agent_message", "text": answer})
        write(type="turn.completed")
    elif claude:
        write(type="result", subtype="success", result=answer, is_error=False)
    else:
        write(status="SUCCESS", response=answer)
    return 0


def main(world, name, args):
    audit = Audit(world, name)
    cfg = audit("agent.launch", command=args[0] if args else "")
    if cfg["mode"] == "real":
        return exec_real(world, name, args)
    if cfg["fault"] == "crash":
        return 70
    if args[:1] in (["app-server"], ["acp"]):
        return RPC(audit, args[0] == "acp").run()
    if args[:1] == ["models"]:
        print("gemini-4-neon-medium\tGemini Neon (Medium)")
    elif "--version" in args or "-v" in args:
        print(f"{name} 1.0.0-sandbox")
    elif "--help" in args:
        print("auth\nstatus")
    elif args[:1] in (["login"], ["auth"]):
        write(loggedIn=True, account="sandbox@example.invalid")
    elif args[:1] == ["exec"] or "--print" in args or "-p" in args:
        return one_shot(name, args, audit)
    else:
        write(ok=True, simulated=True, agent=name)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1], sys.argv[2], sys.argv[3:]))
