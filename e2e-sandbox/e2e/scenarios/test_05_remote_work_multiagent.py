"""Two local JarvisRemote daemons, production media proxy and Jarvis ID authority."""

import base64
import hashlib
import json
import runpy
import subprocess
import time
from contextlib import ExitStack
from pathlib import Path
from uuid import UUID, uuid4

from e2e.ax_driver import REPO, ControlError, Loopback, wait_for

SCENARIO_ID = "05"
SCENARIO_NAME = "Remote Work, reconnect and multi-agent isolation"
WORLD_PRESET = "remote-cluster"
REQUIRED = {
    "agent",
    "pty",
    "peer",
    "codex",
    "fs.chunk",
    "media.range",
    "agent.history.v1",
    "events.sse",
}


def _history(ctx, node, api):
    home = Path(node["codex_home"]).resolve()
    ctx.check(
        f"{node['name']} has a custom CODEX_HOME",
        home == (ctx.home / "remote-nodes" / node["name"] / "codex-home").resolve(),
    )

    def snapshot():
        return {
            p.relative_to(home): (
                p.stat().st_mtime_ns,
                hashlib.sha256(p.read_bytes()).digest(),
            )
            for p in home.rglob("*")
            if p.is_file()
        }

    before = snapshot()
    scan = api.json("/v1/codex/scan", {"codex_home": str(home)})
    ctx.check(
        f"{node['name']} discovers synthetic history in the selected profile",
        scan["threads"] and Path(scan["resolved_dir"]).resolve() == home,
    )
    history = api.json(
        "/v1/codex/messages",
        {
            "codex_home": str(home),
            "binding": scan["binding"],
            "resolved_dir": scan["resolved_dir"],
            "thread_id": scan["threads"][0]["id"],
        },
    )
    ctx.check(
        f"{node['name']} reads history without modifying the profile",
        any(row.get("text") for row in history["messages"]) and snapshot() == before,
    )
    return scan["binding"]


def _session(ctx, cleanup, api, kind, **params):
    route = "start" if kind == "pty" else "launch"
    session = api.json(f"/v1/{kind}/{route}", dict(operation_id=uuid4().hex, **params))
    sid = session["session_id"]
    cleanup.callback(api.json, f"/v1/{kind}/stop", {"session_id": sid})
    ctx.eventually(
        f"{kind} owner becomes live",
        lambda: any(
            row["session_id"] == sid and row["verdict"] == "live"
            for row in api.json(f"/v1/{kind}/list")["sessions"]
        ),
    )
    return sid


def _agent(ctx, cleanup, api, node):
    sid = _session(ctx, cleanup, api, "agent", cwd=node["cwd"], agent="codex")
    route = f"/v1/agent/events?session_id={sid}"

    def rpc(method, number=None, **params):
        packet = {"method": method, "params": params}
        if number is not None:
            packet["id"] = number
        queued = api.json("/v1/agent/send", {"session_id": sid, "message": packet})
        ctx.check(f"{node['name']} accepts {method}", queued.get("queued"))
        if number is None:
            return
        response = ctx.eventually(
            f"{node['name']} replies to {method}",
            lambda: next(
                (
                    item["event"]
                    for item in api.json(route)["events"]
                    if item["event"].get("id") == number
                ),
                None,
            ),
        )
        ctx.check(f"{method} succeeds", "result" in response, response.get("error"))
        return response["result"]

    rpc("initialize", 1, clientInfo={"name": "jarvis_e2e", "version": "1.0"})
    rpc("initialized")
    thread = rpc("thread/start", 2, cwd=node["cwd"])["thread"]["id"]
    rpc(
        "turn/start",
        3,
        threadId=thread,
        input=[{"type": "text", "text": "Report sandbox readiness"}],
    )
    ctx.eventually(
        f"{node['name']} journals a completed agent turn",
        lambda: any(
            item["event"].get("method") == "turn/completed"
            for item in api.json(route)["events"]
        ),
        15,
    )
    return sid


