import AppKit
import CryptoKit
import Darwin
import Foundation
import Network
#if canImport(JarvisMobileCore)
import JarvisMobileCore
#endif

private struct MobileCheckFailure: Error { let reason: String }

@MainActor private final class MobileCheckClient {
    let identity = MobileCrypto.Signing(), key = MobileCrypto.Agreement()
    let id = UUID().uuidString
    let session: URLSession
    var cipher: MobileCipher?
    var socket: URLSessionWebSocketTask?
    var events = [MobileJSON]()
    var ik: Data { identity.publicKey.rawRepresentation }
    var pk: Data { key.publicKey.rawRepresentation }
    init() {
        let config = URLSessionConfiguration.ephemeral
        config.connectionProxyDictionary = [:]
        config.urlCache = nil
        config.timeoutIntervalForRequest = 8
        session = URLSession(configuration: config)
    }
    func send(_ frame: MobileJSON) async throws {
        guard let socket else { throw MobileError.unavailable }
        try await socket.send(.string(String(decoding: try frame.mobileData(), as: UTF8.self)))
    }
    func receive() async throws -> MobileJSON {
        guard let socket else { throw MobileError.unavailable }
        let packet = try await socket.receive()
        switch packet {
        case .string(let string): return try MobileCrypto.json(Data(string.utf8))
        case .data(let data): return try MobileCrypto.json(data)
        @unknown default: throw MobileError.malformed
        }
    }
    func connect(_ invite: MobilePairingURI, pair: Bool, relay: URL? = nil) async throws {
        socket?.cancel(with: .goingAway, reason: nil)
        cipher = nil
        let ws = session.webSocketTask(with: relay ?? URL(string: invite.lan)!)
        ws.resume()
        socket = ws
        let eph = MobileCrypto.Agreement(), nonce = MobileCrypto.random(16)
        let pub = eph.publicKey.rawRepresentation
        let ts = UInt64(Date().timeIntervalSince1970)
        let suffix = pub + nonce + MobileCrypto.be(ts)
        var hello: MobileJSON = ["t": "hello", "v": 1, "device_name": "Test phone", "device_id": id,
            "client_ik": MobileCrypto.encode(ik), "client_pk": MobileCrypto.encode(pk),
            "client_eph": MobileCrypto.encode(pub), "nonce": MobileCrypto.encode(nonce), "ts": ts]
        if pair {
            let psk = HKDF<SHA256>.deriveKey(inputKeyMaterial: .init(data: invite.code),
                salt: Data("jarvis-pair-v1".utf8), info: invite.macIK + invite.macPK, outputByteCount: 32)
            hello["pair_proof"] = MobileCrypto.encode(Data(HMAC<SHA256>.authenticationCode(for: ik + pk + suffix, using: psk)))
        } else {
            let signed = Data("jarvis-reauth-v1:".utf8) + invite.macIK + suffix
            hello["sig"] = try MobileCrypto.encode(identity.signature(for: signed))
        }
        try await send(hello)
        var answer = try await receive()
        while answer.mobileString("t") == "relay_status" { answer = try await receive() }
        guard answer.mobileString("t") == "server_hello", answer.mobileString("mac_ik") == MobileCrypto.encode(invite.macIK),
              answer.mobileString("mac_pk") == MobileCrypto.encode(invite.macPK), let sid = answer.mobileString("session_id")
        else { throw MobileError.unauthenticated }
        let macEph = try MobileCrypto.decode(answer.mobileString("mac_eph"), length: 32)
        let serverNonce = try MobileCrypto.decode(answer.mobileString("server_nonce"), length: 16)
        let signature = try MobileCrypto.decode(answer.mobileString("server_sig"), length: 64)
        let message = Data("jarvis-srv-hello-v1:".utf8) + ik + pub + macEph + nonce + serverNonce
        guard try Curve25519.Signing.PublicKey(rawRepresentation: invite.macIK).isValidSignature(signature, for: message)
        else { throw MobileError.unauthenticated }
        let keys = try MobileCrypto.sessionKeys(ephemeral: MobileCrypto.agree(eph, macEph),
            persistent: MobileCrypto.agree(key, invite.macPK), nonce: nonce, serverNonce: serverNonce, sid: sid)
        cipher = try MobileCipher(sid: sid, keys: keys, server: false)
    }
    func next() async throws -> MobileJSON {
        var frame = try await receive()
        while frame.mobileString("t") == "relay_status" { frame = try await receive() }
        guard let message = try cipher?.open(frame) else { throw MobileError.unauthenticated }
        return message
    }
    func request(_ op: String, _ body: MobileJSON = [:], opID: String? = nil, base: Int64? = nil) async throws -> MobileJSON {
        let id = UUID().uuidString
        var envelope: MobileJSON = ["op": op, "id": id, "kind": "req", "ts": Int64(Date().timeIntervalSince1970 * 1000), "body": body]
        envelope["base_rev"] = base
        envelope["op_id"] = opID
        guard let frame = try cipher?.seal(envelope) else { throw MobileError.unavailable }
        try await send(frame)
        while true {
            let reply = try await next()
            if reply.mobileString("id") == id, let result = reply["body"] as? MobileJSON { return result }
            events.append(reply)
        }
    }
    func close() {
        socket?.cancel(with: .goingAway, reason: nil)
        session.invalidateAndCancel()
    }
}

@MainActor private final class MobileMockRelay {
    let listener: NWListener
    var raw = Data(), body = Data(), headers = ""
    init() throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        listener = try NWListener(using: parameters)
        listener.newConnectionHandler = { [weak self] connection in
            MainActor.assumeIsolated {
                connection.start(queue: .main)
                self?.read(connection)
            }
        }
        listener.start(queue: .main)
    }
    func read(_ connection: NWConnection) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16384) { [weak self] bytes, _, _, _ in
            MainActor.assumeIsolated {
                guard let self, let bytes else { connection.cancel(); return }
                self.raw.append(bytes)
                guard let range = self.raw.range(of: Data("\r\n\r\n".utf8)) else { self.read(connection); return }
                self.headers = String(decoding: self.raw[..<range.lowerBound], as: UTF8.self)
                let line = self.headers.lowercased().components(separatedBy: "\r\n").first { $0.hasPrefix("content-length:") }
                let size = Int(line?.split(separator: " ").last ?? "") ?? 0
                if self.raw.count < range.upperBound + size { self.read(connection); return }
                self.body = Data(self.raw[range.upperBound...])
                let response = #"{"ok":true,"delivered":"queued","mode":"mock"}"#
                let head = "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: \(response.utf8.count)\r\nConnection: close\r\n\r\n"
                connection.send(content: Data((head + response).utf8), completion: .contentProcessed { _ in connection.cancel() })
            }
        }
    }
}

