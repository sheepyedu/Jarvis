"""Hermetic loopback tests. Run with unittest or pytest, using only temporary worlds."""

import base64
import hashlib
import http.client
import json
import os
import select
import socket
import subprocess
import sys
import tempfile
import threading
import time
import unittest
import uuid
import wave
from contextlib import contextmanager
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

HERE = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(HERE))
from simulators import (
    LOOPBACK,
    agents,
    local_request,
    loopback_port,
    private_write,
    voice_bus,
)
from simulators.control import Sandbox
from simulators.privacy_filter import NDJSON, PrivacyFilter, select_records


def eventually(probe, timeout=5):
    end = time.monotonic() + timeout
    while time.monotonic() < end:
        result = probe()
        if result:
            return result
        time.sleep(0.025)
    raise AssertionError("local condition timed out")


def request(port, token, route, body=None, expected=200):
    status, _, raw = local_request(port, token, route, body, timeout=4)
    if status != expected:
        raise AssertionError(f"{route} returned {status}, expected {expected}: {raw[:180]!r}")
    return json.loads(raw) if raw else None


def refuses(port):
    with socket.socket() as sock:
        sock.settimeout(0.5)
        return sock.connect_ex((LOOPBACK, port)) != 0


def exited(pid):
    try:
        os.kill(pid, 0)
        return False
    except ProcessLookupError:
        return True


class Wire:
    def __init__(self, shim, *args):
        self.proc = subprocess.Popen(
            [str(shim), *args],
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            bufsize=0,
            env={"PATH": "/usr/bin:/bin", "LANG": "en_US.UTF-8"},
        )

    def send(self, **packet):
        self.proc.stdin.write(json.dumps(packet).encode() + b"\n")

    def read(self):
        if not select.select([self.proc.stdout], [], [], 4)[0]:
            raise AssertionError("no JSON-RPC reply")
        return json.loads(self.proc.stdout.readline())

    def call(self, key, method, **params):
        self.send(id=key, method=method, params=params)
        row = self.read()
        if row.get("id") != key:
            raise AssertionError(f"unexpected response {row}")
        return row

    def close(self):
        self.proc.stdin.close()
        try:
            self.proc.wait(timeout=4)
        except subprocess.TimeoutExpired:
            self.proc.kill()
            self.proc.wait()
            raise
        finally:
            self.proc.stdout.close()