def _pty(ctx, cleanup, api, node):
    sid = _session(ctx, cleanup, api, "pty", cwd=node["cwd"], rows=24, cols=96)
    api.json(
        "/v1/pty/input", {"session_id": sid, "text": "printf 'e2e-pty-%s\\n' 479\n"}
    )
    marker = b"e2e-pty-479"
    with api.open(
        f"/v1/pty/output?session_id={sid}&offset=0&stream=1",
        headers={"Accept": "text/event-stream"},
        timeout=6,
    ) as stream:
        ctx.check(
            "PTY returns server-sent events",
            stream.headers.get_content_type() == "text/event-stream",
        )
        out = bytearray()
        deadline = time.monotonic() + 6
        while time.monotonic() < deadline:
            line = stream.readline()
            if not line:
                break
            if line.startswith(b"data:"):
                event = json.loads(line[5:])
                out.extend(base64.b64decode(event["data"], validate=True))
                if marker in out:
                    break
    ctx.check("PTY stream contains evaluated shell output", marker in out)
    ctx.metrics["pty_bytes"] = len(out)
    return sid


def _reconnect(ctx, api, other, sid, shell):
    route = f"/v1/agent/events?session_id={sid}"
    before = api.json(route)
    identity = api.json("/v1/identity")
    started = time.monotonic()
    ctx.set_remote_chaos("gpu-1", "offline", duration_sec=2)
    try:
        try:
            api.json("/v1/identity", timeout=0.75)
        except OSError:
            disconnected = True
        else:
            disconnected = False
        ctx.check("Offline proxy refuses traffic", disconnected)
        ctx.check(
            "dev-1 stays online", other.json("/v1/identity")["host_id"] == "dev-1"
        )

        def recovered():
            try:
                return api.json("/v1/identity", timeout=0.75)
            except OSError:
                return None

        ctx.eventually("Proxy recovers automatically when outage expires", recovered, 6)
        ctx.check(
            "Outage lasted for the requested interval",
            time.monotonic() - started >= 1.9,
        )
    finally:
        ctx.set_remote_chaos("gpu-1", "online")
    ctx.metrics["offline_seconds"] = round(time.monotonic() - started, 3)
    current = api.json("/v1/identity")
    ctx.check(
        "Reconnect preserves daemon identity",
        current["server_instance_id"] == identity["server_instance_id"],
    )
    after = api.json(route)
    ctx.check(
        "Reconnect preserves live session and every journal entry",
        after["verdict"] == "live"
        and before["events"]
        and not after["journal_gap"]
        and after["events"][: len(before["events"])] == before["events"],
    )
    ctx.metrics["journal_events"] = len(after["events"])
    replay = api.json(f"/v1/pty/output?session_id={shell}&offset=0")
    ctx.check(
        "PTY ring replays across reconnect",
        replay["verdict"] == "live"
        and b"e2e-pty-479" in base64.b64decode(replay["data"]),
    )


def _boards(ctx, nodes, actors):
    # Use the product's replica queue and authorization engine. Both remote
    # replicas are isolated under their own simulated homes. The transport binds
    # the same authoritative store in place of opening an actual SSH connection.
    runtime = runpy.run_path(str(REPO / "macOS/Resources/JarvisID/runtime.py"))
    authority = ctx.tmp / "board-authority"
    owner = "jarvis_session_id:" + str(uuid4())
    # Tie participant IDs to the actual daemon sessions, with UUID normalization.
    members = {
        "jarvis_session_id:" + str(UUID(sid)): node for node, sid in zip(nodes, actors)
    }
    gpu, dev = members

    def call(actor, op, *, trusted=False, denied=False, **args):
        packet = {
            "version": 1,
            "actor": actor,
            "op": op,
            "host": trusted,
            "args": args,
            "request": uuid4().hex,
        }
        if actor == owner:
            response = runtime["execute"](authority, packet)
        else:
            replica = ctx.home / "remote-nodes" / members[actor] / ".jarvis-id"
            response = runtime["route"](
                replica,
                dict(packet, remote="sandbox"),
                lambda _, req: runtime["execute"](authority, req),
            )
        if denied:
            ctx.check(
                f"{op} rejects access outside membership",
                response.get("ok") is False and response.get("error") == "forbidden",
                response,
            )
        elif not response.get("ok"):
            raise AssertionError(f"{op}: {response.get('error')}")
        return response.get("result")

    call(owner, "session.register", trusted=True, device="Sandbox")
    for member, node in members.items():
        call(
            member,
            "session.register",
            trusted=True,
            device=node,
            kind="remote_ssh",
            host="remote:" + node,
            provider="codex",
            memory_scope="combined",
        )
    team = call(
        owner,
        "team.create",
        trusted=True,
        name="Remote E2E",
        sections=["Progress"],
        members=[{"member": m, "memory_scope": "combined"} for m in members],
    )
    scoped = {m["id"]: m["memory_scope"] for m in team["members"] if m["id"] != owner}
    ctx.check(
        "Both remote team members are forced to memory-off",
        scoped == dict.fromkeys(members, "off"),
    )
    shared = team["boards"][0]["id"]
    private = call(owner, "doc.create", trusted=True, title="Owner only")["id"]
    call(
        gpu,
        "doc.update",
        doc=shared,
        section="Progress",
        base=1,
        body="gpu-complete",
        team=team["id"],
    )
    read = call(dev, "doc.read", doc=shared, after=0)
    ctx.check(
        "dev-1 sees gpu-1 changes on the shared board",
        read["changes"][-1]["body"] == "gpu-complete",
    )
    call(dev, "doc.read", doc=private, denied=True)
    call(owner, "team.member.remove", trusted=True, team=team["id"], member=gpu)
    call(gpu, "doc.read", doc=shared, denied=True)
    ctx.check(
        "Removing gpu-1 leaves dev-1 access intact",
        call(dev, "doc.read", doc=shared)["through"] == 2,
    )