@MainActor @main struct MobileGatewayChecks {
    private static var count = 0
    private static func check(_ ok: Bool, _ label: String) throws {
        guard ok else { throw MobileCheckFailure(reason: label) }
        count += 1
        print("PASS \(count)  \(label)")
    }
    private static func rejects(_ label: String, _ operation: () throws -> Void) throws {
        do { try operation() } catch { try check(true, label); return }
        throw MobileCheckFailure(reason: label)
    }
    private static func wait(_ condition: () -> Bool) async throws {
        for _ in 0..<300 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        throw MobileCheckFailure(reason: "Listener timed out")
    }
    private static func hex(_ value: Data) -> String { value.map { String(format: "%02x", $0) }.joined() }
    private static func vectors() throws {
        let code = Data(0..<32), ik = Data(32..<64), pk = Data(64..<96)
        let sid = "00000000-0000-4000-8000-000000000001"
        // Frozen independent Python hashlib/hmac vectors, bytes 00...5f.
        try check(MobileCrypto.routingID(code) == "75ce54eec293676f5f85b64c34cbd694ff1dfad3a16948df74894df55087c3ba", "QR routing vector")
        try check(MobileCrypto.hostID(ik) == "b6669c42325f27f617099851507b85b541713f968a5a8892cbf29f70c243fc62", "host routing vector")
        try check(MobileCrypto.deviceID(ik, pk) == "0f5d555a1cb8f7bbea25b9d571d36b48cdffffa2bd237983f03505ed2c7a62f8", "device routing vector")
        try check(hex(MobileCrypto.pairPSK(code, macIK: ik, macPK: pk)) == "95ed294ff00a59c50441c70dbea1bd80ac3280d6a3f981cce03d1df56d495bbb", "pair PSK vector")
        try check(hex(MobileCrypto.pushKey(code, macIK: ik, clientIK: pk)) == "fa862ddf83b2eae7563ff16e23da147f1b76e70fd468290f73f0da2d0caf287a", "push vector")
        let keys = MobileCrypto.sessionKeys(ephemeral: code, persistent: pk, nonce: ik.prefix(16), serverNonce: ik.suffix(16), sid: sid)
        try check(hex(keys.c2s) == "63b39f9f92b43c73ed4336f52da23953bdc56ddba394820f8cdfae3ae182940f" &&
                  hex(keys.s2c) == "611ebff19f815b8d08edd0cd18396e764db1d686e0ae93777365802d50d0b7ea", "both session key vectors")
        var tx = try MobileCipher(sid: sid, keys: keys, server: false)
        var rx = try MobileCipher(sid: sid, keys: keys, server: true)
        let frames = try (1...66).map { try tx.seal(["n": $0]) }
        var forged = frames[65]
        forged["ct"] = Data(repeating: 2, count: 22).base64EncodedString()
        try rejects("corrupt GCM tag does not poison receive window") { _ = try rx.open(forged) }
        try check(try rx.open(frames[0]).mobileInt("n") == 1, "first sequence accepted")
        try rejects("duplicate rejected") { _ = try rx.open(frames[0]) }
        try check(try rx.open(frames[65]).mobileInt("n") == 66 && rx.open(frames[2]).mobileInt("n") == 3, "out-of-order window edge accepted")
        try rejects("64-slot window expires older sequence") { _ = try rx.open(frames[1]) }
        var zero = frames[1]; zero["seq"] = 0
        try rejects("zero sequence rejected") { _ = try rx.open(zero) }
        try rejects("reflected frame rejected") { _ = try tx.open(frames[2]) }
        let uri = MobilePairingURI(relay: "https://relay.example.com", lan: "ws://192.168.1.2:47910",
            macPK: pk, macIK: ik, code: code, expires: Int64(Date().timeIntervalSince1970) + 600, name: "杨的 Mac & +")
        try check(try MobilePairingURI.parse(uri.link) == uri && uri.link.contains("https%3A%2F%2F"), "pair URI round trip")
        try rejects("expired QR rejected") { _ = try MobilePairingURI.parse(uri.link, now: Date().addingTimeInterval(601)) }
        try rejects("ambiguous QR rejected") { _ = try MobilePairingURI.parse(uri.link + "&v=1") }
        try rejects("tampered routing ID rejected") { _ = try MobilePairingURI.parse(uri.link.replacingOccurrences(of: uri.rid, with: "abc")) }
    }

    static func main() async {
        setbuf(stdout, nil)
        do {
            let home = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
            guard home.path.contains("/JarvisMobileChecks."), home.lastPathComponent == "home",
                  FileManager.default.homeDirectoryForCurrentUser.resolvingSymlinksInPath().path == home.resolvingSymlinksInPath().path
            else { throw MobileCheckFailure(reason: "Home is not isolated") }
            DispatchQueue.global().asyncAfter(deadline: .now() + 90) {
                FileHandle.standardError.write(Data("FAIL Gateway deadline\n".utf8))
                exit(2)
            }
            try vectors()
            try await run(home)
            try await liveBridge(home.appendingPathComponent("live"))
            #if canImport(JarvisMobileCore)
            try await phoneCore(home.appendingPathComponent("core"))
            #endif
            try await relayLoopback(home.appendingPathComponent("relay"))
            print("PASS \(count)/\(count) mobile gateway checks (100%)")
        } catch {
            let message = (error as? MobileCheckFailure)?.reason ?? String(describing: type(of: error)) + " / " + ((error as? MobileError)?.rawValue ?? "transport")
            print("FAIL after \(count) checks: \(message)")
            exit(1)
        }
    }

