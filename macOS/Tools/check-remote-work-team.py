"""Isolated protocol and Swift integration tests. Never use real SSH or user stores."""
import concurrent.futures
import importlib.util
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile
import uuid

ROOT = Path(__file__).resolve().parents[1]
sys.dont_write_bytecode = True
spec = importlib.util.spec_from_file_location("runtime", ROOT / "Resources/JarvisID/runtime.py")
runtime = importlib.util.module_from_spec(spec)
spec.loader.exec_module(runtime)


def protocol(root):
    home, local, gpu, orca, outsider = ["jarvis_session_id:" + str(uuid.uuid4()) for _ in range(5)]

    def call(who, op, host=False, ok=True, key=None, **fields):
        result = runtime.execute(root, dict(version=1, actor=who, op=op, args=fields, host=host,
                                            request=key or uuid.uuid4().hex))
        assert result["ok"] == ok, (op, result)
        return result.get("result", {})

    for who, device in zip([home, local, gpu, orca, outsider], ["Mac", "Mac", "GPU", "Orca", "Other"]):
        call(who, "session.register", True, device=device)
    params = dict(name="城市流量预测协作组", board_title="进展", sections=["任务分工", "实验进展", "结果与结论", "待解决问题"],
                  members=[dict(member=local, display_name="复核", provider="claude", host="local", memory_scope="work", kind="local_work")])
    with concurrent.futures.ThreadPoolExecutor(4) as pool:
        results = list(pool.map(lambda _: call(home, "team.create", True, key="one", **params), range(6)))
    assert sum(not row.get("replayed") for row in results) == 1
    team = results[0]["id"]
    doc = results[0]["boards"][0]["id"]
    assert len({row["id"] for row in results}) == 1
    call(home, "team.create", True, False, key="one", name="different")
    call(home, "team.create", True, False, name="rollback", sections=["a", "a"])
    assert len(call(home, "team.list")["items"]) == 1
    print("PASS atomic team + initial sections, rollback, concurrent replay and conflict")
    for who, name, route, kind in [(gpu, "实验", "remote:gpu", "remote_ssh"), (orca, "审核", "orca:env", "orca")]:
        packet = dict(team=team, member=who, display_name=name, provider="codex", kind=kind, memory_scope="combined",
                      directory="/srv/实验", **{"host": route})
        # Separate trusted envelope from the execution host field.
        packet_host = packet.pop("host")
        req = dict(version=1, actor=home, op="team.member.add", request=name, host=True, args=dict(packet, host=packet_host))
        first = runtime.execute(root, req)
        assert first["ok"] and runtime.execute(root, req)["result"]["replayed"]
        assert next(m for m in first["result"]["members"] if m["id"] == who)["memory_scope"] == "off"
    assert call(gpu, "session.boards", True, members=[home, local, orca], ensure=True)["boards"] == [doc]
    call(gpu, "session.boards", True, False, members=[outsider])
    call(gpu, "team.member.rename", True, False, team=team, member=local, display_name="spoof")
    call(outsider, "team.show", False, False, team=team)
    call(home, "team.member.rename", True, team=team, member=gpu, display_name="GPU")
    call(home, "team.rename", True, team=team, name="跨机组")
    assert call(gpu, "team.show", team=team)["name"] == "跨机组"
    assert any(m["display_name"] == "GPU" for m in call(orca, "team.show", team=team)["members"])
    print("PASS heterogeneous work, SSH, Orca membership, memory ceiling, names and authority")
    private = call(home, "doc.create", True, title="Private")["id"]
    other = call(home, "doc.create", True, title="结果", team=team, sections=["review"])["id"]
    assert {d["id"] for d in call(gpu, "doc.list", team=team)["items"]} == {doc, other}
    call(gpu, "doc.read", False, False, doc=private)
    call(home, "doc.member", True, False, doc=doc, member=outsider, role="write", same_scope=True)
    call(gpu, "doc.ack", False, False, doc=doc, through=4)
    rows = call(local, "doc.read", doc=doc, after=0)
    assert [c["section"] for c in rows["changes"]] == params["sections"]
    change = dict(doc=doc, section="实验进展", base=2, body="42", team=team)
    saved = call(gpu, "doc.update", key="update", **change)
    assert saved["rev"] == 5 and call(gpu, "doc.update", key="update", **change)["replayed"]
    assert call(orca, "doc.read", doc=doc)["changes"][-1]["body"] == "42"
    assert call(orca, "doc.ack", doc=doc, through=5)["seen"] == 5
    assert call(local, "doc.update", **change)["status"] == "conflict"
    print("PASS private board isolation, section bases, read/write, independent ack and optimistic conflicts")
    call(home, "team.member.remove", True, key="remove", team=team, member=gpu)
    assert call(home, "team.member.remove", True, key="remove", team=team, member=gpu)["replayed"]
    for board in (doc, other):
        call(gpu, "doc.read", False, False, doc=board)
        call(gpu, "doc.ack", False, False, doc=board, through=1)
    call(gpu, "doc.update", False, False, key="update", **change)
    call(gpu, "request.show", False, False, id="update")
    assert not call(gpu, "team.list")["items"]
    assert call(orca, "doc.read", doc=doc, after=0)["through"] == 5
    print("PASS multi-board revocation, stale receipt fencing and unaffected peers")