# The daemon advertises media.range but serves authenticated fs chunks. Range
# requests terminate in the desktop's RemoteMediaRangeProxy. Compile that exact
# source with a transport adapter pinned to this world's proxy instead of SSH.
RANGE_MAIN = r"""
import Foundation
struct TranscriptFile { let path: String }
enum RemoteFailure: Error { case service(String), untrusted(String) }
struct RemoteServerProfile: Decodable {
    let name, url, token, cwd, server_instance_id: String
    let media: [String:String]
    var serverInstanceID: String { server_instance_id }
    var sshEnabled: Bool { true }
    var allowWorkChat: Bool { true }
    enum Contact { case authorized, refused, retired }
    var contact: Contact { .authorized }
    static func validPath(_ path:String) -> Bool { path.hasPrefix("/") && !path.contains("/../") }
}
struct RemoteHostStore {
    static let shared = RemoteHostStore()
    let node = try! JSONDecoder().decode(RemoteServerProfile.self, from:FileHandle.standardInput.readDataToEndOfFile())
    func profile(_ id:String) -> RemoteServerProfile? { id == node.name ? node : nil }
}
struct RemoteRuntimeClient {
    static let shared = RemoteRuntimeClient()
    func call(_ host:RemoteServerProfile, _ op:String, _ fields:[String:Any]) async throws -> [String:Any] {
        var request = URLRequest(url:URL(string:host.url+"/v1/fs/"+op)!)
        request.httpMethod = "POST"
        request.setValue("Bearer "+host.token, forHTTPHeaderField:"Authorization")
        request.httpBody = try JSONSerialization.data(withJSONObject:fields)
        let config = URLSessionConfiguration.ephemeral
        config.connectionProxyDictionary = [:]
        let (data, result) = try await URLSession(configuration:config).data(for:request)
        guard (result as? HTTPURLResponse)?.statusCode == 200 else { throw RemoteFailure.service("fs") }
        return try JSONSerialization.jsonObject(with:data) as! [String:Any]
    }
    func fsStat(_ host:RemoteServerProfile, path:String) async throws -> [String:Any] {
        try await call(host, "stat", ["path":path])
    }
    func fsReadChunk(_ host:RemoteServerProfile, path:String, offset:Int64, length:Int,
                     expectedInstance:String) async throws -> [String:Any] {
        guard host.serverInstanceID == expectedInstance else { throw RemoteFailure.untrusted("instance") }
        return try await call(host, "read_chunk", ["path":path, "offset":offset, "length":length])
    }
}
@main struct RangeCheck {
    static func main() async throws {
        let host = RemoteHostStore.shared.node
        let context = ChatRemoteContext(serverID:host.name, serverInstanceID:host.serverInstanceID, workspacePath:host.cwd)
        let url = try await RemoteMediaRangeProxy.shared.register(context:context, remotePath:host.media["mp4"]!, filename:"video.mp4")
        var request = URLRequest(url:url)
        request.setValue("bytes=12-95", forHTTPHeaderField:"Range")
        let config = URLSessionConfiguration.ephemeral
        config.connectionProxyDictionary = [:]
        let (bytes, reply) = try await URLSession(configuration:config).data(for:request)
        let http = reply as! HTTPURLResponse
        print(http.statusCode)
        print(http.value(forHTTPHeaderField:"Content-Range") ?? "")
        print(bytes.base64EncodedString())
    }
}
"""