    private static func run(_ root: URL) async throws {
        let backend = MobileTestBackend()
        let gateway = MobileGateway(root: root, backend: backend, loopback: true)
        let phone = MobileCheckClient(), store = gateway.store
        defer { phone.close(); gateway.stop() }
        try check(!store.enabled && !store.storageError && gateway.port == nil, "disabled on first run")
        try store.setEnabled(true)
        try await wait { gateway.port != nil }
        try check(gateway.lanURL.hasPrefix("ws://127.0.0.1:"), "real loopback NWListener")
        let first = try store.pairing(lan: gateway.lanURL, name: "Test")
        let expired = try store.pairing(lan: gateway.lanURL, now: Date().addingTimeInterval(601))
        try check(first.code != expired.code && store.qrImage != nil, "QR rendered and expired secret rotated")
        let invite = try store.pairing(lan: gateway.lanURL, refresh: true)
        let path = root.appendingPathComponent("mobile")
        func mode(_ url: URL) throws -> Int {
            try (FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber)?.intValue ?? -1
        }
        try check(try mode(path) == 0o700 && mode(path.appendingPathComponent("pairing-v1.json")) == 0o600, "0700 directory and 0600 key file")
        try await phone.connect(invite, pair: true)
        try check(store.invitation == nil && gateway.online.contains(phone.id) && store.devices.count == 1, "WebSocket handshake, signed server response, single-use QR")
        let repeatPhone = MobileCheckClient()
        var blocked = false
        do { try await repeatPhone.connect(invite, pair: true) } catch { blocked = true }
        repeatPhone.close()
        try check(blocked && store.devices.count == 1, "a second client cannot spend the QR")
        let cancelled = try store.pairing(lan: gateway.lanURL, refresh: true)
        store.cancelPairing()
        let cancelledPhone = MobileCheckClient()
        var refused = false
        do { try await cancelledPhone.connect(cancelled, pair: true) } catch { refused = true }
        cancelledPhone.close()
        try check(refused && store.devices.count == 1 && store.invitation == nil && gateway.online.contains(phone.id),
                  "cancelling an extra invitation blocks it without disconnecting existing devices")
        let snap = try await phone.request("sync.snapshot")
        try check(snap.mobileInt("sync_cursor") == 0 && snap.mobileString("max_mobile_access") == "readOnly", "real encrypted snapshot and default cap")
        try await phone.connect(invite, pair: false)
        let ack = try await phone.request("sync.ack", ["cursor": 0])
        try check(ack.mobileInt("cursor") == 0, "signed reauthentication and encrypted acknowledgment")
        try await mutations(phone, backend, gateway, root)
        try await privacy(phone, backend, gateway, root)
        try await voiceChecks(phone, gateway)
        try await pushChecks(phone, invite, store, root)
        try check(try mode(path.appendingPathComponent("sync-v1.json")) == 0o600 &&
            mode(path.appendingPathComponent("receipts-v1.json")) == 0o600, "sync metadata and receipts are owner-only")
        try store.revoke(deviceID: phone.id)
        var notice: MobileJSON?
        for _ in 0..<100 {
            let message = try await phone.next()
            if message.mobileString("op") == "device.revoke_notice" { notice = message; break }
        }
        try check(notice != nil && !gateway.online.contains(phone.id) && store.devices[0].pushKey.isEmpty, "encrypted revoke notice before close and push key cleared")
        blocked = false
        do { _ = try await phone.next() } catch { blocked = true }
        try check(blocked, "revocation closes live socket")
        blocked = false
        do { try await phone.connect(invite, pair: false) } catch { blocked = true }
        try check(blocked, "revoked signing identity cannot reauthenticate")
        let restored = MobilePairingStore(root: root)
        try check(restored.devices.first?.revoked == true && restored.macIK == invite.macIK && restored.macPK == invite.macPK, "identity and revocation survive restart")
        try store.setEnabled(false)
        try check(gateway.port == nil && !store.enabled, "master switch stops listener")
        let badRoot = root.appendingPathComponent("symlink-check")
        try FileManager.default.createDirectory(at: badRoot, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: badRoot.appendingPathComponent("mobile"), withDestinationURL: path)
        try check(MobilePairingStore(root: badRoot).storageError, "symlinked storage fails closed")
    }

