"""Isolated deployment, upgrade, session and peer integration checks. No external SSH or models."""

import base64
import concurrent.futures
import http.client
import http.server
import json
import os
import shlex
import signal
import sqlite3
import subprocess
import sys
import tempfile
import threading
import time
from contextlib import closing
from pathlib import Path
from unittest.mock import patch

HERE = Path(__file__).resolve().parents[1] / "Resources/JarvisRemote"
sys.path.insert(0, str(HERE))
sys.dont_write_bytecode = True
import deploy
import peer_mcp


def wait_for(fn, timeout=7):
    end = time.monotonic() + timeout
    while time.monotonic() < end:
        result = fn()
        if result:
            return result
        time.sleep(0.05)
    raise AssertionError("timeout waiting for " + repr(fn))


def check_peer():
    received = []

    class Bridge(http.server.BaseHTTPRequestHandler):
        def log_message(self, *args):
            pass

        def do_POST(self):
            body = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
            received.append((self.headers["Authorization"], body))
            self.send_response(200)
            self.end_headers()
            self.wfile.write(b'{"receipt":"done"}')

    with http.server.HTTPServer(("127.0.0.1", 0), Bridge) as bridge:
        threading.Thread(target=bridge.serve_forever, daemon=True).start()
        url = f"http://127.0.0.1:{bridge.server_port}/v1/team"
        env = dict(zip(peer_mcp.ENV_KEYS, [url, "local-peer-token", "g1", "member1"]))
        requests = [{"method": "initialize"}, {"method": "tools/list"}]
        for name, args in [
            ("jarvis_team", {"action": "list"}),
            ("doc_read", {"target": "doc"}),
            ("jarvis_team", {"action": "memory_search"}),
            ("memory_search", {}),
            ("doc_list", {"group_id": "g2"}),
            ("doc_list", {"path": "/etc/passwd"}),
            ("jarvis_team", {"action": "runtime"}),
            ("doc_read", {"target": "doc", "jarvis_session_id": "other"}),
        ]:
            requests.append(
                {"method": "tools/call", "params": {"name": name, "arguments": args}}
            )
        data = "".join(
            json.dumps(dict(r, id=i, jsonrpc="2.0")) + "\n"
            for i, r in enumerate(requests)
        )
        output = subprocess.check_output(
            [sys.executable, "-I", "-B", str(HERE / "peer_mcp.py")],
            env=env,
            input=data.encode(),
        )
        replies = [json.loads(line) for line in output.splitlines()]
        assert {t["name"] for t in replies[1]["result"]["tools"]} == {
            "jarvis_team",
            "doc_list",
            "doc_read",
            "doc_update",
            "doc_ack",
        }
        assert (
            len(received) == 2
            and len(replies) == len(requests)
            and all("error" in r for r in replies[4:])
        )
        assert all(
            token == "Bearer local-peer-token"
            and b["group_id"] == "g1"
            and b["jarvis_session_id"] == "member1"
            for token, b in received
        )
        for bad in (
            "https://example.org",
            "http://127.0.0.1@localhost:1234/",
            "http://127.0.0.1:1/?path=evil",
        ):
            try:
                peer_mcp.scope(dict(env, JARVIS_PEER_BRIDGE_URL=bad))
            except ValueError:
                continue
            raise AssertionError("unsafe bridge accepted")
        bridge.shutdown()
    print("PASS peer stdio MCP, exact five tools, loopback bearer and scope isolation")


def check_legacy_status():
    requests = []

    class Legacy(http.server.BaseHTTPRequestHandler):
        def log_message(self, *args):
            pass

        def do_GET(self):
            requests.append(self.path)
            if self.headers.get("Authorization") != "Bearer test-legacy":
                return self.send_error(401)
            if self.path == "/v1/status":
                return self.send_error(self.server.status_code)
            self.send_response(200)
            self.end_headers()
            self.wfile.write(
                b'{"sessions":[{"verdict":"live"},{"verdict":"exited"},{"verdict":"unverifiable"}]}'
            )

    with http.server.HTTPServer(("127.0.0.1", 0), Legacy) as server:
        server.status_code = 404
        threading.Thread(target=server.serve_forever, daemon=True).start()
        pin = {"port": server.server_port, "auth_token": "test-legacy"}
        try:
            assert deploy.incumbent_live_sessions(pin) == 2
            assert requests == ["/v1/status", "/v1/agent/list", "/v1/pty/list"]
            requests.clear()
            server.status_code = 503
            try:
                deploy.incumbent_live_sessions(pin)
            except RuntimeError as exc:
                assert str(exc) == "incumbent_status_refused"
            else:
                raise AssertionError("status failure treated as idle")
            assert requests == ["/v1/status"]
        finally:
            server.shutdown()
    print(
        "PASS authenticated legacy list fallback on 404 only, fail closed on status errors"
    )