def _media(ctx, node, api):
    path = Path(node["media"]["mp4"])
    ctx.check(
        "Media fixture belongs to the isolated remote workspace",
        path.resolve().is_relative_to(
            (ctx.home / "remote-nodes" / node["name"]).resolve()
        ),
    )
    expected = path.read_bytes()
    chunk = api.json(
        "/v1/fs/read_chunk", {"path": str(path), "offset": 12, "length": 84}
    )
    ctx.check(
        "Remote file chunk matches fixture at offset 12",
        len(expected) >= 96
        and chunk["offset"] == 12
        and chunk["length"] == 84
        and base64.b64decode(chunk["data_b64"], validate=True) == expected[12:96],
    )
    binary = ctx.tmp / "range-check"
    # Reuse the real context and reconnect policy declarations without linking
    # the application's persistent host store or its SSH transport.
    host_store = (REPO / "macOS/Jarvis/RemoteHostStore.swift").read_text()
    declarations = host_store[: host_store.index("struct CalmStatusReveal")]
    developer = subprocess.check_output(
        ["bash", REPO / "macOS/Tools/developer-dir.sh"], text=True
    ).strip()
    build = subprocess.run(
        [
            "xcrun",
            "swiftc",
            "-swift-version",
            "5",
            "-parse-as-library",
            "-whole-module-optimization",
            REPO / "macOS/Jarvis/RemoteMediaProxy.swift",
            "-",
            "-o",
            binary,
        ],
        env=dict(ctx.env, DEVELOPER_DIR=developer),
        cwd=ctx.tmp,
        input=declarations + RANGE_MAIN,
        timeout=120,
        text=True,
        capture_output=True,
        check=False,
    )
    ctx.check(
        "Compile production RemoteMediaRangeProxy",
        build.returncode == 0,
        build.stderr[-1800:],
    )
    fetch = subprocess.run(
        [binary],
        input=json.dumps(node),
        env=ctx.env,
        cwd=ctx.tmp,
        text=True,
        capture_output=True,
        timeout=20,
        check=False,
    )
    fields = fetch.stdout.splitlines()
    ctx.check(
        "Range request returns HTTP 206, Content-Range and exact media bytes",
        fetch.returncode == 0
        and len(fields) == 3
        and fields[0] == "206"
        and fields[1] == f"bytes 12-95/{len(expected)}"
        and base64.b64decode(fields[2], validate=True) == expected[12:96],
        fetch.stderr[-1000:],
    )


def run(ctx) -> dict:
    nodes = {node["name"]: node for node in ctx.subsystems["remote_nodes"]}
    ctx.check("Two remote chaos proxies", set(nodes) == {"gpu-1", "dev-1"})
    clients = {name: Loopback(row["url"], row["token"]) for name, row in nodes.items()}
    bindings, instances = set(), set()
    for name, api in clients.items():
        info = api.json("/v1/identity")
        instances.add(info["server_instance_id"])
        ctx.check(
            f"{name} identity and capabilities",
            info["host_id"] == name
            and info["pid"] == nodes[name]["pid"]
            and REQUIRED <= set(info["capabilities"]),
        )
        bindings.add(_history(ctx, nodes[name], api))
        try:
            api.json(
                "/v1/agent/launch",
                {"operation_id": "blocked", "memory_scope": "combined"},
            )
        except ControlError as exc:
            fenced = exc.status == 400 and "forbidden_capability" in exc.body
        else:
            fenced = False
        ctx.check(f"{name} rejects memory capability injection", fenced)
    ctx.check(
        "Nodes have distinct daemon and history identities",
        len(instances) == len(bindings) == 2,
    )
    gpu, dev = clients["gpu-1"], clients["dev-1"]
    with ExitStack() as cleanup:
        agents = [
            _agent(ctx, cleanup, clients[name], nodes[name])
            for name in ("gpu-1", "dev-1")
        ]
        shell = _pty(ctx, cleanup, gpu, nodes["gpu-1"])
        _reconnect(ctx, gpu, dev, agents[0], shell)
        _boards(ctx, ("gpu-1", "dev-1"), agents)
        _media(ctx, nodes["gpu-1"], gpu)
        ctx.navigate("work")
        ctx.check("Work view selected", ctx.state()["section"] == "work")
        ctx.screenshot("01-remote-work")
    for api in clients.values():
        wait_for(
            lambda client=api: client.json("/v1/status")["live_sessions"] == 0,
            "remote session teardown",
        )
    return ctx.result()