    private static func mutations(_ phone: MobileCheckClient, _ backend: MobileTestBackend,
                                  _ gateway: MobileGateway, _ root: URL) async throws {
        let create = UUID().uuidString, launch = UUID().uuidString
        let task: MobileJSON = ["agent": "codex", "access": "readOnly", "cwd": "/tmp", "memory_scope": "off", "prompt": "Test work"]
        var ids = Set<String>(), jobs = Set<String>(), retries = 0
        for _ in 0..<5 {
            let todo = try await phone.request("todo.create", ["text": "One"], opID: create)
            let work = try await phone.request("work.launch", task, opID: launch)
            if let id = todo.mobileString("todo_id") { ids.insert(id) }
            if let id = work.mobileString("session_id") { jobs.insert(id) }
            if todo.mobileBool("deduped") == true && work.mobileBool("deduped") == true { retries += 1 }
        }
        try check(backend.desk.todos.count == 1 && ids.count == 1, "five todo creates produce one todo")
        try check(backend.work.count == 1 && jobs.count == 1 && retries == 4, "five launches produce one Work session and four original receipts")
        guard let id = ids.first, let job = jobs.first, let device = gateway.store.device(phone.id) else { throw MobileError.not_found }
        let restarted = MobileSyncCoordinator(root: root, backend: backend)
        let result = try await restarted.handle(["op": "todo.create", "op_id": create, "body": ["text": "One"]], device: device, sid: "second")
        try check(result.mobileBool("deduped") == true && result.mobileString("todo_id") == id && backend.desk.todos.count == 1, "receipt replay survives coordinator restart")
        let stale = try await restarted.handle(["op": "work.launch", "ts": Int64(Date().addingTimeInterval(-400).timeIntervalSince1970 * 1000),
            "op_id": UUID().uuidString, "body": task], device: device, sid: "second")
        try check(stale.mobileBool("needs_confirm") == true && backend.work.count == 1, "stale offline work held for confirmation")
        var escalated = task
        escalated["access"] = "fullAccess"
        let rejection = try await phone.request("work.launch", escalated, opID: UUID().uuidString)
        try check(rejection.mobileString("error") == "invalid_access" && backend.work.count == 1, "permission escalation denied")
        escalated["access"] = "bogus"
        let unknown = try await phone.request("work.launch", escalated, opID: UUID().uuidString)
        try check(unknown.mobileString("error") == "invalid_access", "unknown permissions fail closed")
        let due = Date(timeIntervalSince1970: 1_900_000_000)
        backend.desk.todos[0].due = due
        let merged = try await phone.request("todo.update", ["todo_id": id, "patch": ["text": "Phone"]], opID: UUID().uuidString, base: 1)
        try check(merged.mobileInt("rev") == 3 && backend.desk.todos[0].due == due && backend.desk.todos[0].text == "Phone",
                  "Mac due + phone text merge at revision 3")
        backend.desk.todos[0].text = "Mac"
        let collision = try await phone.request("todo.update", ["todo_id": id, "patch": ["text": "Late"]], opID: UUID().uuidString, base: 3)
        try check(collision.mobileBool("conflict") == true && collision["conflicting_fields"] as? [String] == ["text"] &&
            (collision["server_version"] as? MobileJSON)?.mobileString("text") == "Mac" &&
            (collision["client_patch"] as? MobileJSON)?.mobileString("text") == "Late" && backend.desk.todos[0].text == "Mac",
            "same-field todo conflict preserves both versions")
        let staleDelete = try await phone.request("todo.delete", ["todo_id": id], opID: UUID().uuidString, base: 3)
        try check(staleDelete.mobileBool("conflict") == true && backend.desk.todos.count == 1, "stale deletion held")
        backend.desk.todos[0].proposedCompletion = .init(signature: "fixture", at: Date(), reason: "Test", sources: [])
        _ = try await phone.request("todo.resolve_proposal", ["todo_id": id, "accept": true], opID: UUID().uuidString)
        try check(backend.desk.todos[0].finished != nil && backend.desk.todos[0].proposedCompletion == nil, "resolve completion proposal")
        let page = try await phone.request("sync.delta", ["since_seq": 0])
        let events = page["events"] as? [MobileJSON] ?? []
        try check(!events.isEmpty && events.enumerated().allSatisfy { $0.element.mobileInt("seq") == Int64($0.offset + 1) },
                  "ordered contiguous delta page")
        let stream = try await phone.request("work.stream", ["session_id": job, "direction": "hydrate", "limit": 1])
        try check((stream["lines"] as? [MobileJSON])?.first?.mobileString("text") == "Test work", "Work hydration")
        _ = try await phone.request("work.steer", ["session_id": job, "text": "Guidance"], opID: UUID().uuidString)
        let after = try await phone.request("work.stream", ["session_id": job, "direction": "after", "seq": 1])
        let older = try await phone.request("work.stream", ["session_id": job, "direction": "older", "seq": 2])
        try check((after["lines"] as? [MobileJSON])?.first?.mobileInt("seq") == 2 &&
            (older["lines"] as? [MobileJSON])?.first?.mobileInt("seq") == 1, "Work exclusive older and after boundaries")
        backend.work[job]?["gates"] = [["id": "gate"]]
        let gate = try await phone.request("work.answer_gate", ["session_id": job, "gate_id": "gate", "choice": "allow"], opID: UUID().uuidString)
        _ = try await phone.request("work.stop", ["session_id": job])
        try check(gate.mobileBool("accepted") == true && backend.work[job]?.mobileBool("live") == false, "answer gate and stop work")
        let chatID = UUID().uuidString
        let question = try await phone.request("chat.send", ["new_chat": true, "text": "Question"], opID: chatID)
        _ = try await phone.request("chat.send", ["new_chat": true, "text": "Question"], opID: chatID)
        try check(backend.desk.chats.count == 1 && backend.desk.chats[0].entries.count == 1, "idempotent chat send")
        let chat = question.mobileString("chat_id") ?? ""
        let entries = try await phone.request("chat.get", ["chat_id": chat, "limit": 1])
        try check((entries["entries"] as? [MobileJSON])?.count == 1 &&
            phone.events.contains { $0.mobileString("op") == "chat.done" }, "chat pagination and streaming events")
        backend.dream.messages.append(.init(id: "dream", at: Date(), kind: "question", title: "Test", text: "Q", refs: [], replay: false))
        let digest = try await phone.request("dream.status")
        _ = try await phone.request("dream.action", ["item_id": "dream", "decision": "accept"], opID: UUID().uuidString)
        _ = try await phone.request("dream.trigger", ["kind": "daily"], opID: UUID().uuidString)
        let review = try await phone.request("review.get")
        try check((digest["questions"] as? [MobileJSON])?.count == 1 && backend.dream.messages[0].resolved != nil &&
            backend.triggers == ["daily"] && (review["completed_todos"] as? [MobileJSON])?.count == 1, "Dream, proposal, trigger and review")
        let ring = MobileTestBackend(), small = MobileSyncCoordinator(root: root.appendingPathComponent("ring"), backend: ring)
        try small.refresh()
        ring.desk.chats = (0..<2001).map { _ in ChatLog() }
        let gap = try await small.handle(["op": "sync.delta", "body": ["since_seq": 0]], device: device, sid: "ring")
        let edge = try await small.handle(["op": "sync.delta", "body": ["since_seq": 1]], device: device, sid: "ring")
        try check(gap.mobileBool("gap") == true && edge.mobileBool("gap") == false && small.syncCursor == 2001,
                  "2,000-event ring reports exact compaction boundary")
        let testProfile = MobileTestBackend()
        testProfile.memories = [
            MemoryRecord(title: "All time", body: "", category: .people, interactions: 990),
            MemoryRecord(title: "Recent", body: "", category: .people, source: "Dreaming-001 · P-Example",
                         interactions: 7, lastActivity: Date()),
            MemoryRecord(title: "Manual", body: "", category: .people, heatOverride: 80)]
        let freshness = MobileSyncCoordinator(root: root.appendingPathComponent("freshness"), backend: testProfile)
        let firstState = try await freshness.handle(["op": "sync.snapshot", "body": MobileJSON()], device: device, sid: "second")
        let persons = firstState["memories"] as? [MobileJSON] ?? []
        try check(persons.count == 3 && persons[0]["interactions"] == nil && persons[1].mobileInt("interactions") == 7
            && persons[1]["last_activity"] != nil && persons[2].mobileInt("heat_override") == 80,
            "people use only declared recent counts, dates or manual heat")
        var changes = [MobileSyncDelta]()
        freshness.onEvent = { changes.append($0) }
        testProfile.memories[2].heatOverride = nil
        testProfile.desk.todos = [JournalTodo(text: "Reviewed", finished: Date())]
        try freshness.refresh()
        try freshness.refresh()
        try check(changes.filter { $0.op == "memory.update" && $0.body["heat_override"] == nil }.count == 1,
                  "removing a manual position invalidates the old phone value")
        let updated = changes.filter { $0.op == "review.update" }
        try check(updated.count == 1 && (updated.first?.body["completed_todos"] as? [MobileJSON])?.count == 1,
                  "daily review is delivered once on completion")
        testProfile.desk.todos[0].finished = nil
        try freshness.refresh()
        try check((changes.last?.body["completed_todos"] as? [MobileJSON])?.isEmpty == true,
                  "undo also refreshes the daily review")
    }

