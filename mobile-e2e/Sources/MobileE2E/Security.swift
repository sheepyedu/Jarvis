import Foundation
import CryptoKit
import JarvisMobileCore
@testable import DeskTwin

// A second socket using the public core cipher allows deliberately invalid input
// without altering the production transport, client state or paired keys.
@MainActor private final class Probe {
    let socket: URLSessionWebSocketTask
    let mac: Host
    var cipher: E2EESessionCipher!
    init(_ host: Host,_ room: String) async throws {
        mac = host
        socket = host.session.webSocketTask(with:host.lab.socket(room,role:"client"))
        socket.resume()
        let status = try await readWire(socket)
        try require(status.mobileBool("host_online") == true)
    }
    func close() { socket.cancel(with:.goingAway,reason:nil) }
    func read() async throws -> Wire {
        let deadline = Task { [socket] in
            try await sleepMS(4000)
            socket.cancel(with:.goingAway,reason:nil)
        }
        defer { deadline.cancel() }
        while true {
            let value = try await readWire(socket)
            if value.mobileString("t") != "relay_status" { return value }
        }
    }
    func reject(_ hello: ClientHello, _ reason: String) async throws {
        let n = mac.rejects.count
        try await sendWire(socket,wire(hello))
        let reply = try await read()
        try require(reply.mobileString("t") == "rejected" && mac.rejects.count == n + 1 && mac.rejects.last == reason)
    }
    func signIn(_ phone: Phone) async throws -> ClientHello {
        let eph = PhoneCrypto.EphemeralKey()
        let hello = try PhoneCrypto.makeClientHello(identity:phone.identity,ephemeral:eph,
                            deviceID:phone.id,deviceName:"Probe",macIK:mac.store.macIK)
        try await sendWire(socket,wire(hello))
        let server = try await decode(read(),ServerHello.self)
        try PhoneCrypto.verifyServerHello(server,client:hello,macIK:mac.store.macIK,macPK:mac.store.macPK)
        cipher = try E2EESessionCipher(keys:PhoneCrypto.sessionKeys(identity:phone.identity,ephemeral:eph,
                                            client:hello,server:server,role:.client),role:.client)
        return hello
    }
    func packet() throws -> EncryptedFrame {
        try cipher.encrypt(CoreJSON.encoder().encode(MobileEnvelope(kind:.ping,op:"ping")))
    }
    func pong(_ frame: EncryptedFrame) async throws {
        try await sendWire(socket,wire(frame))
        let reply = try await decode(read(),EncryptedFrame.self)
        let msg = try CoreJSON.decoder().decode(MobileEnvelope.self,from:cipher.decrypt(reply))
        try require(msg.kind == .pong && msg.op == "ping")
    }
    func rejectedFrame(_ frame: EncryptedFrame,_ reason: String) async throws {
        let count = mac.requests.count, n = mac.rejects.count
        try await sendWire(socket,wire(frame))
        try await waitUntil(reason) { self.mac.rejects.count > n }
        try require(mac.requests.count == count && mac.rejects.last == reason)
    }
}