class TestFabric(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        temp = tempfile.TemporaryDirectory(prefix="Oddot 模拟 ")
        cls.addClassCleanup(temp.cleanup)
        cls.world = Path(temp.name).resolve()
        cls.server = Sandbox(cls.world).start()
        cls.addClassCleanup(cls.server.close)
        cls.shims = cls.world / "tmp/shims"
        cls.nodes = cls.server.manifest["subsystems"]["remote_nodes"]

    def setUp(self):
        self.api("/agents/mode", agents.DEFAULT)
        self.api("/remote/chaos", {"node": "all", "action": "online"})

    def api(self, path, data=None, expected=200):
        return request(self.server.port, self.server.token, "/v1" + path, data, expected)

    def agent(self, name="codex"):
        args = ("app-server", "--listen", "stdio://") if name == "codex" else ("acp", "--stdio")
        wire = Wire(self.shims / name, *args)
        self.addCleanup(wire.close)
        return wire

    def test_codex_rpc_dynamic_tool_and_live_steering(self):
        self.api(
            "/agents/mode",
            {
                "script": [
                    {"type": "reasoning", "text": "Check scope"},
                    {"type": "tool", "tool": "memory_catalog", "arguments": {"limit": 3}},
                    "Ready",
                    ".",
                ]
            },
        )
        cli = self.agent()
        self.assertIn("result", cli.call(1, "initialize", clientInfo={"name": "oddot_mac"}))
        cli.send(method="initialized")
        self.assertIn("config", cli.call(2, "config/read")["result"])
        start = cli.call(
            3,
            "thread/start",
            ephemeral=True,
            modelProvider="openai",
            model="test",
            isolatedDynamicTools=True,
            sandbox="read-only",
        )["result"]
        self.assertEqual(
            (start["model"], start["modelProvider"], start["sandbox"]["type"], start["isolatedDynamicTools"]),
            ("test", "openai", "readOnly", True),
        )
        tid = start["thread"]["id"]
        turn = cli.call(4, "turn/start", threadId=tid, input=[{"type": "text", "text": "hi"}])["result"][
            "turn"
        ]["id"]
        self.assertEqual(cli.read()["method"], "turn/started")
        self.assertEqual(cli.read()["method"], "item/reasoning/summaryTextDelta")
        self.assertEqual(cli.read()["params"]["item"]["summary"], ["Check scope"])
        invocation = cli.read()
        self.assertEqual(invocation["method"], "item/tool/call")
        self.assertEqual(invocation["params"]["arguments"], {"limit": 3})
        self.assertEqual(invocation["params"]["turnId"], turn)
        for i, accepted in enumerate((True, False)):
            self.api("/agents/mode", {"steerAccept": accepted})
            reply = cli.call(
                5 + i,
                "turn/steer",
                threadId=tid,
                expectedTurnId=turn,
                input=[{"type": "text", "text": f"引导{i}"}],
            )
            if accepted:
                self.assertEqual(reply["result"], {"turnId": turn})
            else:
                self.assertIn("error", reply)
        cli.send(id=invocation["id"], result={"success": True, "contentItems": []})
        self.assertEqual(cli.read()["method"], "item/started")
        self.assertEqual([cli.read()["params"]["delta"] for _ in range(2)], ["Ready", "."])
        self.assertEqual(cli.read()["params"]["item"]["text"], "Ready.\n引导0")
        self.assertEqual(cli.read()["params"]["turn"]["status"], "completed")
        events = self.api("/events")["events"]
        steers = [
            (e["text"], e["accepted"]) for e in events if e["kind"] == "agent.steer" and e["turnId"] == turn
        ]
        self.assertEqual(steers, [("引导0", True), ("引导1", False)])
        self.assertTrue(any(e.get("tool") == "memory_catalog" for e in events))
        self.assertTrue(any(e.get("method") == "config/read" for e in events))

    def test_realtime_faults_and_interrupt(self):
        cli = self.agent()
        tid = cli.call(1, "thread/start")["result"]["thread"]["id"]
        self.assertIn("result", cli.call(2, "thread/realtime/start", threadId=tid))
        self.assertEqual(cli.read()["method"], "thread/realtime/started")
        self.api("/agents/mode", {"fault": "404"})
        self.assertEqual(cli.call(3, "thread/realtime/start", threadId=tid)["error"]["code"], 404)
        self.api("/agents/mode", {"fault": "slow"})
        turn = cli.call(4, "turn/start", threadId=tid)["result"]["turn"]["id"]
        self.assertEqual(cli.read()["method"], "turn/started")
        self.assertIn("result", cli.call(5, "turn/interrupt", threadId=tid, turnId=turn))
        self.assertEqual(cli.read()["params"]["turn"]["status"], "interrupted")
        self.api("/agents/mode", {"fault": "quota"})
        cli.call(6, "turn/start", threadId=tid)
        self.assertEqual(cli.read()["method"], "turn/started")
        failed = cli.read()["params"]["turn"]
        self.assertEqual(failed["status"], "failed")
        self.assertIn("quota", failed["error"]["message"])
        self.api("/agents/mode", {"fault": "crash"})
        self.assertEqual(self.agent().proc.wait(timeout=4), 70)

    def test_acp_dsh_and_antigravity(self):
        self.api("/agents/mode", {"script": ["Hello"]})
        for agent in ("dsh", "agy", "orca"):
            cli = self.agent(agent)
            caps = cli.call(1, "initialize", protocolVersion=1)["result"]["agentCapabilities"]
            self.assertTrue(caps["promptCapabilities"]["image"])
            session = cli.call(2, "session/new")["result"]
            self.assertTrue(uuid.UUID(session["sessionId"]))
            cfg = cli.call(3, "session/set_config_option", configId="reasoning_effort", value="low")
            self.assertEqual(cfg["result"]["configOptions"][1]["currentValue"], "low")
            cli.send(id=4, method="session/prompt", params={"sessionId": session["sessionId"], "prompt": []})
            self.assertEqual(cli.read()["params"]["update"]["content"]["text"], "Hello")
            self.assertEqual(cli.read()["result"]["stopReason"], "end_turn")

    def test_exec_claude_and_real_path_without_external_cli(self):
        self.api("/agents/mode", {"script": ["one", "two"]})
        for name, args in (
            ("codex", ["exec", "--json", "-"]),
            ("claude", ["--print", "--output-format", "stream-json"]),
        ):
            result = subprocess.run(
                [self.shims / name, *args], input=b"test", capture_output=True, check=True, timeout=5
            )
            events = [json.loads(line) for line in result.stdout.splitlines()]
            if name == "codex":
                self.assertEqual(events[-2]["item"]["text"], "onetwo")
                self.assertEqual(events[-1]["type"], "turn.completed")
            else:
                self.assertEqual(events[-1]["result"], "onetwo")
                self.assertEqual(events[0]["type"], "stream_event")
        # The only other binary on PATH is a harmless test recorder.
        target = self.world / "tmp/fake real/codex"
        private_write(target, '#!/bin/sh\nprintf "%s\\n" "$@" "$PATH"\n', 0o700)
        self.api("/agents/mode", {"mode": "real"})
        out = subprocess.check_output(
            [self.shims / "codex", "exec", "some text"],
            env={"PATH": f"{self.shims}:{target.parent}"},
            timeout=5,
            text=True,
        )
        self.assertEqual(out.splitlines(), ["exec", "some text", str(target.parent)])

    def test_connectors_and_injection(self):
        def hub(route, body=None, token="unused", expected=200):
            return request(self.server.hub.port, token, route, body, expected)

        self.assertTrue(hub("/open-apis/auth/v3/tenant_access_token/internal", {})["tenant_access_token"])
        chat = hub("/open-apis/im/v1/chats")["data"]["items"][0]["chat_id"]
        self.assertTrue(hub(f"/feishu/chats/{chat}/threads")["data"]["items"])
        marker = "绝密 PRIVATE_" + uuid.uuid4().hex
        payload = {"text": marker, "sender": "Ada", "title": "Task A", "sensitive": True}
        receipt = self.api("/inject/message", {"source": "feishu", **payload})
        row = hub("/feishu/im/v1/messages/" + receipt["id"])["data"]["items"][0]
        self.assertEqual(json.loads(row["body"]["content"])["text"], marker)
        self.assertEqual(row["chat_id"], chat)
        feed = hub("/feishu/im/v1/messages?container_id_type=thread&container_id=omt_sandbox&page_size=1")[
            "data"
        ]
        self.assertTrue(feed["has_more"])
        receipt = self.api("/inject/message", {"source": "wecom", **payload})
        hub("/wecom/sync", expected=401)
        qr = hub("/wecom/qr/create", {})
        token = hub("/wecom/qr/confirm", {"qr_id": qr["qr_id"]})["token"]
        hub("/wecom/qr/confirm", {"qr_id": qr["qr_id"]}, expected=401)
        sync = hub("/wecom/sync", token=token)
        self.assertEqual(sync["tasks"][0]["todo_id"], receipt["id"])
        self.assertEqual(sync["tasks"][0]["title"], "Task A")
        self.assertTrue(all(sync[k] for k in ("calendar", "meetings", "docs", "bot_sessions")))
        self.assertNotIn(marker, json.dumps(sync, ensure_ascii=False))
        self.assertNotIn(marker, json.dumps(self.api("/events"), ensure_ascii=False))
        for source in ("wechat", "recording", "remote-codex"):
            result = self.api("/inject/message", {"source": source, **payload})
            path = Path(result["path"]).resolve()
            self.assertTrue(path.is_relative_to(self.world / "home"))
            self.assertIn(marker, path.read_text())
        self.api("/inject/message", {"source": "remote-codex", "node": "../../escape"}, 400)

    def test_notion_gmail_github_and_release(self):
        def hub(route, body=None):
            return request(self.server.hub.port, "", route, body)

        page = hub("/notion/v1/search", {})["results"][0]["id"]
        msg = "Synthetic revision"
        self.api(
            "/inject/message",
            {"source": "notion", "page_id": page, "text": msg, "fault": "truncated_revision"},
        )
        data = hub(f"/v1/pages/{page}/markdown")
        self.assertTrue(data["truncated"])
        self.assertNotEqual(data["markdown"], msg)
        self.assertEqual(len(hub(f"/v1/pages/{page}/revisions")["results"]), 2)
        self.assertTrue(hub(f"/v1/blocks/{page}/children")["truncated"])
        key = self.api("/inject/message", {"source": "gmail", "text": msg})["id"]
        self.assertEqual(hub("/gmail/v1/users/me/messages")["messages"][0]["id"], key)
        self.assertIn(msg.encode(), base64.urlsafe_b64decode(hub("/gmail/messages/" + key)["raw"]))
        self.assertTrue(hub("/github/repos/sandbox/oddot/issues"))
        self.assertTrue(hub("/github/graphql", {})["data"]["node"]["pullRequests"]["nodes"])
        signed, unsigned = hub("/release/signed/manifest.json"), hub("/release/unsigned/manifest.json")
        self.assertNotIn("signature", unsigned)
        self.assertEqual(len(base64.b64decode(signed["signature"])), 64)
        self.assertEqual(len(base64.b64decode(hub("/release/public-key")["publicKey"])), 32)
        meta = json.loads(base64.b64decode(signed["payload"]))
        self.assertEqual(meta["bundleID"], "local.oddot.desktop")
        self.assertEqual(meta["archive"], f"Oddot-{meta['build']}.zip")
        _, _, raw = local_request(self.server.hub.port, "", "/release/" + meta["archive"])
        self.assertEqual((meta["bytes"], meta["sha256"]), (len(raw), hashlib.sha256(raw).hexdigest()))

    def test_daemon_identity_history_and_media_ranges(self):
        self.assertEqual({n["name"] for n in self.nodes}, {"gpu-1", "dev-1"})
        bindings = set()
        for node in self.nodes:
            port, token = node["port"], node["token"]
            request(port, "wrong", "/v1/identity", expected=401)
            ident = request(port, token, "/v1/identity")
            self.assertEqual(ident["host_id"], node["name"])
            self.assertEqual(ident["pid"], node["pid"])
            scan = request(port, token, "/v1/codex/scan", {"codex_home": "$CODEX_HOME"})
            self.assertEqual(scan["resolved_dir"], node["codex_home"])
            self.assertEqual(
                {Path(item["remote_path"]).suffix for item in scan["files"]}, {".wav", ".mp4", ".png"}
            )
            bindings.add(scan["binding"])
            thread = scan["threads"][0]["id"]
            history = request(
                port,
                token,
                "/v1/codex/messages",
                {"codex_dir": "$CODEX_HOME", "binding": scan["binding"], "thread_id": thread},
            )
            self.assertTrue(history["messages"][0]["text"])
            for ext, filename in node["media"].items():
                raw = Path(filename).read_bytes()
                self.assertIn("样例 ", filename)
                stat = request(port, token, "/v1/fs/stat", {"path": filename})
                self.assertEqual(stat["size"], len(raw))
                chunk = request(
                    port, token, "/v1/fs/read_chunk", {"path": filename, "offset": 12, "length": 84}
                )
                self.assertEqual(base64.b64decode(chunk["data_b64"]), raw[12:96], ext)
                self.assertEqual(chunk["eof"], len(raw) <= 96)
        self.assertEqual(len(bindings), 2)

    def test_chaos_disconnect_live_socket_latency_and_recovery(self):
        gpu, dev = self.nodes
        port, token = gpu["port"], gpu["token"]
        with socket.create_connection((LOOPBACK, port), timeout=2) as sock:
            sock.sendall(b"GET /v1/identity HTTP/1.1\r\n")
            eventually(lambda: self.server.remote.status()[0]["connections"])
            self.api("/remote/chaos", {"node": "gpu-1", "action": "drop", "durationSec": 0.35})
            self.assertEqual(sock.recv(1), b"")
            self.assertTrue(refuses(port))
            self.assertEqual(request(dev["port"], dev["token"], "/v1/identity")["host_id"], "dev-1")
        eventually(lambda: self.server.remote.status()[0]["action"] == "online")
        self.assertEqual(
            request(port, token, "/v1/identity")["server_instance_id"], gpu["server_instance_id"]
        )
        self.api("/remote/chaos", {"node": "gpu-1", "action": "latency", "latencyMs": 55})
        start = time.monotonic()
        request(port, token, "/v1/status")
        self.assertGreaterEqual(time.monotonic() - start, 0.10)
        self.api("/remote/chaos", {"node": "all", "action": "offline"})
        self.assertTrue(all(refuses(n["port"]) for n in self.nodes))
        self.api("/remote/chaos", {"node": "all", "action": "online"})
        self.assertEqual(request(port, token, "/v1/identity")["host_id"], "gpu-1")

    def test_rest_validation_auth_dashboard_and_clock(self):
        port = self.server.port
        status, headers, data = local_request(port, "", "/")
        self.assertEqual(status, 200)
        self.assertIn("text/html", headers["Content-Type"])
        for label in (
            "Remote cluster",
            "Privacy filter",
            "Voice bus",
            "Clock",
            "Event log",
            "Agents",
            "Connectors",
        ):
            self.assertIn(label.encode(), data)
        self.assertNotIn(self.server.token.encode(), data)
        self.assertNotIn(b"https://", data)
        self.assertEqual(
            local_request(port, self.server.token, "/", headers={"Origin": "https://example.invalid"})[0], 403
        )
        for route in (
            "status",
            "events",
            "inject/message",
            "agents/mode",
            "remote/chaos",
            "filter/mode",
            "voice/clip",
            "shutdown",
        ):
            request(port, "denied", "/v1/" + route, None if route in ("status", "events") else {}, 401)
        self.api("/nope", expected=404)
        for route, body in (
            ("/agents/mode", {"fault": "oops"}),
            ("/filter/mode", {"mode": "bad"}),
            ("/inject/message", {"source": "bad"}),
            ("/voice/clip", {"scenario": "../"}),
            ("/remote/chaos", {"node": "all", "action": "latency", "latencyMs": -5}),
        ):
            self.api(route, body, 400)
        self.assertEqual(self.api("/filter/mode", {"mode": "offline"})["connected"], False)
        self.assertEqual(self.api("/clock", {"offsetSec": 45})["clockOffsetSec"], 45)
        self.assertEqual(self.api("/clock", {"advanceSec": 3})["clockOffsetSec"], 48)
        self.assertEqual(self.api("/clock", {"reset": True})["clockOffsetSec"], 0)
        self.assertTrue(self.api("/status")["ok"])
        self.assertTrue(Path(self.api("/voice/clip", {"scenario": "normal"})["path"]).is_file())
        with self.assertRaises(BlockingIOError):
            Sandbox(self.world).start()
        self.assertEqual(json.loads(self.server.manifest_path.read_bytes())["token"], self.server.token)


@contextmanager
def local_server(handler):
    with ThreadingHTTPServer((LOOPBACK, 0), handler) as httpd:
        worker = threading.Thread(target=httpd.serve_forever, args=(0.05,), daemon=True)
        worker.start()
        try:
            yield httpd
        finally:
            httpd.shutdown()
            worker.join()


class Gateway(BaseHTTPRequestHandler):
    """A single pending lease. Assert headers and content independently of the worker."""

    def log_message(self, *args):
        pass

    def send_body(self, code, data=b"", headers=None):
        self.send_response(code)
        self.send_header("Content-Length", str(len(data)))
        for key, value in (headers or {}).items():
            self.send_header(key, value)
        self.end_headers()
        self.wfile.write(data)

    def do_GET(self):
        server = self.server
        if (
            self.path != "/v1/filter/batches/next"
            or self.headers["Authorization"] != "Bearer " + server.token
        ):
            self.send_body(401)
            return
        server.polls += 1
        with server.lock:
            pending = server.pending
            if not pending or pending["leased"]:
                self.send_body(204)
                return
            pending["leased"] = True
        self.send_body(
            200,
            pending["body"],
            {
                "X-Batch": pending["id"],
                "X-Lease": "lease",
                "X-Policy": "p2",
                "X-Count": "2",
                "X-Source": "feishu",
                "X-Scope": "demo",
                "Content-Type": NDJSON,
            },
        )

    def do_POST(self):
        server = self.server
        body = self.rfile.read(int(self.headers["Content-Length"]))
        if self.path == "/internal/filter/submit" and self.headers["Authorization"] == "Bearer internal":
            batch = {"id": uuid.uuid4().hex, "body": body, "event": threading.Event(), "leased": False}
            with server.lock:
                server.pending = batch
            ready = batch["event"].wait(0.55)
            with server.lock:
                server.pending = None
            if not ready:
                self.send_body(504)
            else:
                self.send_body(200, batch["result"], {"X-Keep": batch["keep"]})
            return
        with server.lock:
            batch = server.pending
            if (
                not batch
                or self.path != "/v1/filter/batches/" + batch["id"] + "/result"
                or self.headers["Authorization"] != "Bearer " + server.token
                or self.headers["X-Lease"] != "lease"
                or self.headers["X-Policy"] != "p2"
                or self.headers["Content-Type"] != NDJSON
            ):
                self.send_body(409)
                return
            mask = self.headers["X-Keep"]
            expected = b"".join(
                line for bit, line in zip(mask, batch["body"].splitlines(keepends=True)) if bit == "1"
            )
            if mask not in ("00", "01", "10", "11") or expected != body:
                self.send_body(422)
                return
            batch.update(keep=mask, result=body)
            batch["event"].set()
            self.send_body(200, b'{"ok":true,"replayed":false}')


class TestFilter(unittest.TestCase):
    def test_exact_subset_drop_all_offline_timeout_and_recovery(self):
        with tempfile.TemporaryDirectory() as world, local_server(Gateway) as gate:
            gate.pending, gate.token, gate.lock, gate.polls = None, "client", threading.Lock(), 0
            folder = Path(world) / "home/Library/Application Support/Oddot/filter"
            private_write(folder / "client.token", gate.token)
            private_write(folder / "config-v1.json", json.dumps({"enabled": True, "port": gate.server_port}))
            worker = PrivacyFilter(world).start()
            public = b'{ "text" : "hello", "id":1 }\n'
            private = b'{"text":"\\u5de5\\u8d44","id":2}\n'
            raw = public + private

            def submit():
                return local_request(gate.server_port, "internal", "/internal/filter/submit", raw)

            try:
                for mode, mask, expected in (
                    ("drop_sensitive", "10", public),
                    ("drop_all", "00", b""),
                    ("allow_all", "11", raw),
                ):
                    worker.configure(mode)
                    code, headers, body = submit()
                    self.assertEqual((code, headers.get("X-Keep"), body), (200, mask, expected))
                worker.configure("offline")
                time.sleep(0.15)
                total = gate.polls
                self.assertEqual(submit()[0], 504)
                self.assertEqual(gate.polls, total)
                worker.configure("timeout_504")
                self.assertEqual(submit()[0], 504)
                self.assertEqual(worker.status()["leases_withheld"], 1)
                gate.token = "rotated"
                private_write(folder / "client.token", gate.token)
                worker.configure("drop_sensitive", ["HELLO"])
                code, headers, body = submit()
                self.assertEqual((code, headers["X-Keep"], body), (200, "01", private))
                self.assertEqual(
                    worker.status()["counters"],
                    {"batches_processed": 4, "records_in": 8, "records_kept": 4, "records_dropped": 4},
                )
            finally:
                worker.close()
            self.assertFalse(worker.worker.is_alive())

    def test_invalid_lease_and_external_url_rejected(self):
        for wire in (b"{}", b"{}\n{}\n", b"{bad}\n"):
            with self.assertRaises(ValueError):
                select_records(wire, 1, "allow_all", [])
        for url in ("https://example.invalid", "http://127.0.0.1:99@other:88", "http://localhost:80"):
            with self.assertRaises(ValueError):
                PrivacyFilter(url=url, token="bad")


class TestVoice(unittest.TestCase):
    def test_all_wav_durations_determinism_vad_and_metadata(self):
        with tempfile.TemporaryDirectory() as root:
            bus = voice_bus.VoiceBus(root)
            durations = {
                "normal": 2400,
                "mid_pause": 4100,
                "noise_knock": 1264,
                "echo": 2400,
                "stop_cmd": 1584,
                "steer_followup": 2256,
            }
            for scenario, millis in durations.items():
                clip = bus.clip(scenario, sampleRate=24000)
                self.assertEqual(clip["durationSec"], millis / 1000)
                for rate in (16000, 24000):
                    meta = clip["files"][str(rate)]
                    with wave.open(meta["path"]) as audio:
                        self.assertEqual(
                            (audio.getframerate(), audio.getsampwidth(), audio.getnchannels()), (rate, 2, 1)
                        )
                        self.assertEqual(audio.getnframes(), millis * rate // 1000)
                        data = audio.readframes(audio.getnframes())
                    self.assertEqual(data, Path(meta["pcmPath"]).read_bytes())
                    self.assertEqual(data, voice_bus.pcm(scenario, rate))
                    self.assertFalse(any(data[-int(1.2 * rate) * 2 :]))
                    if scenario == "mid_pause":
                        self.assertFalse(any(data[2 * rate : 38 * rate // 10]))
                    events = voice_bus.mock_vad(data, rate, clip["playback"])
                    self.assertEqual(len(events), 0 if scenario in ("noise_knock", "echo") else 2)
                if scenario == "stop_cmd":
                    self.assertTrue(clip["events"][-1]["interruption"])
                    self.assertNotIn("playback_id", clip["events"][-1])
                if scenario == "steer_followup":
                    self.assertEqual(clip["events"][-1]["text"], voice_bus.TEXT[scenario])
                if scenario == "echo":
                    self.assertTrue(clip["playback"])

    def test_installed_local_voice_when_available(self):
        with tempfile.TemporaryDirectory() as root:
            clip = voice_bus.VoiceBus(root).clip("normal")
            report = voice_bus.smoke_local_voice(clip)
            if not report["available"]:
                self.assertFalse(
                    (Path.home() / "Library/Application Support/Oddot/voice/local/venv/bin/python").is_file()
                    and (Path.home() / "Library/Application Support/Oddot/voice/local/models").is_dir()
                )
                return
            self.assertEqual(report["events"][:1], ["ready"])
            self.assertIn("reset", report["events"])
            self.assertEqual(report["events"][-1], "finished")
            self.assertEqual(report["mic16kBytes"], 76800)
            self.assertGreater(report["speaker24kBytes"], 6000)


class AppStub(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def handle_api(self):
        if self.headers["Authorization"] != "Bearer app-only":
            self.send_error(401)
            return
        payload = json.loads(self.rfile.read(int(self.headers.get("Content-Length", 0))) or b"{}")
        result = {"route": self.path, "payload": payload, "clockOffsetSec": 120}
        if self.path == "/v1/sandbox/health":
            result = {"ok": True, "bundleId": "local.oddot.sandbox", "pid": os.getpid(), "world": self.server.world}
        raw = json.dumps(result).encode()
        self.send_response(200)
        self.send_header("Content-Length", str(len(raw)))
        self.end_headers()
        self.wfile.write(raw)

    do_POST = do_GET = handle_api


class TestLifecycle(unittest.TestCase):
    def test_embedded_shutdown_and_local_source_boundary(self):
        with tempfile.TemporaryDirectory() as root:
            world = Path(root) / "world"
            other = Path(root) / "outside"
            private_write(other, "must not change")
            service = Sandbox(world).start()
            try:
                for source, name in (
                    ("wechat", "wechat/messages.jsonl"),
                    ("recording", "just-press-record/recordings.jsonl"),
                ):
                    target = world / "home/Library/Application Support/Oddot" / name
                    target.parent.mkdir(parents=True, exist_ok=True)
                    if source == "wechat":
                        target.symlink_to(other)
                    else:
                        os.link(other, target)
                    request(
                        service.port,
                        service.token,
                        "/v1/inject/message",
                        {"source": source, "text": "denied"},
                        400,
                    )
                    self.assertEqual(other.read_text(), "must not change")
                request(service.port, service.token, "/v1/shutdown", {})
                eventually(lambda: not service.manifest_path.exists())
                self.assertTrue(refuses(service.port))
                self.assertFalse(service.filter.worker.is_alive())
                self.assertTrue(all(n.process.poll() is not None for n in service.remote.nodes.values()))
            finally:
                service.close()

    def test_cli_shutdown_sigterm_and_detached_owner_cleanup(self):
        for term in (False, True):
            with (
                self.subTest(sigterm=term),
                tempfile.TemporaryDirectory() as root,
                local_server(AppStub) as app,
            ):
                world = Path(root).resolve()
                app.world = world.name
                app_pin = world / "tmp/custom-control.json"
                private_write(
                    app_pin, json.dumps({"port": app.server_port, "token": "app-only", "pid": os.getpid()})
                )
                cmd = [
                    sys.executable,
                    "-B",
                    str(HERE / "simulators/control.py"),
                    "--world-dir" if term else "--world",
                    str(world),
                    "--app-control-file",
                    str(app_pin),
                    "--port",
                    "0",
                ]
                env = {
                    "HOME": str(world / "home"),
                    "TMPDIR": str(world / "tmp"),
                    "PATH": "/usr/bin:/bin",
                    "PYTHONDONTWRITEBYTECODE": "1",
                    "LANG": "en_US.UTF-8",
                }
                manifest = world / "tmp/sandboxd.json"
                with subprocess.Popen(cmd, cwd=world, env=env, stdout=subprocess.DEVNULL) as proc:
                    try:
                        eventually(manifest.is_file, timeout=12)
                        pin = json.loads(manifest.read_bytes())
                        self.assertEqual(pin["pid"], proc.pid)
                        self.assertEqual(manifest.stat().st_mode & 0o777, 0o600)
                        port, token, systems = pin["port"], pin["token"], pin["subsystems"]
                        self.assertEqual(loopback_port(pin["url"]), port)
                        nodes = systems["remote_nodes"]
                        ports = [port, loopback_port(systems["connectors_url"]), *(n["port"] for n in nodes)]
                        ports.extend(
                            json.loads(p.read_bytes())["port"]
                            for p in (world / "tmp/remote").rglob("daemon.json")
                        )
                        self.assertEqual(len(set(ports)), 6)
                        pids = [n["pid"] for n in nodes]
                        self.assertEqual(request(port, token, "/v1/status")["clock"]["clockOffsetSec"], 120)
                        body = {"hudVisible": True}
                        reply = request(port, token, "/v1/sandbox/navigate", body)
                        self.assertEqual(reply["payload"], body)
                        self.assertEqual(
                            request(port, token, "/v1/clock", {"reset": True})["route"], "/v1/sandbox/clock"
                        )
                        self.assertTrue(
                            all(
                                os.access(Path(systems["agent_shim_dir"]) / name, os.X_OK)
                                for name in ("codex", "claude", "dsh", "orca")
                            )
                        )
                        gpu = nodes[0]

                        def remote(route, data=None, gpu=gpu):
                            return request(gpu["port"], gpu["token"], "/v1/" + route, data)

                        session = remote("agent/launch", {"agent": "codex", "operation_id": uuid.uuid4().hex})
                        pids.append(session["pid"])
                        sid = session["session_id"]
                        remote(
                            "agent/send", {"session_id": sid, "message": {"id": 1, "method": "initialize"}}
                        )
                        route = "agent/events?session_id=" + sid
                        events = eventually(lambda route=route: remote(route)["events"])
                        self.assertIn("result", events[0]["event"])
                        sse = http.client.HTTPConnection(LOOPBACK, gpu["port"], timeout=3)
                        try:
                            sse.request(
                                "GET",
                                "/v1/" + route + "&stream=1",
                                headers={
                                    "Authorization": "Bearer " + gpu["token"],
                                    "Accept": "text/event-stream",
                                },
                            )
                            with sse.getresponse() as response:
                                self.assertEqual(response.status, 200)
                                request(port, token, "/v1/remote/chaos", {"node": "all", "action": "offline"})
                                self.assertIn(b"data:", response.read())
                        finally:
                            sse.close()
                        if term:
                            proc.terminate()
                        else:
                            self.assertTrue(request(port, token, "/v1/shutdown", {})["ok"])
                        self.assertEqual(proc.wait(timeout=12), 0)
                        self.assertFalse(manifest.exists())
                        self.assertTrue(all(refuses(p) for p in ports))
                        eventually(lambda pids=pids: all(exited(pid) for pid in pids))
                    finally:
                        if proc.poll() is None:
                            proc.terminate()
                            proc.wait(timeout=12)


if __name__ == "__main__":
    unittest.main()