    private static func privacy(_ phone: MobileCheckClient, _ backend: MobileTestBackend,
                                _ gateway: MobileGateway, _ root: URL) async throws {
        let canary = "PRIVATE-CANARY-37cc"
        let privateRow = MemoryRecord(title: canary, body: canary, category: .life, isPrivate: true)
        backend.memories.append(privateRow)
        backend.desk.todos.append(JournalTodo(text: canary, privateTaskID: privateRow.id))
        let created = try await phone.request("memory.create", ["title": "Public", "category": "knowledge", "body": "Base"], opID: UUID().uuidString)
        let id = created.mobileString("memory_id") ?? ""
        let snapshot = try await phone.request("sync.snapshot")
        try check(try !String(decoding: snapshot.mobileData(), as: UTF8.self).contains(canary) &&
            (snapshot["memories"] as? [MobileJSON])?.count == 1, "snapshot excludes private memories and private reminders")
        backend.memories[0].body = "Mac body"
        let update = try await phone.request("memory.update", ["memory_id": id, "patch": ["title": "Phone title"]], opID: UUID().uuidString, base: 1)
        try check(update.mobileInt("rev") == 3 && backend.memories[0].body == "Mac body" && backend.memories[0].title == "Phone title",
                  "field-level memory auto-merge")
        backend.memories[0].title = "Mac title"
        let conflict = try await phone.request("memory.update", ["memory_id": id, "patch": ["title": "Other"]], opID: UUID().uuidString, base: 3)
        try check(conflict["conflicting_fields"] as? [String] == ["title"] && backend.memories[0].title == "Mac title", "memory conflict is non-destructive")
        _ = try await phone.request("memory.organize", ["action": "pin", "ids": [id]], opID: UUID().uuidString)
        try check(backend.memories[0].pinned, "memory organization")
        let ts = Int64(Date().timeIntervalSince1970 * 1000), sid = phone.cipher!.sid
        let message = Data(("jarvis-private-v1:" + sid + ":").utf8) + MobileCrypto.be(UInt64(ts))
        let signature = try MobileCrypto.encode(phone.identity.signature(for: message))
        let unlock: MobileJSON = ["biometric_attestation_ts": ts, "challenge_sig": signature]
        let denied = try await phone.request("memory.unlock_private", unlock)
        try check(denied.mobileString("error") == "private_locked", "valid signature blocked without Mac permission")
        try gateway.store.policy(deviceID: phone.id, maxAccess: .restricted, allowPrivateMemory: true)
        let blocked = try await phone.request("memory.list", ["include_private": true])
        try check(blocked.mobileString("error") == "private_locked", "permission alone does not grant private access")
        let fake = try await phone.request("memory.unlock_private", ["biometric_attestation_ts": ts, "challenge_sig": MobileCrypto.encode(Data(repeating: 0, count: 64))])
        try check(fake.mobileString("error") == "private_locked", "incorrect attestation signature rejected")
        let grant = try await phone.request("memory.unlock_private", unlock)
        let memories = try await phone.request("memory.list", ["include_private": true])
        try check(try grant.mobileInt("lease_seconds") == 300 && memories.mobileBool("never_cache") == true &&
            String(decoding: memories.mobileData(), as: UTF8.self).contains(canary), "valid signature grants non-cacheable five-minute lease")
        let replay = try await phone.request("memory.unlock_private", unlock)
        try check(replay.mobileString("error") == "private_locked", "unlock signatures cannot be replayed")
        let snap = try await phone.request("sync.snapshot")
        let delta = try await phone.request("sync.delta", ["since_seq": 0])
        try check(try !String(decoding: snap.mobileData() + delta.mobileData(), as: UTF8.self).contains(canary),
                  "unlocked snapshot and event history still exclude private values")
        guard let device = gateway.store.device(phone.id) else { throw MobileError.not_found }
        let query: MobileJSON = ["op": "memory.list", "body": ["include_private": true]]
        let expired = try? await gateway.sync.handle(query, device: device, sid: sid, now: Date().addingTimeInterval(301))
        let other = try? await gateway.sync.handle(query, device: device, sid: "other")
        try check(expired == nil && other == nil, "lease expires and cannot transfer across connections")
        try gateway.store.policy(deviceID: phone.id, maxAccess: .restricted, allowPrivateMemory: false)
        let locked = try await phone.request("memory.list", ["include_private": true])
        try check(locked.mobileString("error") == "private_locked", "revoking legacy device access invalidates an existing private memory lease")
        let files = try FileManager.default.contentsOfDirectory(at: root.appendingPathComponent("mobile"), includingPropertiesForKeys: nil)
        let bytes = try files.map { try Data(contentsOf: $0) }
        try check(!bytes.contains { $0.range(of: Data(canary.utf8)) != nil }, "no private plaintext in sync files")
    }

