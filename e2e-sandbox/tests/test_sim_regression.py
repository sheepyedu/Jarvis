"""No vendor access. Use synthetic worlds, loopback, temporary files and local shims only."""

import base64
import io
import json
import os
import shlex
import subprocess
import sys
import tempfile
import threading
import time
import unittest
from contextlib import redirect_stdout
from pathlib import Path
from unittest.mock import patch

HERE = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(HERE))
from simulators import agents, connectors, local_request, private_write, voice_bus
from simulators.control import Sandbox
from simulators.privacy_filter import PrivacyFilter, select_records


class SimRegression(unittest.TestCase):
    def setUp(self):
        base = tempfile.TemporaryDirectory(prefix="Sandbox regression ")
        self.addCleanup(base.cleanup)
        self.world = Path(base.name).resolve() / "w"
        self.world.mkdir()
        env = patch.dict(os.environ, {}, clear=False)
        env.start()
        self.addCleanup(env.stop)
        for key in list(os.environ):
            if key.startswith("JARVIS_SANDBOX"):
                del os.environ[key]

    def test_sensitive_marker_without_keywords(self):
        clear = b'{"id":"c","payload":{"sensitive":false,"body":"public"}}\n'
        wire = clear + b'{"sensitive":true,"text":"plain"}\n{"payload":{"sensitive":true}}\n'
        self.assertEqual(select_records(wire, 3, "drop_sensitive", []), ("100", clear))
        self.assertEqual(select_records(wire, 3, "allow_all", []), ("111", wire))
        for bad in [b'{"sensitive":true,"sensitive":false}\n', b'{"value":NaN}\n']:
            with self.assertRaises(ValueError):
                select_records(bad, 1, "drop_sensitive", [])

    def test_local_codex_saves_only_to_world(self):
        for name in ("codex", "local-codex", "codex-remote"):
            result = connectors.inject_local_source(self.world, name, {"text": "Synthetic"})
            path = Path(result["path"])
            base = "remote-nodes/gpu-1/codex-home" if name == "codex-remote" else ".codex"
            self.assertTrue(path.is_relative_to(self.world / "home" / base / "sessions"))
            meta, response = map(json.loads, path.read_text().splitlines())
            self.assertEqual(meta["payload"]["id"].replace("-", ""), result["id"])
            self.assertEqual(response["payload"]["content"][0]["text"], "Synthetic")
            self.assertEqual(path.stat().st_mode & 0o077, 0)

    def test_malformed_filter_config_does_not_kill_poll_loop(self):
        worker = PrivacyFilter(self.world)
        private_write(worker.folder / "config-v1.json", "[]")
        worker.start()
        try:
            time.sleep(0.2)
            self.assertTrue(worker.worker.is_alive())
            self.assertFalse(worker.status()["connected"])
            self.assertIsNotNone(worker.status()["lastError"])
        finally:
            worker.close()

    def test_app_control_in_other_world_rejected(self):
        with self.assertRaises(ValueError):
            Sandbox(self.world, self.world.parent / "tmp/app-control.json")

    def test_custom_app_manifest_does_not_bypass_world_identity(self):
        pin = self.world / "tmp/custom-control.json"
        private_write(pin, json.dumps({"port": 41414, "pid": 44, "token": "app-only"}))
        server = Sandbox(self.world, pin)
        self.addCleanup(server.close)
        healthy = {"ok": True, "bundleId": "local.jarvis.sandbox", "world": self.world.name, "pid": 44}
        for changes in ({"pid": 45}, {"world": "other"}, {"bundleId": "other"}, {"ok": False}):
            payload = json.dumps({**healthy, **changes}).encode()
            with patch("simulators.control.local_request", return_value=(200, {}, payload)) as request:
                self.assertEqual(server.app("/v1/sandbox/navigate", {"hudVisible": True})[0], 503)
                self.assertEqual(request.call_count, 1)
                self.assertEqual(request.call_args.args[-1], "/v1/sandbox/health")

    def test_explicit_sim_cannot_flip_into_real(self):
        os.environ["JARVIS_SANDBOX_AGENT_MODE"] = "sim"
        service = Sandbox(self.world)
        self.addCleanup(service.close)
        with self.assertRaises(ValueError):
            service.route("/v1/agents/mode", {"mode": "real"})
        self.assertEqual(service.cfg["mode"], "sim")

    def test_invalid_script_not_silently_completed(self):
        for step in [{"type": "dleta", "text": "typo"}, {"method": 7}, {"type": "tool", "arguments": "oops"}]:
            with self.assertRaises(ValueError):
                agents.configure(agents.DEFAULT, {"script": [step]})

    def test_tool_error_not_reported_as_success(self):
        cfg = agents.configure(agents.DEFAULT, {"script": [{"type": "tool", "tool": "test"}, "done"]})
        for bad in ({"error": {"code": 1}}, {"result": {"success": False}}, {"result": {}}):
            rpc = agents.RPC(lambda *a, **kw: cfg, acp=False)
            rows = []
            sent = threading.Event()

            def send(rows=rows, sent=sent, **event):
                rows.append(event)
                if event.get("method") == "item/tool/call":
                    sent.set()

            rpc.send = send
            rpc.handle({"id": 1, "method": "turn/start"})
            self.assertTrue(sent.wait(2))
            with rpc.lock:
                rpc.handle({"id": rows[-1]["id"], **bad})
            rpc.worker.join(2)
            self.assertFalse(rpc.worker.is_alive())
            self.assertEqual(rows[-1]["params"]["turn"]["status"], "failed")
            self.assertFalse(any(e.get("method") == "item/agentMessage/delta" for e in rows))

    def test_malformed_script_payload_returns_error_at_boundary(self):
        for bad in ({"text": 12}, {"sampleRate": 16000.0}):
            with self.assertRaises(ValueError):
                voice_bus.VoiceBus(self.world).clip("normal", **bad)

    def test_no_sim_does_not_consume_stale_manifest(self):
        private_write(self.world / "tmp/sandboxd.json", '{"url":"invalid"}')
        os.environ.update(JARVIS_SANDBOX_SIM_URL="", JARVIS_SANDBOX_SIM_TOKEN="")
        self.assertIsNone(agents.Audit(self.world, "codex").endpoint)

    def test_second_start_does_not_steal_world_or_leak_handles(self):
        server = Sandbox(self.world).start()
        self.addCleanup(server.close)
        with self.assertRaises(RuntimeError):
            server.start()
        self.assertEqual(json.loads(server.manifest_path.read_text())["token"], server.token)
        self.assertEqual(local_request(server.port, server.token, "/v1/status")[0], 200)

    @unittest.skipUnless(sys.platform == "darwin", "macOS node isolation")
    def test_daemon_and_pty_cannot_read_other_profiles(self):
        server = Sandbox(self.world).start()
        self.addCleanup(server.close)
        gpu, dev = server.remote.manifest()
        node = server.remote.nodes["gpu-1"]
        path = self.world / "home/other-file"
        private_write(path, "LOCAL_ONLY")
        for forbidden in (path, Path(dev["media"]["png"]), server.manifest_path):
            code, _, _ = local_request(gpu["port"], gpu["token"], "/v1/fs/stat", {"path": str(forbidden)})
            self.assertNotEqual(code, 200)
        self.assertEqual(
            node.call("fs/stat", {"path": gpu["media"]["png"]})["size"],
            Path(gpu["media"]["png"]).stat().st_size,
        )
        self.assertEqual(local_request(server.port, server.agent_token, "/v1/status")[0], 401)
        self.assertEqual(local_request(server.port, server.agent_token, "/v1/shutdown", {})[0], 401)
        self.assertEqual(
            local_request(server.port, server.agent_token, "/v1/agents/event", {"kind": "agent.launch"})[0],
            200,
        )
        sid = node.call("pty/start", {"cwd": gpu["cwd"], "rows": 24, "cols": 80})["session_id"]
        probe = shlex.quote(str(path))
        command = f"cat {probe}; (printf changed > {probe}); printf 'CHECK-%s\\n' ended\n"
        node.call("pty/input", {"session_id": sid, "text": command})
        deadline = time.monotonic() + 5
        while time.monotonic() < deadline:
            output = base64.b64decode(node.call("pty/output?session_id=" + sid + "&offset=0")["data"])
            if b"CHECK-ended" in output:
                break
            time.sleep(0.04)
        self.assertIn(b"CHECK-ended", output)
        self.assertNotIn(b"LOCAL_ONLY", output)
        self.assertEqual(path.read_text(), "LOCAL_ONLY")
        node.call("pty/stop", {"session_id": sid})

    def test_remote_agent_reaches_configured_script_through_scoped_token(self):
        server = Sandbox(self.world).start()
        self.addCleanup(server.close)
        _, status = server.route("/v1/status", None)
        self.assertEqual((status["pid"], status["world"]), (os.getpid(), self.world.name))
        server.route("/v1/agents/mode", {"script": ["scripted fixture"]})
        node = server.remote.nodes["gpu-1"]
        launch = node.call("agent/launch", {"agent": "codex", "operation_id": "test-live"})
        self.assertEqual(launch["verdict"], "live")
        sid = launch["session_id"]
        for seq, method in enumerate(("initialize", "thread/start", "turn/start"), start=1):
            node.call("agent/send", {"session_id": sid, "message": {"id": seq, "method": method}})
        deadline = time.monotonic() + 4
        while time.monotonic() < deadline:
            events = node.call("agent/events?session_id=" + sid)["events"]
            if any(row["event"].get("method") == "turn/completed" for row in events):
                break
            time.sleep(0.04)
        deltas = [
            row["event"]["params"]["delta"]
            for row in events
            if row["event"].get("method") == "item/agentMessage/delta"
        ]
        self.assertEqual(deltas, ["scripted fixture"])
        self.assertTrue(any(e.get("method") == "turn/start" for e in server.events))
        node.call("agent/stop", {"session_id": sid})

    def test_classification_is_source_scoped(self):
        server = Sandbox(self.world)
        self.addCleanup(server.close)
        for source, normalized in (
            ("feishu", "feishu"),
            ("wecom", "wecom"),
            ("codex", "codex"),
            ("remote-codex", "codex-remote"),
            ("notion", "notion"),
            ("gmail", "gmail"),
        ):
            _, receipt = server.route(
                "/v1/inject/message", {"source": source, "text": "private plain", "sensitive": True}
            )
            wire = (json.dumps({"id": receipt["id"], "payload": {"text": "private plain"}}) + "\n").encode()
            self.assertEqual(
                select_records(wire, 1, "drop_sensitive", [], server.filter.sensitive_ids, normalized),
                ("0", b""),
            )
            self.assertEqual(
                select_records(wire, 1, "drop_sensitive", [], server.filter.sensitive_ids, "unrelated"),
                ("1", wire),
            )

    def test_codex_sensitivity_survives_reopen(self):
        server = Sandbox(self.world)
        for source in ("codex", "remote-codex"):
            server.route("/v1/inject/message", {"source": source, "sensitive": True, "text": "test detail"})
        server.close()
        reopened = Sandbox(self.world)
        self.addCleanup(reopened.close)
        self.assertEqual(len(reopened.filter.sensitive_ids), 2)
        self.assertEqual(reopened.filter.sensitive_ids, server.filter.sensitive_ids)
        path = reopened.filter._marker_file()
        self.assertNotIn("test detail", path.read_text())
        self.assertEqual(path.stat().st_mode & 0o077, 0)

    def test_offline_recovers_without_polling_status_and_respects_overrides(self):
        server = Sandbox(self.world).start()
        self.addCleanup(server.close)
        gpu, dev = server.remote.manifest()

        def switch(action, **fields):
            code, _, _ = local_request(
                server.port, server.token, "/v1/remote/chaos", {"node": "gpu-1", "action": action, **fields}
            )
            self.assertEqual(code, 200)

        def identity(node):
            code, _, body = local_request(node["port"], node["token"], "/v1/identity")
            self.assertEqual(code, 200)
            return json.loads(body)["server_instance_id"]

        started = time.monotonic()
        switch("offline", durationSec=0.3)
        with self.assertRaises(ConnectionRefusedError):
            identity(gpu)
        self.assertEqual(identity(dev), dev["server_instance_id"])
        while True:
            try:
                restored = identity(gpu)
                break
            except ConnectionRefusedError:
                if time.monotonic() - started >= 1.5:
                    self.fail("timed offline did not restore the proxy")
                time.sleep(0.02)
        self.assertGreaterEqual(time.monotonic() - started, 0.28)
        self.assertEqual(restored, gpu["server_instance_id"])
        switch("drop", durationSec=0.2)
        switch("offline")
        time.sleep(0.3)
        with self.assertRaises(ConnectionRefusedError):
            identity(gpu)
        switch("online")
        self.assertEqual(identity(gpu), restored)
        switch("latency", latencyMs=9, durationSec=0.2)
        time.sleep(0.4)
        self.assertEqual(server.remote.status()[0]["action"], "online")

    def test_one_shot_rechecks_failure_after_reading_input(self):
        for fault in ("crash", "404", "quota"):
            cfg = agents.configure(agents.DEFAULT, {"fault": fault, "script": ["unreachable"]})
            for name in ("codex", "claude", "agy"):
                with self.subTest(fault=fault, agent=name):
                    output = io.StringIO()
                    with patch("sys.stdin", io.StringIO("test")), redirect_stdout(output):
                        code = agents.one_shot(name, [], lambda *args, cfg=cfg, **kwargs: cfg)
                    self.assertEqual(code, 70 if fault == "crash" else 1)
                    data = output.getvalue()
                    self.assertNotIn("unreachable", data)
                    if fault != "crash":
                        self.assertIn(fault, data)
                        self.assertNotIn("turn.completed", data)

    def test_cli_fault_and_recovery(self):
        server = Sandbox(self.world).start()
        self.addCleanup(server.close)
        binary = str(self.world / "tmp/shims/codex")
        for fault, rc in (("404", 1), ("crash", 70), (None, 0)):
            server.route("/v1/agents/mode", {"fault": fault, "script": ["recovered turn"]})
            proc = subprocess.run(
                [binary, "exec"], check=False, input=b"fixture", capture_output=True, timeout=4
            )
            self.assertEqual(proc.returncode, rc)
            self.assertEqual(b"turn.completed" in proc.stdout, fault is None)
            self.assertEqual(b"recovered turn" in proc.stdout, fault is None)

    def test_two_clock_updates_are_consistent(self):
        server = Sandbox(self.world)
        self.addCleanup(server.close)
        server.clock({"offsetSec": 20})
        clock = server.clock({"advanceSec": 30})
        self.assertEqual(clock["clockOffsetSec"], 50)
        for change in [{"advanceSec": True}, {"offsetSec": float("nan")}, {"iso": 2}]:
            with self.assertRaises(ValueError):
                server.clock(change)
        self.assertEqual(server.clock()["clockOffsetSec"], 50)


if __name__ == "__main__":
    unittest.main()