@MainActor func security(_ lab: RelayLab) async throws {
    try await ev.test("A","vectors","Node fixtures vs iOS and compiled Mac implementation") { try crossCheckVectors() }
    let mac = try Host(lab), other = try Host(lab)
    defer { mac.close(); other.close() }
    try await mac.open(); try await other.open()
    let a = Phone(mac), b = Phone(mac), c = Phone(other)
    let qr = try await mac.invite()
    let ephemeral = PhoneCrypto.EphemeralKey()
    func proof(_ code: Data, now: Date = Date()) throws -> ClientHello {
        let psk = try PhoneCrypto.pairPSK(pairSecret:code,macIK:qr.ik,macPK:qr.pk)
        return try PhoneCrypto.makeClientHello(identity:MobileIdentity(),ephemeral:ephemeral,
                deviceID:uid(),deviceName:"Probe",macIK:qr.ik,pairPSK:psk,ts:Int64(now.timeIntervalSince1970))
    }
    try await ev.test("A","pair rejection","Expired QR rejected by Core") {
        do {
            _ = try PairingURI(qr.encode(),now:Date(timeIntervalSince1970:Double(qr.exp)))
            throw Fault("accepted expired QR")
        } catch MobileProtocolError.expired {}
    }
    let attempt = try await Probe(mac,qr.rid)
    defer { attempt.close() }
    try await ev.test("A","pair rejection","Expired at Mac with fresh timestamp") {
        mac.skew = 605
        defer { mac.skew = 0 }
        try await attempt.reject(proof(qr.code,now:Date().addingTimeInterval(605)),"unauthenticated")
    }
    try await ev.test("A","pair rejection","Wrong proof on the correct live QR room") {
        try await attempt.reject(proof(PhoneCrypto.randomSecret()),"unauthenticated")
        try require(mac.store.devices.isEmpty)
    }
    try await ev.test("A","pair rejection","Correct secret with stale hello timestamp") {
        try await attempt.reject(proof(qr.code,now:Date().addingTimeInterval(-200)),"unauthenticated")
    }
    for (i,p) in [a,b,c].enumerated() {
        try await ev.test("A","QR pairing","Pair iPhone \(i+1) in invitation room") {
            try await p.pair(i == 0 ? qr : nil)
            let s = try await p.snapshot()
            try require(s.devices.first?.id == p.id && s.maxMobileAccess == .workspaceWrite)
        }
        try await ev.test("A","reauth","Reauthenticate iPhone \(i+1) in host room") {
            try await p.signed()
            try require(try await p.snapshot().devices.first?.id == p.id)
        }
    }
    try await ev.test("A","pair rejection","Previously consumed pairing code") {
        try await attempt.reject(proof(qr.code),"unauthenticated")
        try require(mac.store.devices.count == 2 && other.store.devices.count == 1)
    }
    let probe = try await Probe(mac,mac.rid)
    defer { probe.close() }
    try await ev.test("A","reauth","Wrong signing identity cannot replace a paired device") {
        let forged = try PhoneCrypto.makeClientHello(identity:MobileIdentity(),ephemeral:ephemeral,
                deviceID:a.id,deviceName:"Probe",macIK:qr.ik)
        try await probe.reject(forged,"unauthenticated")
    }
    let signed = try await probe.signIn(a)
    try await ev.test("A","reauth","Signed hello nonce replay on another socket") {
        let p = try await Probe(mac,mac.rid)
        defer { p.close() }
        try await p.reject(signed,"replay")
    }
    let first = try probe.packet()
    try await ev.test("A","frame validation","GCM tag failure leaves original sequence usable") {
        var bad = first
        var bytes = try need(Data(base64Encoded:first.ct))
        bytes[bytes.count-1] ^= 1
        bad.ct = bytes.base64EncodedString()
        try await probe.rejectedFrame(bad,"tag")
        try await probe.pong(first)
    }
    try await ev.test("A","frame validation","Duplicate sequence dropped") {
        try await probe.rejectedFrame(first,"replay")
    }
    try await ev.test("A","frame validation","Reordered authenticated frames inside replay window") {
        let left = try probe.packet(), right = try probe.packet()
        try await probe.pong(right); try await probe.pong(left)
        try await probe.rejectedFrame(left,"replay")
    }
    try await ev.test("A","frame validation","Unseen old frame outside replay window") {
        let expired = try probe.packet()
        for _ in 0..<64 { _ = try probe.packet() }
        try await probe.pong(probe.packet())
        try await probe.rejectedFrame(expired,"replay")
    }
    probe.close()
    for (i,p) in [a,c].enumerated() {
        let marker = String(i)
        try await ev.test("A","isolated writes","Send encrypted chat on Mac \(i+1)") {
            p.mac.streamEvents = true
            defer { p.mac.streamEvents = false }
            let text = ev.tag("chat") + marker
            let result = try await p.mutate("chat.send",message(text))
            try require(result["chat_id"]?.string != nil)
            let delta = try await p.nextEvent("chat.delta")
            let done = try await p.nextEvent("chat.done")
            try require(delta.body["text"]?.string == text && done.body["chat_id"] == result["chat_id"])
        }
        try await ev.test("A","isolated writes","Create encrypted todo on Mac \(i+1)") {
            let text = ev.tag("todo") + marker
            let body = try await p.mutate("todo.create",["text":.string(text)])
            try require(body["rev"] == 1 && p.mac.desk.desk.todos.first?.text == text)
        }
        try await ev.test("A","isolated writes","Launch limited Work on Mac \(i+1)") {
            let text = ev.tag("work") + marker
            let body = try await p.mutate("work.launch",launch(text))
            let job = try need(body["session_id"]?.string)
            try require(p.mac.desk.lines[job]?.first?.mobileString("text") == text)
        }
    }
    for (i,p) in [a,b,c].enumerated() {
        try await ev.test("A","room isolation","iPhone \(i+1) sees only the intended Mac") {
            let x = try await p.snapshot()
            let marker = i == 2 ? "1" : "0"
            try require(x.chats.count == 1 && x.todos.count == 1 && x.workSessions.count == 1)
            try require(x.chats[0].preview == ev.tag("chat")+marker && x.todos[0].text == ev.tag("todo")+marker)
            try require(x.workSessions[0].title == ev.tag("work")+marker)
            try require(p.events.allSatisfy { $0.op != "chat.delta" || $0.body["text"]?.string == ev.tag("chat")+marker })
        }
    }
    let hidden = ev.tag("private")
    mac.desk.memories.append(MemoryRecord(title:hidden,body:hidden,category:.knowledge,isPrivate:true))
    mac.desk.desk.todos.append(JournalTodo(text:hidden,privateTaskID:mac.desk.memories[0].id))
    for (i,p) in [a,b].enumerated() {
        try await ev.test("A","privacy","Private memory and reminder absent from device \(i+1)") {
            let s = try await p.rpc("sync.snapshot")
            try require(try CoreJSON.encoder().encode(s).range(of:Data(hidden.utf8)) == nil)
            try require(s["memories"]?.array?.isEmpty == true && s["todos"]?.array?.count == 1)
        }
    }
    let include: MobileBody = ["include_private":true]
    // Legacy protocol compatibility. The shipping iPhone UI never requests this lease.
    try await ev.test("A","lease","Legacy private list requires a valid session lease") { try await a.expect("private_locked","memory.list",include) }
    try await ev.test("A","lease","Reject invalid attestation") {
        try await a.expect("private_locked","memory.unlock_private",[
            "challenge_sig":.string(Base64URL.encode(Data(repeating:0,count:64))),
            "biometric_attestation_ts":.int(Int(Date().timeIntervalSince1970*1000))])
    }
    let stamp = Date()
    try await ev.test("A","lease","Valid legacy grant and signed proof yield a five-minute volatile lease") {
        let reply = try await a.client.unlockPrivate(attestedAt:stamp)
        try require(reply.body["lease_seconds"] == 300 && reply.body["never_cache"] == true)
    }
    try await ev.test("A","lease","Replay of signed unlock denied") {
        do {
            _ = try await a.client.unlockPrivate(attestedAt:stamp)
            throw Fault("unlock replay accepted")
        } catch MobileTransportError.rpc("private_locked") {}
    }
    try await ev.test("A","lease","Private list limited to the session holding the legacy lease") {
        let values = try await a.rpc("memory.list",include)
        try require(values["never_cache"] == true && values["memories"]?.array?.first?["body"]?.string == hidden)
    }
    try await ev.test("A","lease","Second session cannot reuse the legacy lease") { try await b.expect("private_locked","memory.list",include) }
    try await ev.test("A","lease","Lease expires on host clock at +301 s") {
        mac.skew = 301
        defer { mac.skew = 0 }
        try await a.expect("private_locked","memory.list",include)
    }
    try await ev.test("A","access","Reject fullAccess above workspaceWrite") {
        try await a.expect("invalid_access","work.launch",launch("deny","fullAccess"))
        try require(mac.desk.work.count == 1)
    }
    try await ev.test("A","access","Reject full chat above permission ceiling") {
        try await b.expect("invalid_access","chat.send",message("deny",full:true))
        try require(mac.desk.desk.chats.count == 1)
    }
    for (i,p) in [a,b,c].enumerated() {
        try await ev.test("A","push registration","Register opaque token for device \(i+1)") {
            let body: Wire = ["rid":p.routing,"device_id":p.id,"device_token":ev.tag("token")+String(i),
                              "host_secret_hash":Native.digest(Data(p.id.utf8))]
            let response = try await lab.request(lab.base+"/v1/push/register",post:body)
            try require(response.mobileBool("ok") == true)
        }
    }
    try await ev.test("A","push registration","Registration rejects changed owner") {
        let body: Wire = ["rid":a.routing,"device_id":a.id,"device_token":ev.tag("token"),
                          "host_secret_hash":Native.digest(Data(uid().utf8))]
        _ = try await lab.request(lab.base+"/v1/push/register",post:body,status:403)
    }
    for (i,kind) in JarvisMobileCore.MobileNotificationPayload.Kind.allCases.enumerated() {
        let p = [a,b,c][i%3]
        try await ev.test("A","encrypted push","Round trip \(kind.rawValue)") {
            let text = ev.tag("push") + String(i)
            try await p.notify(text,route:"case/\(i)",kind:kind.rawValue)
            let value = try await p.drainOne(text)
            try require(value.kind == kind && value.route == "case/\(i)")
            try require(try await p.pending().isEmpty)
        }
    }
    try await ev.test("A","push isolation","Wrong room cannot drain, wrong key and AAD cannot decrypt") {
        try await a.notify(ev.tag("push"))
        try require(try await lab.pending(c.routing,a.id).isEmpty)
        let packet = try await a.pending()
        let enc = try need(packet.first?.mobileString("enc"))
        for (key,id) in [(b.key!,a.id),(a.key!,b.id)] {
            do {
                _ = try EncryptedPushCodec.decrypt(enc:enc,pushKey:key,deviceID:id)
                throw Fault("accepted push for wrong recipient")
            } catch CryptoKitError.authenticationFailure {}
        }
        try require(try EncryptedPushCodec.decrypt(enc:enc,pushKey:a.key!,deviceID:a.id).body == ev.tag("push"))
        ev.add("decrypted_pushes")
    }
    try await ev.test("A","revoke","Live encrypted revoke notice terminates client") {
        let start = uptime()
        try await mac.revoke(b.id)
        try await waitUntil("revoked") { await b.client.state == .revoked }
        ev.measure("revoke_notice_ms",uptime()-start)
        try require(await b.client.sessionID == nil)
        try require(mac.store.devices.first(where: { $0.id == b.id })?.pushKey.isEmpty == true)
    }
    try await ev.test("A","revoke","New client and valid signature still rejected after revocation") {
        let count = mac.rejects.count
        let fresh = RelayTransportClient(host:b.pinned,identity:b.identity,deviceID:b.id,autoReconnect:false)
        do { try await fresh.connect(); throw Fault("revoked reauth succeeded") }
        catch is DecodingError {}
        try require(mac.rejects.count == count+1 && mac.rejects.last == "revoked")
    }
    try await ev.test("A","revoke","No post-revocation push can be generated") {
        do { try await b.notify("revoked"); throw Fault("post-revoke push accepted") }
        catch MobileError.revoked {}
        try require(try await b.pending().isEmpty)
    }
    try await ev.test("A","revoke","Unaffected device can still receive push") {
        try await a.mutate("push.test",[:])
        let result = try await a.drainOne()
        try require(result.kind == .syncAlert)
    }
    for p in [a,b,c] { await p.disconnect() }
    try mac.check(); try other.check()
    try await ev.test("A","production gateway","Unmodified Mac gateway pairs, persists todo and serves signed snapshot") {
        try await realGateway(lab)
    }
}