    private static func voiceChecks(_ phone: MobileCheckClient, _ gateway: MobileGateway) async throws {
        let voice = gateway.voice
        var samples = [Int](), cancelled = [Int](), keep = false
        voice.onAudio = { _, _, data in samples.append(data.count) }
        voice.onCancel = { _, turn in cancelled.append(turn) }
        voice.onHangup = { _, preserve in keep = preserve }
        let start = try await phone.request("voice.start", ["engine": "codex", "sample_rate": 16000, "codec": "pcm16"], opID: UUID().uuidString)
        guard let id = start.mobileString("voice_session_id") else { throw MobileError.not_found }
        let audio: MobileJSON = ["voice_session_id": id, "turn_id": 1, "seq": 1, "pcm_b64": Data(repeating: 0, count: 640).base64EncodedString()]
        _ = try await phone.request("voice.audio_up", audio)
        try check(start.mobileInt("turn_id") == 1 && samples == [960], "real encrypted 16 kHz uplink resampled to 24 kHz")
        voice.measure(sid: phone.cipher!.sid, rttMS: 410)
        voice.measure(sid: phone.cipher!.sid, rttMS: 960)
        _ = try await phone.request("voice.barge_in", ["voice_session_id": id, "new_turn_id": 2, "reason": "speech"])
        let slow = phone.events.compactMap { $0["body"] as? MobileJSON }.contains {
            $0.mobileBool("slow_network") == true && $0.mobileInt("rtt_ms") == 960 && ($0.mobileInt("jitter_ms") ?? 0) > 0
        }
        try check(slow && cancelled == [1], "high RTT and jitter telemetry, immediate barge-in cancellation")
        let stale = try await phone.request("voice.audio_up", audio)
        try check(stale.mobileBool("dropped") == true && samples.count == 1, "old uplink discarded")
        try check(!voice.deliver("voice.audio_down", id: id, turn: 1, body: [:]) &&
                  !voice.deliver("voice.transcript", id: id, turn: 1, body: [:]) &&
                  voice.deliver("voice.transcript", id: id, turn: 2, body: ["text": "current"]), "stale audio and transcript fenced, new turn delivered")
        var finished: [String] = []
        voice.backgroundDone = { device, _ in finished.append(device) }
        voice.consume(["type": "rpc", "method": "turn/started", "params": MobileJSON()], id: id, turn: 2)
        _ = try await phone.request("voice.hangup", ["voice_session_id": id, "keep_background_turn": true])
        try check(keep && !voice.deliver("voice.audio_down", id: id, turn: 2, body: [:]), "hangup preserves background request and silences audio")
        let result: MobileJSON = ["type": "rpc", "method": "item/completed",
            "params": ["item": ["type": "agentMessage", "text": "Background answer"]]]
        voice.consume(result, id: id, turn: 1)
        try check(finished.isEmpty, "late older background result rejected")
        voice.consume(result, id: id, turn: 2)
        voice.consume(result, id: id, turn: 2)
        try check(finished == [phone.id], "submitted Codex turn finishes after hangup and notifies once")
    }

    #if canImport(JarvisMobileCore)
    private static func phoneCore(_ root: URL) async throws {
        let backend = MobileTestBackend()
        backend.desk.todos = [JournalTodo(text: "From the Mac", finished: Date())]
        backend.memories = [MemoryRecord(title: "Public", body: "Visible", category: .people, peopleGroup: .family),
                            MemoryRecord(title: "Secret", body: "Private", category: .life, isPrivate: true)]
        let tools = ["memory_search", "todo_create"]
        let chat = ChatLog(entries: [Entry(user: true, text: "Question"), Entry(user: false, text: "Answer", tools: tools)])
        backend.desk.chats = [chat]
        let gateway = MobileGateway(root: root, backend: backend, loopback: true)
        defer { gateway.stop() }
        try gateway.store.setEnabled(true)
        try await wait { gateway.port != nil }
        let qr = try gateway.store.pairing(lan: gateway.lanURL, name: "Jarvis + Mac")
        let invitation = try JarvisMobileCore.PairingURI(qr.link)
        let id = UUID().uuidString
        let client = JarvisMobileCore.RelayTransportClient(pairing: invitation, identity: .init(), deviceID: id, autoReconnect: false)
        try await client.connect()
        let engine = JarvisMobileCore.SyncOutboxEngine(transport: client)
        try await engine.rehydrate()
        try check(engine.snapshot.todos.first?.isFinished == true && engine.snapshot.memories.count == 1 &&
                  engine.snapshot.maxMobileAccess == .readOnly, "real iOS Core handshake and typed Mac snapshot")
        try check(engine.snapshot.memories.first?.peopleGroup == .family, "iOS Core reads the Mac family group")
        let history = try await client.request(op: "chat.get", body: ["chat_id": .string(chat.id.uuidString)])
        let thread = try JarvisMobileCore.JSONValue.object(history.body).decode(JarvisMobileCore.MobileChat.self)
        try check(thread.entries.first?.tools == nil && thread.entries.last?.tools == tools, "iOS Core decodes tools on the correct chat entry")
        try engine.enqueue(op: "todo.create", body: ["text": .string("From the phone")])
        try await engine.drain()
        try await engine.synchronize()
        try check(backend.desk.todos.count == 2 && engine.pending.isEmpty && engine.snapshot.todos.count == 2,
                  "real iOS Core outbox, delta and acknowledgments")
        try gateway.store.policy(deviceID: id, maxAccess: .workspace, allowPrivateMemory: true)
        _ = try await client.unlockPrivate(attestedAt: Date())
        let rows = try await client.request(op: "memory.list", body: ["include_private": true])
        try check(rows.body["memories"]?.array?.count == 2 && rows.body["never_cache"]?.bool == true,
                  "legacy private-access challenge interoperates with iOS Core")
        await client.disconnect()
        try await client.connect()
        let key = try await client.pushKey().withUnsafeBytes { Data($0) }
        try check(key == gateway.store.device(id)?.pushKey, "real iOS Core reauth and persistent push key")
        await client.disconnect()
    }
    #endif