SWIFT = r'''
@main struct RemoteWorkChecks {
    @MainActor static func main() async throws {
        let config = """
        Host * !private
          User ignored
        Host gpu gpu-alt
          HostName = gpu.example
          User worker
          Port 2202
          IdentityFile "~/.ssh/test key"
          ProxyJump bastion
        Host *.example
          HostName never
        Match user root
          Port 22
        Host staging
          HostName staging.internal # test
        """
        let profiles = SSHConfigImporter.parse(config)
        func digest(_ byte: UInt8) -> String {
            "SHA256:" + Data(repeating: byte, count: 32).base64EncodedString().dropLast()
        }
        let clientKey = digest(11), serverKey = digest(255)
        let keyLine = "debug1: Server host key: ssh-ed25519 \(serverKey)"
        let localLine = "debug1: loaded pubkey from file: ED25519 \(clientKey)"
        for eol in ["\r\n", "\n", "\r"] {
            let log = [localLine, keyLine, "debug1: Offering public key: ED25519 \(clientKey)", ""].joined(separator:eol)
            precondition(SSHHostKeyLog.fingerprint(in:log) == serverKey)
            precondition(SSHHostKeyLog.fingerprint(in:localLine + eol + "banner " + keyLine) == nil)
            precondition(SSHHostKeyLog.fingerprint(in:keyLine + eol + "debug1: Server host key: ssh-ed25519 \(clientKey)") == nil)
        }
        precondition(SSHHostKeyLog.fingerprint(in:String(keyLine.dropLast())) == nil)
        precondition(SSHHostKeyLog.fingerprint(in:keyLine + "debug1:") == nil)
        print("PASS server fingerprint excludes client keys and rejects malformed or conflicting SSH logs")
        precondition(profiles.map(\.label) == ["gpu","gpu-alt","staging"])
        var host = profiles[0]
        precondition(host.valid && host.port == 2202 && host.username == "worker" && host.hostname == "gpu.example")
        precondition(host.identityFile == "~/.ssh/test key" && host.proxyJump == "bastion")
        precondition(!host.sshEnabled && !host.syncRemoteCodex && host.allowWorkChat && host.allowWorkTerminal && host.allowCollaboration)
        let root = URL(fileURLWithPath:ProcessInfo.processInfo.environment["JARVIS_WORK_FIXTURE"]!)
        let store = RemoteHostStore(root:root)
        host.sshEnabled = true
        let migration = root.appendingPathComponent("legacy-profile")
        let sockets = migration.appendingPathComponent("sockets")
        try FileManager.default.createDirectory(at:sockets,withIntermediateDirectories:true)
        let keys = sockets.appendingPathComponent(host.id + ".known_hosts")
        let record = "gpu ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIAABAgMEBQYHCAkKCwwNDg8QERITFBUWFxgZGhscHR4f\n"
        var broken = host
        broken.hostKeyFingerprint = clientKey + "\r\ndebug1:"
        broken.runtimeHostID = "stable-host"
        broken.serverInstanceID = "server"
        broken.lastVerifiedAt = Date()
        precondition(RemoteHostStore(root:migration).save(broken))
        func recovered() -> String? { RemoteHostStore(root:migration).profile(broken.id)?.hostKeyFingerprint }
        precondition(recovered() == broken.hostKeyFingerprint)
        try record.write(to:keys,atomically:true,encoding:.utf8)
        try FileManager.default.setAttributes([.posixPermissions:0o600],ofItemAtPath:keys.path)
        precondition(recovered() == "SHA256:ZkAslGjFiUHdGf/WUL8rQvkib4PTvQatUV0OUQSncCA")
        var valid = broken
        valid.hostKeyFingerprint = serverKey
        precondition(SSHHostKeyLog.recoveredPin(for:valid,root:migration) == nil)
        valid = broken
        valid.serverInstanceID = nil
        precondition(SSHHostKeyLog.recoveredPin(for:valid,root:migration) == nil)
        try FileManager.default.setAttributes([.posixPermissions:0o666],ofItemAtPath:keys.path)
        precondition(recovered() == broken.hostKeyFingerprint)
        try (record + record).write(to:keys,atomically:true,encoding:.utf8)
        precondition(recovered() == broken.hostKeyFingerprint)
        print("PASS legacy CRLF pin recovery requires a private, unique key and a previously paired service")
        host.hostKeyFingerprint = serverKey
        host.serverInstanceID = "daemonA"
        precondition(store.save(host))
        let file = root.appendingPathComponent("hosts-v1.json")
        let attrs = try FileManager.default.attributesOfItem(atPath:file.path)
        precondition((attrs[.posixPermissions] as? NSNumber)?.intValue == 0o600)
        try host.verify(fingerprint:host.hostKeyFingerprint!,instance:"daemonA")
        do { try host.verify(fingerprint:"SHA256:zyxwvutsrqponmlkjihgf"); preconditionFailure() } catch RemoteFailure.untrusted {}
        do { try host.verify(fingerprint:host.hostKeyFingerprint!,instance:"daemonB"); preconditionFailure() } catch RemoteFailure.untrusted {}
        host.label = "GPU"
        precondition(store.save(host) && RemoteHostStore(root:root).profiles.first?.id == host.id)
        print("PASS real Swift SSH config importer, UUID persistence, private mode, changed SSH and daemon pins rejected")
        let work = WorkSession()
        work.folder = root
        precondition(work.selectHost(host) === work && work.memoryScope.mode == .off)
        work.changeMemory(.init(mode:.combined))
        precondition(work.memoryScope.mode == .off && work.memoryGrant == nil)
        work.surface = .desktop
        precondition(work.surface == .chat)
        work.draft = "stay on GPU"
        let next = work.selectHost(nil)!
        precondition(next !== work && next.draft.isEmpty && work.draft == "stay on GPU" && next.remoteServerID == nil)
        work.draft = ""
        let original = try work.updateSnapshot(includeTabs:false)
        var data = try JSONSerialization.jsonObject(with:JSONEncoder().encode(original)) as! JarvisNode.Object
        var current = data["current"] as! JarvisNode.Object
        current["memoryScope"] = ["mode":"combined","sources":[]] as JarvisNode.Object
        data["current"] = current
        let snapshot = try JSONDecoder().decode(WorkSession.UpdateSnapshot.self,from:JSONSerialization.data(withJSONObject:data))
        let resumed = WorkSession()
        try resumed.resumeUpdate(snapshot)
        precondition(resumed.memoryScope.mode == .off && resumed.remoteServerID == host.id)
        let desktop = WorkSession()
        desktop.surface = .desktop
        precondition(desktop.selectHost(host) == nil)
        print("PASS real WorkSession forced memory off on select, mutation and restore, desktop restriction and draft isolation")
        let rpc = WorkRPC(agent:.codex,folder:root,prompt:"test")
        rpc.remoteOpen(replay:false)
        precondition(rpc.nextPacket()?["method"] as? String == "initialize")
        rpc.accept(["id":1,"result":JarvisNode.Object()])
        _ = rpc.nextPacket()
        let start = rpc.nextPacket()!["params"] as! JarvisNode.Object
        precondition(start["dynamicTools"] == nil && start["config"] == nil)
        rpc.accept(["id":3,"result":["thread":["id":"test-root"]]])
        precondition(rpc.nextPacket()?["method"] as? String == "turn/start")
        let item: JarvisNode.Object = ["type":"agentMessage","id":"m","text":"remote answer"]
        rpc.accept(["method":"item/completed","params":["threadId":"test-root","item":item] as JarvisNode.Object])
        rpc.accept(["method":"turn/completed","params":["threadId":"test-root","turn":["id":"t","status":"completed"]] as JarvisNode.Object])
        let answer = try rpc.result()
        precondition(answer == "remote answer" && rpc.snapshot.root == "test-root")
        print("PASS remote Codex JSON-RPC initialization, scoped payload, real journal and final answer")
        let app = JarvisStore(dataFolder:root.appendingPathComponent("desk"))
        app.homeAccess = .full
        let origin = ChatLog(entries:[Entry(user:true,text:"Test")])
        app.desk.chats = [origin]; app.pending = origin.id
        let home = WorkSession()
        home.folder = root
        let plan = WorkChain(chat:origin.id,question:origin.entries[0].id,app:app,session:home)
        let request: JarvisNode.Object = ["action":"create","name":"Test","request_id":"create-once","sections":["Task"],
            "members":[["display_name":"Reviewer","agent":"claude","directory":root.path],
                       ["display_name":"GPU","agent":"codex","server_id":host.id]]]
        try AssistantChannel.validate("work_team",request)
        let first = try await plan.team(request,app:app)
        precondition(first["status"] as? String == "partial", "\(first)")
        precondition(RemoteHostStore.shared.save(host))
        let retry = try await plan.team(request,app:app)
        let replay = try await plan.team(request,app:app)
        precondition(retry["status"] as? String == "ready" && replay["id"] as? String == first["id"] as? String)
        let members = replay["members"] as! [JarvisNode.Object]
        precondition(members.count == 3 && members.filter { $0["display_name"] as? String == "Reviewer" }.count == 1)
        let id = members.first { $0["display_name"] as? String == "GPU" }!["id"] as! String
        let key = replay["id"] as! String
        let direct: JarvisNode.Object = ["task":"synthetic","request_id":"direct","host":host.id,"directory":"/srv/演示","memory_scope":"combined"]
        let send = try plan.invoke("work_send",arguments:direct,app:app)
        precondition(send["status"] as? String == "running" && send["memory_scope"] as? String == "off", "\(send)")
        let duplicate = try plan.invoke("work_send",arguments:direct,app:app)
        precondition(duplicate["replayed"] as? Bool == true && home.workers.count == 1)
        let worker = home.workers.values.first!
        precondition(worker.remoteDirectory == "/srv/演示" && worker.memoryScope.mode == .off && worker.memoryGrant == nil)
        worker.cancel() // Still on the same main-actor stack. No network or provider starts.
        print("PASS direct Home work_send remote-only routing, request replay and forced-off grant")
        let board = try await plan.document(["action":"create","team":key,"title":"Results","sections":["Ready"],"request_id":"second"],app:app)
        precondition(board["rev"] as? Int == 1)
        let remote = WorkTabs.shared.all.first { $0.node.actorID == id }!
        remote.active = true
        let bridge = try RemoteMemberBridge(work:remote,group:key)
        try await bridge.start()
        defer { bridge.listener.cancel() }
        func post(_ tool:String, _ who:String, _ token:String) async -> JarvisNode.Object? {
            var req = URLRequest(url:URL(string:"http://127.0.0.1:\(bridge.localPort)/peer")!)
            req.httpMethod = "POST"; req.timeoutInterval = 4
            req.setValue("Bearer " + token,forHTTPHeaderField:"Authorization")
            req.setValue("application/json",forHTTPHeaderField:"Content-Type")
            req.httpBody = try! JSONSerialization.data(withJSONObject:["tool":tool,"arguments":[String:String](),
                "group_id":key,"jarvis_session_id":who] as JarvisNode.Object)
            guard let (receipt,_) = try? await URLSession.shared.data(for:req) else { return nil }
            return WorkBridge.dict(receipt)
        }
        let accessible = await post("doc_list",id,bridge.token)
        precondition((accessible?["items"] as? [JarvisNode.Object])?.count == 2,"bridge: \(String(describing:accessible))")
        let forged = await post("doc_list","other",bridge.token)
        let noBearer = await post("doc_list",id,"wrong")
        let memory = await post("memory_search",id,bridge.token)
        precondition(forged == nil && noBearer == nil && memory == nil)
        remote.active = false
        _ = try await plan.team(["action":"remove_member","team":key,"member":id,"request_id":"revoke"],app:app)
        let after = try await plan.team(["action":"list"],app:app)
        let rows = after["items"] as! [JarvisNode.Object]
        precondition((rows[0]["members"] as! [JarvisNode.Object]).count == 2)
        await WorkGroupBoards.flush()
        remote.active = true
        let revoked = await post("doc_list",id,bridge.token)
        remote.active = false
        precondition(revoked == nil)
        print("PASS real loopback member bridge, bearer, actor and tool fences, immediate revocation")
        print("PASS Home work_team partial retry adds only missing members, board creation and member revocation")
    }
}
'''


