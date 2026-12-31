import Foundation
import CryptoKit
import JarvisMobileCore
@testable import DeskTwin

@MainActor final class Phone {
    let mac: Host
    let identity = MobileIdentity()
    let id = uid()
    var key: SymmetricKey?
    var client: RelayTransportClient!
    private var reader: Task<Void,Never>?
    var events = [MobileEnvelope]()
    private var mediaBatches = [Double]()
    // Every batch emits <=24 uplink frames including voice control. The
    // accelerated clock must respect the real per-socket limit in both
    // directions, even during hangups which have almost no downlink PCM.
    func paceMedia() async throws {
        while true {
            let now = uptime()
            mediaBatches.removeAll { now - $0 > 1050 }
            if mediaBatches.count < 7 { mediaBatches.append(now); return }
            try await sleepMS(max(2, Int(mediaBatches[0]+1052-now)))
        }
    }
    var routing: String { PhoneCrypto.deviceRoutingID(macIK:mac.store.macIK,clientIK:identity.ik) }
    var pinned: MobileHost { MobileHost(relay:nil,lan:mac.lab.phoneURL(mac.rid),
                                       ik:mac.store.macIK,pk:mac.store.macPK) }
    var outbox: URL { ev.scratch.appendingPathComponent("mobile-" + id + "/outbox.json") }
    init(_ mac: Host) { self.mac = mac }
    func pair(_ qr: PairingURI? = nil) async throws {
        let invitation: PairingURI
        if let qr { invitation = qr } else { invitation = try await mac.invite() }
        client = RelayTransportClient(pairing:invitation,identity:identity,deviceID:id,autoReconnect:false,requestTimeout:.seconds(5))
        try await connect()
        let shared = try await client.pushKey()
        key = shared
        try require(bytes(shared) == mac.store.device(id)?.pushKey && mac.store.invitation == nil)
        ev.secrets.insert(Base64URL.encode(bytes(shared)))
        try mac.store.policy(deviceID:id,maxAccess:.workspace,allowPrivateMemory:true)
    }
    func listen() async {
        reader?.cancel()
        let stream = await client.events()
        reader = Task { [weak self] in
            for await event in stream {
                guard !Task.isCancelled else { return }
                self?.events.append(event)
            }
        }
    }
    func connect() async throws {
        let before = uptime()
        try await client.connect()
        ev.measure("ws_handshake_ms",uptime()-before)
        try require(await client.sessionID != nil)
        await listen()
    }
    func signed(auto: Bool = false, timeout: Int = 6000) async throws {
        let old = await client?.sessionID
        await disconnect()
        client = RelayTransportClient(host:pinned,identity:identity,deviceID:id,autoReconnect:auto,requestTimeout:.milliseconds(timeout))
        try await connect()
        try require(await client.sessionID != old)
        try require(bytes(try await client.pushKey()) == bytes(try need(key)))
    }
    func attach() async throws { try await pair(); try await signed() }
    func disconnect() async {
        reader?.cancel()
        reader = nil
        await client?.disconnect()
    }
    @discardableResult func rpc(_ op: String,_ body: MobileBody = [:],id opID: String? = nil,base: Int? = nil) async throws -> MobileBody {
        let then = uptime()
        let reply = try await client.request(op:op,body:body,opId:opID,baseRev:base)
        ev.measure("rpc_ms",uptime()-then)
        return reply.body
    }
    @discardableResult func mutate(_ op: String,_ body: MobileBody,id opID: String = uid(),base: Int? = nil) async throws -> MobileBody {
        try await rpc(op,body,id:opID,base:base)
    }
    func expect(_ error: String, _ op: String, _ body: MobileBody) async throws {
        do {
            _ = try await mutate(op,body)
            throw Fault("unexpected success on \(op)")
        } catch MobileTransportError.rpc(let reason) {
            try require(reason == error,"expected \(error) got \(reason)")
        }
    }
    func nextEvent(_ name: String, ms: Int = 5000) async throws -> MobileEnvelope {
        try await waitUntil(name,ms:ms) { self.events.contains { $0.op == name } }
        return events.remove(at:try need(events.firstIndex { $0.op == name }))
    }
    func snapshot() async throws -> SyncSnapshot {
        let body = try await rpc("sync.snapshot")
        try require(body["next_offset"] == nil)
        return try JSONValue.object(body).decode(SyncSnapshot.self)
    }
    func pending() async throws -> [Wire] { try await mac.lab.pending(routing,id) }
    func drainOne(_ expected: String? = nil) async throws -> JarvisMobileCore.MobileNotificationPayload {
        let then = uptime()
        let items = try await pending()
        try require(items.count == 1 && items[0].mobileString("device_id") == id, "expected exactly one push, got \(items.count)")
        let enc = try need(items[0].mobileString("enc"))
        let result = try EncryptedPushCodec.decrypt(enc:enc,pushKey:need(key),deviceID:id)
        if let expected { try require(result.body == expected, "wrong push text") }
        ev.add("decrypted_pushes")
        ev.measure("pending_decrypt_ms",uptime()-then)
        return result
    }
    func notify(_ text: String,route: String = "work/test",kind: String = "work_done") async throws {
        let payload = DeskTwin.MobileNotificationPayload(kind:kind,title:"MemoraX Work",body:text,route:route)
        let result = try await mac.push.post(payload,deviceID:id)
        try require(result.mobileString("delivered") == "queued")
    }
}
func launch(_ prompt: String,_ access: String = "workspaceWrite") -> MobileBody {
    ["agent":"codex","cwd":"/tmp","memory_scope":"off","access":.string(access),"prompt":.string(prompt)]
}
func message(_ text: String, full: Bool = false) -> MobileBody {
    ["new_chat":true,"text":.string(text),"scope":.string(full ? "full" : "selected"),"attachments":[]]
}