    private static func liveBridge(_ root: URL) async throws {
        let app = JarvisStore(dataFolder: root.appendingPathComponent("desktop"))
        let memory = MemoryStore(folder: root.appendingPathComponent("memory"))
        app.assistantLibrary = memory
        var executed = 0, actual: WorkAccess?
        let defaults = UserDefaults(suiteName: "local.jarvis.check." + UUID().uuidString)!
        let work = WorkSession(defaults: defaults) { _, _, _, access, _ in
            executed += 1
            actual = access
            return "Completed in isolated executor"
        }
        work.memoryApp = app
        let sync = MobileSyncCoordinator(root: root)
        sync.bind(app: app, memories: memory, work: work)
        defer { sync.detach() }
        let device = MobilePairedDevice(id: UUID().uuidString, name: "iPhone", clientIK: Data(), clientPK: Data(),
            pushKey: Data(), pairedAt: Date(), lastSeenAt: Date(), maxAccess: .workspace)
        func rpc(_ op: String, _ body: MobileJSON, opID: String = UUID().uuidString, base: Int64 = 0) async throws -> MobileJSON {
            try await sync.handle(["op": op, "body": body, "op_id": opID, "base_rev": base], device: device, sid: "live")
        }
        let todo = try await rpc("todo.create", ["text": "Initial"])
        guard var local = app.desk.todos.first else { throw MobileError.not_found }
        local.priority = true
        try check(app.persist(local), "live JarvisStore saved a concurrent Mac edit")
        let merged = try await rpc("todo.update", ["todo_id": local.id.uuidString, "patch": ["text": "Merged"]], base: todo.mobileInt("rev") ?? 0)
        try check(merged.mobileInt("rev") == 3 && app.desk.todos.first?.priority == true && app.desk.todos.first?.text == "Merged",
                  "live JarvisStore changes participate in field-level merge")
        _ = try await rpc("memory.create", ["category": "knowledge", "title": "A", "body": "Initial"])
        guard var row = memory.records.first else { throw MobileError.not_found }
        row.body = "Local writer"
        try check(memory.save(row), "live MemoryStore external edit")
        let conflict = try await rpc("memory.update", ["memory_id": row.id.uuidString, "patch": ["body": "Other"]], base: 1)
        try check(conflict.mobileBool("conflict") == true && memory.records.first?.body == "Local writer", "live MemoryStore conflict preserves the disk version")
        let person = try await rpc("memory.create", ["category": "people", "title": "Person", "people_group": "family"])
        guard let personID = person.mobileString("memory_id") else { throw MobileError.not_found }
        let snapshot = try await rpc("sync.snapshot", [:])
        let saved = (snapshot["memories"] as? [MobileJSON])?.first { $0.mobileString("id") == personID }
        try check(saved?.mobileString("people_group") == "family" && memory.records.first?.peopleGroup == .family,
                  "live memory creation and snapshot preserve the family group")
        let mark = sync.syncCursor
        _ = try await rpc("memory.update", ["memory_id": personID, "patch": ["people_group": "friends"]], base: 1)
        let update = try await rpc("sync.delta", ["since_seq": mark])
        let change = (update["events"] as? [MobileJSON])?.first { $0.mobileString("op") == "memory.update" }?["body"] as? MobileJSON
        try check(change?.mobileString("people_group") == "friends" && memory.records.first?.peopleGroup == .friends &&
            (change?["field_revs"] as? [String: Int64])?["people_group"] == 2, "group updates advance the group field revision and delta")
        let stale = try await rpc("memory.update", ["memory_id": personID, "patch": ["people_group": "family"]], base: 1)
        try check(stale["conflicting_fields"] as? [String] == ["people_group"], "concurrent people group edits conflict")
        let invalid = try? await rpc("memory.update", ["memory_id": personID, "patch": ["people_group": "unknown"]], base: 2)
        try check(invalid == nil && memory.records.first?.peopleGroup == .friends, "unknown people groups never overwrite a saved group")

        let chat = ChatLog(entries: [Entry(user: true, text: "Question"), Entry(user: false, text: "Answer")])
        app.desk.chats = [chat]
        app.pending = chat.id
        try sync.refresh()
        let beforeTools = sync.syncCursor
        let tools = ["memory_search", "todo_create"]
        app.desk.chats[0].entries[1].tools = tools
        app.pending = nil
        let chatChanges = try await rpc("sync.delta", ["since_seq": beforeTools])
        let events = chatChanges["events"] as? [MobileJSON] ?? []
        for op in ["chat.update", "chat.done"] {
            let payload = events.first { $0.mobileString("op") == op }?["body"] as? MobileJSON
            try check(payload?["tools"] as? [String] == tools, "\(op) delivers tool-only changes without changing the message count")
        }
        let history = try await rpc("chat.get", ["chat_id": chat.id.uuidString, "limit": 1])
        try check((history["entries"] as? [MobileJSON])?.first?["tools"] as? [String] == tools, "native paginated chat includes ordered tool names")

        let started = Date(timeIntervalSince1970: 1_800_000_000)
        let steered = started.addingTimeInterval(35)
        let beforeWork = sync.syncCursor
        work.lines = [WorkLine(sentAt: started.addingTimeInterval(-900), mine: true, text: "Older task"),
                      WorkLine(sentAt: started.addingTimeInterval(-800), mine: false, text: "Older reply"),
                      WorkLine(sentAt: started, mine: true, text: "Current task"),
                      WorkLine(sentAt: steered, mine: true, text: "Guidance")]
        work.active = true
        let workSnapshot = try await rpc("sync.snapshot", [:])
        let summary = (workSnapshot["work_sessions"] as? [MobileJSON])?.first { $0.mobileString("id") == work.address.uuidString }
        try check(summary?.mobileString("started_at") == started.formatted(.iso8601) &&
            summary?.mobileString("updated") == steered.formatted(.iso8601), "Work start tracks the current turn independently of steering")
        let workChanges = try await rpc("sync.delta", ["since_seq": beforeWork])
        let session = (workChanges["events"] as? [MobileJSON])?.first { $0.mobileString("op") == "work.update" }?["body"] as? MobileJSON
        try check(session?.mobileString("started_at") == started.formatted(.iso8601) &&
            session?.mobileString("updated") == steered.formatted(.iso8601), "Work deltas carry distinct start and update timestamps")
        work.active = false
        let operation = UUID().uuidString
        let task: MobileJSON = ["prompt": "Verify isolated Work", "agent": "codex", "cwd": root.path,
                                "access": "workspaceWrite", "memory_scope": "off"]
        var id = ""
        for _ in 0..<5 {
            let receipt = try await rpc("work.launch", task, opID: operation)
            id = receipt.mobileString("session_id") ?? ""
        }
        guard let child = WorkTabs.shared.other.first(where: { $0.address.uuidString == id }) else { throw MobileError.not_found }
        defer { WorkTabs.shared.other.removeAll { $0 === child } }
        try await wait { !child.active }
        try check(executed == 1 && actual == .workspace && child.lines.last?.text == "Completed in isolated executor" &&
            defaults.string(forKey: "jarvis.work.access.codex") == nil, "native WorkSession executes once at the authorized level, Mac defaults untouched")
        _ = try await rpc("todo.delete", ["todo_id": local.id.uuidString], base: 3)
        try check(app.desk.todos.isEmpty && !app.storageProblem, "live native deletion persisted")
    }