def check_history(state, call, sid):
    # The owner has exited. Seed its real SQLite journal without racing writes.
    url = "agent/events?session_id=" + sid
    single = "agent/event?session_id=" + sid + "&seq="
    markers = (
        {"method": "turn/started", "params": {"turn": {}}},
        {"type": "user", "message": {"role": "user", "content": "question"}},
        {
            "method": "session/update",
            "params": {"update": {"sessionUpdate": "user_message_chunk"}},
        },
    )

    def payload(n):
        event = markers[(n // 10) % 3] if n % 10 == 1 else {"text": "a" * 1800}
        return json.dumps(event).encode()

    def seqs(page):
        return [r["seq"] for r in page["events"]]

    with closing(sqlite3.connect(state / "sessions.sqlite3")) as db:
        with db:
            db.execute("DELETE FROM events WHERE session_id=?", (sid,))
            db.executemany(
                "INSERT INTO events VALUES(?,?,?)",
                ((sid, n, payload(n)) for n in range(1, 601)),
            )
        recent = call(url + "&direction=hydrate")
        assert seqs(recent) == list(range(501, 601))
        assert recent["oldest_seq"] == 1 and recent["latest_seq"] == 600
        assert (
            recent["has_older"] and not recent["has_more"] and not recent["journal_gap"]
        )
        assert len(call(url + "&direction=hydrate&limit=123")["events"]) == 123
        assert len(call(url + "&direction=hydrate&limit=999")["events"]) == 500
        older = url + "&direction=older&before_seq="
        page = call(older + "501&limit=999")
        assert (
            seqs(page) == list(range(301, 501))
            and page["has_older"]
            and page["has_more"]
        )
        assert seqs(call(older + "301&limit=0")) == [300]
        assert seqs(call(older + "301")) == list(range(226, 301))
        assert not call(older + "21")["has_older"]
        assert seqs(call(url)) == list(range(1, 201))
        assert seqs(call(url + "&after_seq=200&limit=1000")) == list(range(201, 401))
        for query, expected in (
            ("&direction=hydrate", range(594, 601)),
            ("&direction=older&before_seq=501&limit=100", range(494, 501)),
            ("&after_seq=500&limit=100", range(501, 507)),
        ):
            page = call(url + query + "&budget_bytes=1")
            assert seqs(page) == list(expected), seqs(page)
            assert len(json.dumps(page["events"]).encode()) <= 16384
        for query in (
            "&direction=no",
            "&direction=older",
            "&before_seq=0",
            "&after_seq=-1",
            "&limit=xyz",
        ):
            call(url + query, code=400)
        big = json.dumps({"text": "好" * 40000}, ensure_ascii=False).encode()
        with db:
            db.execute("INSERT INTO events VALUES(?,?,?)", (sid, 601, big))
            db.execute(
                "INSERT INTO events VALUES(?,?,zeroblob(?))", (sid, 602, 8388609)
            )
            db.execute(
                "DELETE FROM events WHERE session_id=? AND (seq<10 OR seq=50)", (sid,)
            )
        page = call(url + "&after_seq=600&budget_bytes=16384")
        assert len(page["events"]) == 1 and page["has_more"]
        item = page["events"][0]
        assert (
            item["seq"] == 601 and item["truncated"] and item["full_bytes"] == len(big)
        )
        assert item["event"] == {
            "truncated": True,
            "full_bytes": len(big),
            "head": big[:16384].decode(errors="replace"),
        }
        full = call(single + "601")
        assert full == {
            "session_id": sid,
            "seq": 601,
            "event": json.loads(big),
            "full_bytes": len(big),
        }
        assert call(single + "602", code=400)["error"] == "event_too_large"
        assert call(single + "50", code=404) == {"error": "not_found"}
        call(single + "0", code=400)
        for cursor in (2, 48, 49, 999):
            assert call(url + f"&after_seq={cursor}&limit=3")["journal_gap"]
        assert not call(url + "&after_seq=9&limit=1")["journal_gap"]
        assert call(url + "&direction=older&before_seq=55")["journal_gap"]
    print(
        "PASS turn-aware hydration, history bounds, binary halving, truncation, lazy fetch and gaps"
    )


def check_files(tmp, call, aid, sid):
    source = tmp / "附件.bin"
    content = os.urandom(800001)
    source.write_bytes(content)
    meta = call("fs/stat", {"path": "~/附件.bin"})
    assert meta["path"] == str(source) and meta["size"] == len(content)
    assert (
        meta["is_regular"]
        and meta["kind"] == "binary"
        and meta["mime"] == "application/octet-stream"
    )
    for ext, kind in (
        ("png", "image"),
        ("mp4", "video"),
        ("mp3", "audio"),
        ("pdf", "pdf"),
        ("txt", "text"),
        ("docx", "office"),
    ):
        file = source.with_suffix("." + ext)
        file.touch()
        assert call("fs/stat", {"path": str(file)})["kind"] == kind
    chunk = 393216
    request = {"path": str(source), "offset": 0, "length": chunk}
    result = bytearray()
    while True:
        part = call("fs/read_chunk", dict(request, offset=len(result)))
        assert part["offset"] == len(result) and all(
            part[k] == meta[k] for k in ("path", "size", "mtime", "ctime")
        )
        raw = base64.b64decode(part["data_b64"], validate=True)
        assert len(raw) == part["length"] == min(chunk, len(content) - len(result))
        result.extend(raw)
        if part["eof"]:
            break
    assert result == content
    assert (
        call("fs/read_chunk", dict(request, length=chunk + 1), 400)["error"]
        == "chunk_too_large"
    )
    for bad in ({"offset": -1}, {"length": True}, {"length": 0}, {"extra": 1}):
        call("fs/read_chunk", {**request, **bad}, 400)
    call("fs/stat", request, 400)
    for name in (
        ".ssh",
        ".jarvis-remote",
        ".aws",
        ".gnupg",
        "Library/Application Support/Jarvis",
    ):
        secret = tmp / name / "private"
        secret.parent.mkdir(parents=True, exist_ok=True)
        secret.write_bytes(b"private")
        escape = tmp / "escape"
        escape.symlink_to(secret)
        for path in ("~/" + name + "/private", str(escape)):
            call("fs/stat", {"path": path}, 400)
            call("fs/read_chunk", dict(request, path=path), 400)
        escape.unlink()
    for path in (str(tmp), str(source) + "\n", "/dev/null", "a" * 4097):
        call("fs/stat", {"path": path}, 400)
    print(
        "PASS regular-file metadata, exact multi-chunk reads, bounds and private path fences"
    )

    upload = {
        "session_id": aid,
        "upload_id": "test_1",
        "filename": source.name,
        "offset": 0,
        "data_b64": "YQ==",
        "final": False,
    }
    endpoint = "fs/upload_chunk"
    for bad in (
        {"session_id": sid},
        {"session_id": "unknown"},
        {"filename": "../bad"},
        {"filename": ".."},
        {"filename": "a\\b"},
        {"filename": "a\tb"},
        {"filename": "memory_search"},
        {"upload_id": "../bad"},
        {"extra": True},
        {"offset": 1},
        {"offset": False},
        {"final": 1},
        {"data_b64": "@bad"},
    ):
        call(endpoint, {**upload, **bad}, 400)
    too_big = base64.b64encode(content[: chunk + 1]).decode()
    assert (
        call(endpoint, dict(upload, data_b64=too_big), 400)["error"]
        == "chunk_too_large"
    )
    for offset in range(0, len(content), chunk):
        raw = content[offset : offset + chunk]
        final = offset + len(raw) == len(content)
        part = call(
            endpoint,
            dict(
                upload,
                offset=offset,
                data_b64=base64.b64encode(raw).decode(),
                final=final,
            ),
        )
        assert part["size"] == offset + len(raw) and part["complete"] is final
        assert call(endpoint, upload, 400)["error"] == "offset_mismatch"
    dest = Path(part["path"])
    folder = dest.parent
    assert folder == tmp / f"jarvis-remote-uploads-{os.getuid()}" / aid
    assert dest.name == "test_1-" + source.name and dest.read_bytes() == content
    for directory in (folder, folder.parent):
        assert (
            directory.stat().st_mode & 0o777 == 0o700
            and directory.stat().st_uid == os.getuid()
        )
    assert dest.stat().st_mode & 0o777 == 0o600
    link = folder / "test_1-link"
    link.symlink_to(source)
    call(endpoint, dict(upload, filename="link"), 400)
    link.unlink()
    assert source.read_bytes() == content

    def append_once(_):
        reply = call(endpoint, dict(upload, filename="concurrent"), (200, 400))
        return reply.get("error", reply.get("size"))

    with concurrent.futures.ThreadPoolExecutor(2) as pool:
        assert set(pool.map(append_once, range(2))) == {1, "offset_mismatch"}
    concurrent_file = folder / "test_1-concurrent"
    assert concurrent_file.read_bytes() == b"a"
    concurrent_file.unlink()
    # Sparse files exercise exact quota boundaries without transferring 64 MiB.
    with dest.open("r+b") as file:
        file.truncate(25 * 1024 * 1024)
    assert (
        call(endpoint, dict(upload, offset=dest.stat().st_size), 400)["error"]
        == "file_too_large"
    )
    for n in (24, 15):
        with (folder / str(n)).open("wb") as file:
            file.truncate(n * 1024 * 1024)
    assert (
        call(endpoint, dict(upload, filename="next"), 400)["error"]
        == "session_quota_exceeded"
    )
    return folder


def check_streams(pin, connection, call, aid, sid, offset):
    def frame(response):
        line = response.readline()
        assert line.startswith(b"data: ") and response.readline() == b"\n", line[:50]
        return json.loads(line[6:])

    agent = f"agent/events?session_id={aid}&stream=1&after_seq="
    pty = f"pty/output?session_id={sid}&stream=1&offset="
    headers = {"Authorization": "Bearer " + pin["auth_token"]}
    with closing(connection()) as conn:
        conn.timeout = 15
        conn.request("GET", "/v1/" + agent + "3", headers=headers)
        with conn.getresponse() as stream:
            assert (
                stream.getheader("X-Accel-Buffering") == "no"
                and stream.getheader("Connection") == "close"
            )
            assert not frame(stream)["events"]
            idle = time.monotonic()
            assert stream.readline() == b": keepalive\n" and stream.readline() == b"\n"
            assert 9.5 <= time.monotonic() - idle < 15
            call(
                "agent/send",
                {"session_id": aid, "message": {"method": "initialize", "id": 42}},
            )
            row = frame(stream)
            assert row["events"][0]["event"]["echo"]["id"] == 42
    with closing(connection()) as conn:
        conn.request("GET", "/v1/" + pty + str(offset), headers=headers)
        with conn.getresponse() as stream:
            mark = frame(stream)["next_offset"]
            call(
                "pty/input", {"session_id": sid, "text": "printf 'stream-%s\\n' 735\n"}
            )
            output = b""
            while b"stream-735" not in output:
                row = frame(stream)
                assert row["offset"] == mark
                output += base64.b64decode(row["data"])
                mark = row["next_offset"]
    with closing(connection()) as conn:
        conn.request("GET", "/v1/" + agent + "999", headers=headers)
        with conn.getresponse() as stream:
            assert frame(stream)["journal_gap"] and stream.read() == b""
    print(
        "PASS http.client live agent and PTY SSE frames, idle keepalive, offsets and gap disconnect"
    )
    if sys.platform == "darwin":
        # Run a native client from stdin. Only the isolated mock daemon is contacted.
        program = r"""
import Foundation
let env = ProcessInfo.processInfo.environment
func request(_ path: String) -> URLRequest {
    var req = URLRequest(url: URL(string: env["BASE"]! + path)!, timeoutInterval: 5)
    req.setValue("Bearer " + env["TOKEN"]!, forHTTPHeaderField: "Authorization")
    return req
}
func verify(_ route: String, _ post: String, _ body: [String: Any], _ needle: String) async throws {
    let (bytes, response) = try await URLSession.shared.bytes(for: request(route))
    defer { bytes.task.cancel() }
    guard (response as? HTTPURLResponse)?.statusCode == 200 else { exit(2) }
    var sent = false
    var output = ""
    for try await line in bytes.lines where line.hasPrefix("data: ") {
        let row = try JSONSerialization.jsonObject(with: Data(line.dropFirst(6).utf8)) as! [String: Any]
        guard row["verdict"] as? String == "live" else { exit(3) }
        if !sent {
            var req = request(post)
            req.httpMethod = "POST"
            req.httpBody = try JSONSerialization.data(withJSONObject: body)
            let (_, reply) = try await URLSession.shared.data(for: req)
            guard (reply as? HTTPURLResponse)?.statusCode == 200 else { exit(4) }
            sent = true
        } else {
            if let encoded = row["data"] as? String {
                output += String(decoding: Data(base64Encoded: encoded)!, as: UTF8.self)
            } else { output += line }
            if output.contains(needle) { return }
        }
    }
    exit(5)
}
try await verify(env["AGENT"]!, "agent/send", ["session_id": env["AID"]!,
    "message": ["method": "initialize", "id": "native-agent"]], "native-agent")
try await verify(env["PTY"]!, "pty/input", ["session_id": env["SID"]!,
    "text": "printf 'native-%s\\n' 736\n"], "native-736")
"""
        subprocess.run(
            ["/usr/bin/swift", "-"],
            input=program,
            text=True,
            check=True,
            timeout=90,
            env=dict(
                os.environ,
                BASE=f"http://127.0.0.1:{pin['port']}/v1/",
                TOKEN=pin["auth_token"],
                AGENT=agent + "4",
                PTY=pty + str(mark),
                AID=aid,
                SID=sid,
            ),
        )
        print("PASS macOS URLSession.bytes live agent and PTY SSE frames")


def exercise(tmp):
    root = tmp / ".jarvis-remote"
    state = root / "state"
    bindir = tmp / "bin"
    bindir.mkdir()
    for name in ("codex", "claude", "agy"):
        mock = bindir / name
        mock.write_text(
            "#!"
            + sys.executable
            + "\n"
            + """
import json,os,sys
if '--version' in sys.argv: print('mock v1');sys.exit()
if 'status' in sys.argv: sys.exit(0)
assert 'JARVIS_MEMORY_PATH' not in os.environ
print(json.dumps({'pid':os.getpid(),'peer':'jarvis_peer' in ' '.join(sys.argv),
                  'scoped':bool(os.getenv('JARVIS_PEER_TOKEN'))}),flush=True)
for line in sys.stdin:
    packet=json.loads(line)
    print(json.dumps({'echo':packet}),flush=True)
"""
        )
        mock.chmod(0o700)
    npm = bindir / "npm"
    npm.write_text("#!/bin/sh\necho mock-progress\n")
    npm.chmod(0o700)
    os.environ.update(
        HOME=str(tmp),
        TMPDIR=str(tmp),
        PATH=str(bindir) + os.pathsep + os.defpath,
        SHELL="/bin/sh",
        JARVIS_MEMORY_PATH="forbidden",
    )
    # Exercise the exact two-phase SSH bootstrap over stdio, without contacting a host.
    command = deploy.ssh_command(
        "lab",
        port=2202,
        user="tester",
        identity_file="/tmp/key one",
        proxy_jump="bastion",
    )
    assert {
        "-p",
        "2202",
        "-J",
        "bastion",
        "StrictHostKeyChecking=yes",
        "ControlMaster=auto",
        "ConnectTimeout=30",
        "ServerAliveInterval=15",
        "ServerAliveCountMax=3",
    }.issubset(command)
    with patch.object(
        deploy,
        "ssh_command",
        return_value=[sys.executable] + shlex.split(command[-1])[1:],
    ):
        pin = deploy.deploy("lab")
        assert deploy.deploy("lab")["status"] == "already_active"
    print("PASS staged SSH bootstrap protocol over local pipes")
    assert pin["host_id"]
    sessions = []

    def connection():
        return http.client.HTTPConnection("127.0.0.1", pin["port"], timeout=10)

    def call(path, body=None, code=200, token=None):
        with closing(connection()) as conn:
            headers = {
                "Authorization": "Bearer "
                + (pin["auth_token"] if token is None else token)
            }
            conn.request(
                "GET" if body is None else "POST",
                "/v1/" + path,
                None if body is None else json.dumps(body),
                headers,
            )
            reply = conn.getresponse()
            result = json.loads(reply.read())
            accepted = code if isinstance(code, tuple) else (code,)
            assert reply.status in accepted, (path, reply.status, result)
            return result

    def launch(kind, params):
        result = call(kind + ("/start" if kind == "pty" else "/launch"), params)
        assert result["verdict"] == "live", result
        sessions.append((kind, result["session_id"]))
        return result

    def stop(kind, sid):
        call(kind + "/stop", {"session_id": sid})

        def exited():
            s = next(
                r for r in call(kind + "/list")["sessions"] if r["session_id"] == sid
            )
            return s["verdict"] == "exited" and isinstance(s["exit_code"], int)

        wait_for(exited)
        sessions.remove((kind, sid))

    def candidate_failure(payload, expected, version):
        files = deploy.bundle()
        files[deploy.DAEMON] = payload
        try:
            deploy.activate(root, version, deploy.hashes(files), lambda: files)
        except RuntimeError as exc:
            assert expected in str(exc), str(exc)
        else:
            raise AssertionError("bad deployment accepted")
        assert (root / "current").resolve() == Path(pin["release"])
        assert json.loads((state / "daemon.json").read_text())["pid"] == pin["pid"]
        assert call("identity")["pid"] == pin["pid"]

    try:
        assert (
            pin["status"] == "activated"
            and (state / "daemon.json").stat().st_mode & 0o777 == 0o600
        )
        assert deploy.deploy(local_test_root=root)["status"] == "already_active"
        assert (state / "activation.lock").exists()
        try:
            deploy.deploy(local_test_root=root, pinned_host_id="foreign")
        except RuntimeError as exc:
            assert "host_identity_changed" in str(exc)
        else:
            raise AssertionError("foreign pin accepted")
        with concurrent.futures.ThreadPoolExecutor(2) as pool:
            assert all(
                v["pid"] == pin["pid"]
                for v in pool.map(
                    lambda _: deploy.deploy(local_test_root=root), range(2)
                )
            )
        identity = deploy.verify_identity(pin["port"], pin)
        assert {
            "fs.chunk",
            "fs.upload",
            "media.range",
            "agent.history.v1",
            "events.sse",
        } <= set(identity["capabilities"])
        assert call("status")["live_sessions"] == 0
        call("status", code=401, token="wrong")
        with closing(connection()) as conn:
            conn.request(
                "GET",
                "/v1/status",
                headers={
                    "Authorization": "Bearer " + pin["auth_token"],
                    "Origin": "https://example.org",
                },
            )
            assert conn.getresponse().status == 401
        for k in ("host_id", "server_instance_id", "auth_token"):
            try:
                deploy.verify_identity(pin["port"], dict(pin, **{k: "wrong"}))
            except RuntimeError:
                continue
            raise AssertionError("wrong identity accepted")
        call("identity", code=401, token="wrong")
        call("pty/start", {}, code=401, token="wrong")
        assert call("doctor")["agents"]["codex"]["login"] == "ready"
        call(
            "agent/install",
            {
                "agent": "codex",
                "confirmed": False,
                "plan": ["npm", "install", "-g", "@openai/codex"],
            },
            400,
        )
        call(
            "agent/install",
            {"agent": "codex", "confirmed": True, "plan": ["echo", "unsafe"]},
            400,
        )
        with closing(connection()) as conn:
            conn.request(
                "POST",
                "/v1/agent/install",
                json.dumps(
                    {
                        "agent": "codex",
                        "confirmed": True,
                        "plan": ["npm", "install", "-g", "@openai/codex"],
                    }
                ),
                headers={"Authorization": "Bearer " + pin["auth_token"]},
            )
            result = conn.getresponse().read()
            assert b"mock-progress" in result and b'"exit_code": 0' in result
        assert call("fs/list", {"path": "~"})["path"] == str(tmp)
        call("fs/list", {"path": "~/Library/Application Support/Jarvis"}, 400)
        call(
            "agent/launch",
            {"operation_id": "forbidden", "memory_path": "/tmp/private"},
            400,
        )
        print(
            "PASS activation lock, idempotent deploy, authenticated identity, doctor, install and memory fences"
        )

        p = launch(
            "pty", {"cwd": str(tmp), "rows": 30, "cols": 100, "operation_id": "shell"}
        )
        sid = p["session_id"]

        def read(offset=0):
            r = call("pty/output?session_id=" + sid + "&offset=" + str(offset))
            return base64.b64decode(r["data"]), r["next_offset"]

        def enter(text):
            call("pty/input", {"session_id": sid, "text": text + "\n"})

        enter("printf 'reattach-%s\\n' 731")
        wait_for(lambda: b"reattach-731" in read()[0])
        mark = read()[1]
        call("pty/resize", {"session_id": sid, "rows": 41, "cols": 101})
        enter("stty size")
        wait_for(lambda: b"41 101" in read(mark)[0])
        assert call("pty/list")["sessions"][0]["pid"] == p["pid"]
        # Feed more than two MiB of shell output, then reattach from offset zero.
        enter("head -c 2150000 /dev/zero | tr '\\000' A; printf 'ring-%s\\n' 734")

        def ring_ready():
            with closing(sqlite3.connect(state / "sessions.sqlite3")) as db:
                return (
                    db.execute(
                        "SELECT max(seq) FROM events WHERE session_id=?", (sid,)
                    ).fetchone()[0]
                    or 0
                ) >= 2150000

        wait_for(ring_ready, timeout=20)
        ring = call("pty/output?session_id=" + sid + "&offset=0")
        assert (
            ring["truncated"] and len(base64.b64decode(ring["data"])) == 2 * 1024 * 1024
        )
        mark = ring["next_offset"]
        print(
            "PASS persistent controlling PTY, bounded byte replay and terminal resize"
        )

        payload = {"agent": "codex", "cwd": str(tmp), "operation_id": "once"}
        a = launch("agent", payload)
        aid = a["session_id"]
        assert call("agent/launch", payload)["session_id"] == aid
        assert len(call("agent/list")["sessions"]) == 1
        path = "agent/events?session_id=" + aid + "&after_seq="
        events = wait_for(lambda: call(path + "0")["events"])
        assert events[0]["event"] == {"pid": a["pid"], "peer": False, "scoped": False}
        with closing(connection()) as conn:
            conn.request(
                "GET",
                "/v1/" + path + "0",
                headers={
                    "Accept": "text/event-stream",
                    "Authorization": "Bearer " + pin["auth_token"],
                },
            )
            with conn.getresponse() as stream:
                assert stream.getheader(
                    "Content-Type"
                ) == "text/event-stream" and stream.readline().startswith(b"data: ")
        call(
            "agent/send",
            {"session_id": aid, "message": {"id": 1, "method": "initialize"}},
        )
        assert wait_for(lambda: call(path + "1")["events"])[0]["seq"] == 2
        assert not call(path + "2")["events"]
        call(
            "agent/send",
            {
                "session_id": aid,
                "message": {"method": "thread/start", "params": {"mcpServers": []}},
            },
            400,
        )
        unknown = call("agent/events?session_id=unknown")
        assert unknown["verdict"] == "unverifiable" and "exit_code" not in unknown
        with closing(sqlite3.connect(state / "sessions.sqlite3")) as db, db:
            db.execute(
                "INSERT INTO sessions(session_id,operation_id,kind,pid,heartbeat) VALUES('lost','lost','agent',?,0)",
                (os.getpid(),),
            )
        lost = call("agent/launch", {"operation_id": "lost"})
        assert lost["verdict"] == "unverifiable" and "exit_code" not in lost
        assert "exit_code" not in a
        status = call("status")
        assert (
            status["verdict"] == "ok"
            and status["live_agents"] == status["live_ptys"] == 1
        )
        assert status["live_sessions"] == 2
        assert all(
            status[key] == identity[key]
            for key in (
                "host_id",
                "server_instance_id",
                "version",
                "pid",
                "capabilities",
            )
        )
        print(
            "PASS identity capabilities, authenticated status and accurate live counts"
        )
        print(
            "PASS detached agent, idempotent operation, SSE disconnect, sequence replay and unknown owner"
        )

        candidate_failure(
            b"raise RuntimeError('preflight deliberate')",
            "preflight deliberate",
            "bad1",
        )
        candidate_failure(
            b"import sys\nif '--preflight' not in sys.argv: sys.exit(77)\n",
            "exited 77",
            "bad2",
        )
        files = deploy.bundle()
        try:
            deploy.activate(
                root,
                "corrupt",
                deploy.hashes(files),
                lambda: dict(files, **{deploy.DAEMON: b"changed"}),
            )
        except RuntimeError as exc:
            assert "hash_mismatch" in str(exc)
        else:
            raise AssertionError("unchecked upload")
        old = pin
        pin = deploy.deploy(
            local_test_root=root, version="1.02.1", pinned_host_id=old["host_id"]
        )
        assert old["server_instance_id"] != pin["server_instance_id"]
        assert call("agent/launch", payload)["pid"] == a["pid"]
        call("agent/send", {"session_id": aid, "message": {"method": "initialized"}})
        assert wait_for(lambda: call(path + "2")["events"])[0]["seq"] == 3
        enter("printf 'preserved-%s\\n' 732")
        wait_for(lambda: b"preserved-732" in read(mark)[0])
        assert call("pty/list")["sessions"][0]["pid"] == p["pid"]
        print(
            "PASS hash verification, preflight refusal, readiness rollback and live-session upgrade"
        )
        check_streams(pin, connection, call, aid, sid, read(mark)[1])
        folder = check_files(tmp, call, aid, sid)
        descriptor = (state / "daemon.json").read_bytes()
        with patch.object(
            deploy,
            "ssh_command",
            return_value=[sys.executable] + shlex.split(command[-1])[1:],
        ):
            pending = deploy.deploy("lab", version="1.02.2", defer_if_busy=True)
        assert (
            pending["status"] == "deferred"
            and pending["reason"] == "live_sessions"
            and pending["live_sessions"] == 2
        )
        staged = Path(pending["staged_release"])
        deploy.verify_files(staged, deploy.hashes(deploy.bundle()))
        assert staged != Path(pin["release"]) and (root / "current").resolve() == Path(
            pin["release"]
        )
        assert (state / "daemon.json").read_bytes() == descriptor
        assert pending["pid"] == pin["pid"] == call("identity")["pid"]

        group = {
            "bridge_url": "http://127.0.0.1:3210/v1/team",
            "token": "test-scoped-token",
            "group_id": "g",
            "jarvis_session_id": "s",
        }
        peer = launch(
            "agent", {"operation_id": "group", "agent": "codex", "peer": group}
        )
        ev = wait_for(
            lambda: call("agent/events?session_id=" + peer["session_id"])["events"]
        )[0]["event"]
        assert ev["peer"] and ev["scoped"]
        assert "test-scoped-token" not in json.dumps(call("agent/list"))
        stop("agent", peer["session_id"])
        check_history(state, call, peer["session_id"])
        for provider in ("claude", "agy"):
            other = launch(
                "agent",
                {"operation_id": "group-" + provider, "agent": provider, "peer": group},
            )
            other_id = other["session_id"]
            endpoint = "agent/events?session_id=" + other_id
            ev = wait_for(lambda endpoint=endpoint: call(endpoint)["events"])[0][
                "event"
            ]
            assert ev["scoped"]
            if provider == "claude":
                assert ev["peer"]
            else:
                call(
                    "agent/send",
                    {
                        "session_id": other_id,
                        "message": {
                            "method": "session/new",
                            "params": {"cwd": str(tmp)},
                        },
                    },
                )
                echo = wait_for(
                    lambda endpoint=endpoint: call(endpoint + "&after_seq=1")["events"]
                )[0]["event"]["echo"]
                assert [m["name"] for m in echo["params"]["mcpServers"]] == [
                    "jarvis_peer"
                ]
            stop("agent", other_id)
        stop("agent", aid)
        wait_for(lambda: not folder.exists())
        assert call("status")["live_sessions"] == 1
        print(
            "PASS multi-chunk binary upload, strict offsets, file/session quotas and exit cleanup"
        )
        assert call("agent/launch", payload)["verdict"] == "exited"
        stop("pty", sid)
        print("PASS group-only injection and definitive owner-reported process exits")
        assert call("status")["live_sessions"] == 0
        old = pin
        pin = deploy.deploy(local_test_root=root, version="1.02.2", defer_if_busy=True)
        assert (
            pin["status"] == "activated"
            and Path(pin["release"]) == staged == (root / "current").resolve()
        )
        assert old["server_instance_id"] != call("identity")["server_instance_id"]
        print(
            "PASS deferred SSH upgrade stages without switching, then activates when idle"
        )

        home = tmp / "中文 Codex"
        (home / "sessions").mkdir(parents=True)
        (home / "sessions/rollout-example.jsonl").write_text(
            json.dumps(
                {
                    "type": "event_msg",
                    "payload": {"type": "user_message", "message": "你好"},
                }
            )
            + "\n"
        )
        req = {"codex_home": str(home)}
        assert call("codex/scan", req)["threads"][0]["id"] == "example"
        assert (
            call("codex/messages", dict(req, thread_id="example"))["messages"][0][
                "text"
            ]
            == "你好"
        )
        print("PASS read-only Codex RPC in a custom profile")
    finally:
        for kind, sid in sessions[:]:
            try:
                stop(kind, sid)
            except (OSError, AssertionError, http.client.HTTPException) as exc:
                print("Session cleanup failed", type(exc).__name__, file=sys.stderr)
        try:
            os.kill(pin["pid"], signal.SIGTERM)
        except ProcessLookupError:
            pass
        for path in (root / "releases").iterdir():
            path.chmod(0o700)


def main():
    with tempfile.TemporaryDirectory() as folder, patch.dict(os.environ, {}):
        exercise(Path(folder).resolve())
    check_peer()
    check_legacy_status()


if __name__ == "__main__":
    main()