@MainActor private func realGateway(_ lab: RelayLab) async throws {
    let backend = MobileTestBackend()
    let gateway = MobileGateway(root:ev.scratch.appendingPathComponent("gateway"),backend:backend,loopback:true)
    defer { gateway.stop() }
    try gateway.store.configure(relayURL:lab.base,accessToken:"")
    try gateway.store.setEnabled(true)
    try await waitUntil("Mac gateway host room") { gateway.relayConnected }
    let token = try gateway.store.pairing(lan:"",name:"Gateway")
    ev.secrets.insert(Native.encode(token.code))
    try await waitUntil("Mac gateway invitation room") { gateway.pairingRelayReady }
    let qr = try PairingURI(lan:lab.phoneURL(token.rid),rid:token.rid,pk:token.macPK,ik:token.macIK,
                            code:token.code,exp:token.expires)
    let identity = MobileIdentity(), id = uid()
    let first = RelayTransportClient(pairing:qr,identity:identity,deviceID:id,autoReconnect:false)
    try await first.connect()
    let write = try await first.request(op:"todo.create",body:["text":.string(ev.tag("todo"))],opId:uid())
    try require(backend.desk.todos.count == 1)
    await first.disconnect()
    let pin = MobileHost(relay:nil,lan:lab.phoneURL(gateway.store.hostRID),ik:token.macIK,pk:token.macPK)
    let next = RelayTransportClient(host:pin,identity:identity,deviceID:id,autoReconnect:false)
    try await next.connect()
    let snapshot = try await next.request(op:"sync.snapshot")
    try require(snapshot.body["todos"]?.array?.first?["id"] == write.body["todo_id"])
    await next.disconnect()
}