    private static func relayLoopback(_ root: URL) async throws {
        // This optional integration path is enabled by the script when the sibling Node target is installed.
        guard let node = ProcessInfo.processInfo.environment["JARVIS_MOBILE_TEST_NODE"],
              let server = ProcessInfo.processInfo.environment["JARVIS_MOBILE_TEST_RELAY"] else { return }
        let service = Process(), portPipe = Pipe()
        service.executableURL = URL(fileURLWithPath: node)
        service.arguments = ["--input-type=module", "-e", """
            import { pathToFileURL } from "node:url"
            const {createRelay} = await import(pathToFileURL(process.argv[2]).href)
            const relay = createRelay({env:{APNS_MODE:"mock"}, log:()=>{}})
            const addr = await relay.listen(0,"127.0.0.1")
            console.log(addr.port)
            process.on("SIGTERM",async()=>{await relay.close(); process.exit(0)})
            """, "gateway-check", server]
        service.standardOutput = portPipe
        service.standardError = FileHandle.nullDevice
        service.standardInput = FileHandle.nullDevice
        service.environment = ["HOME": FileManager.default.homeDirectoryForCurrentUser.path, "PATH": "/usr/bin:/bin",
                               "RELAY_HOST": "127.0.0.1", "PORT": "0"]
        try service.run()
        defer { if service.isRunning { service.terminate(); service.waitUntilExit() } }
        let data = portPipe.fileHandleForReading.availableData
        guard let port = UInt16(String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)) else {
            throw MobileCheckFailure(reason: "relay launch")
        }
        let gateway = MobileGateway(root: root, backend: MobileTestBackend(), loopback: true)
        let phone = MobileCheckClient()
        defer { phone.close(); gateway.stop() }
        try gateway.store.configure(relayURL: "http://127.0.0.1:\(port)", accessToken: "")
        try gateway.store.setEnabled(true)
        try await wait { gateway.port != nil && gateway.relayConnected }
        let invite = try gateway.store.pairing(lan: gateway.lanURL)
        func clientURL(_ rid: String) -> URL { URL(string: "ws://127.0.0.1:\(port)/v1/ws?role=client&rid=" + rid)! }
        try await wait { gateway.pairingRelayReady }
        try await phone.connect(invite, pair: true, relay: clientURL(invite.rid))
        let first = try await phone.request("todo.create", ["text": "Encrypted relay fixture"], opID: UUID().uuidString)
        try check(first.mobileString("todo_id") != nil && gateway.port != nil && gateway.relayConnected, "simultaneous LAN and Node relay, first E2EE pairing over QR room")
        try await phone.connect(invite, pair: false, relay: clientURL(gateway.store.hostRID))
        let second = try await phone.request("sync.snapshot")
        try check((second["todos"] as? [MobileJSON])?.first?.mobileString("todo_id") == first.mobileString("todo_id"),
                  "Node host room reauth preserves Mac state")
        let response = try await gateway.push.test(deviceID: phone.id)
        try check(response.mobileString("delivered") == "queued", "encrypted push accepted by real Node queue")
    }

    private static func pushChecks(_ phone: MobileCheckClient, _ invite: MobilePairingURI, _ store: MobilePairingStore,
                                   _ root: URL) async throws {
        let relay = try MobileMockRelay()
        defer { relay.listener.cancel() }
        try await wait { relay.listener.port != nil }
        let cloneRoot = root.appendingPathComponent("push")
        try FileManager.default.createDirectory(at: cloneRoot, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: root.appendingPathComponent("mobile"), to: cloneRoot.appendingPathComponent("mobile"))
        let copy = MobilePairingStore(root: cloneRoot)
        let token = "test-access-token"
        try copy.configure(relayURL: "http://127.0.0.1:" + String(relay.listener.port!.rawValue), accessToken: token)
        let config = URLSessionConfiguration.ephemeral
        config.connectionProxyDictionary = [:]
        let http = URLSession(configuration: config)
        defer { http.invalidateAndCancel() }
        let bridge = MobilePushBridge(store: copy, session: http)
        let canary = "NOTIFY-CANARY-9387"
        let message = MobileNotificationPayload(kind: "work_done", title: canary + " title", body: canary + " body", route: "work/" + canary)
        let response = try await bridge.post(message, deviceID: phone.id)
        let wire = try MobileCrypto.json(relay.body)
        try check(response.mobileString("delivered") == "queued" && relay.headers.hasPrefix("POST /v1/push/send HTTP/1.1") &&
            relay.headers.contains("Bearer " + token), "real authenticated HTTP POST to mock relay")
        try check(relay.raw.range(of: Data(canary.utf8)) == nil && relay.body.range(of: Data(token.utf8)) == nil &&
            Set(wire.keys) == Set(["rid", "device_id", "enc", "fallback_title", "fallback_body", "sandbox"]) &&
            wire.mobileString("fallback_title") == "Jarvis", "zero plaintext canaries and strict push field allowlist")
        let key = try MobileCrypto.pushKey(MobileCrypto.agree(phone.key, invite.macPK), macIK: invite.macIK, clientIK: phone.ik)
        let enc = wire.mobileString("enc") ?? ""
        try check(try MobileEncryptedPush.decrypt(enc, deviceID: phone.id, pushKey: key) == message &&
            key == store.device(phone.id)?.pushKey, "phone independently derives push key and decrypts exact payload")
        try rejects("push bound to intended device") { _ = try MobileEncryptedPush.decrypt(enc, deviceID: UUID().uuidString, pushKey: key) }
        var big = message; big.body = String(repeating: "X", count: 4000)
        try rejects("oversized APNs envelope rejected") { _ = try MobileEncryptedPush.encrypt(big, deviceID: phone.id, pushKey: key) }
    }
}