def swift(root):
    env = dict(os.environ, HOME=str(root), CFFIXED_USER_HOME=str(root), JARVIS_WORK_FIXTURE=str(root),
               JARVIS_PROJECT_ROOT=str(root), NSUnbufferedIO="YES")
    env["DEVELOPER_DIR"] = subprocess.check_output(["bash", "Tools/developer-dir.sh"], cwd=ROOT, text=True).strip()
    shutil.copyfile(ROOT / "Resources/JarvisID/runtime.py", root / "runtime.py")
    app = ROOT / "Jarvis/JarvisApp.swift"
    client = ROOT / "Jarvis/RemoteRuntimeClient.swift"
    sources = sorted(str(p) for p in app.parent.glob("*.swift") if p not in (app, client))
    program = re.sub(r"@main struct JarvisDesktop .*?^}", "", app.read_text(), count=1, flags=re.M | re.S) + "\n" + client.read_text() + SWIFT
    binary = root / "remote-check"
    subprocess.run(["xcrun", "swiftc", "-parse-as-library", "-D", "JARVIS_ASSISTANT_FIXTURE", "-D", "JARVIS_WORK_TEST",
                    "-D", "JARVIS_MEMORY_TEST", "-whole-module-optimization", "-Onone", "-swift-version", "5",
                    "-target", os.uname().machine + "-apple-macos26.0", *sources, "-", "-o", str(binary)],
                   input=program, text=True, check=True, cwd=ROOT, env=dict(os.environ, DEVELOPER_DIR=env["DEVELOPER_DIR"]))
    subprocess.run([str(binary)], env=env, cwd=root, check=True, timeout=90)


if __name__ == "__main__":
    with tempfile.TemporaryDirectory(prefix="Jarvis-Remote-Team-") as tmp:
        protocol(Path(tmp) / "runtime")
        if sys.platform == "darwin":
            swift(Path(tmp))
        else:
            print("SKIP Swift integration requires macOS and Xcode")
