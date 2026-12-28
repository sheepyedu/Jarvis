import Foundation

// Uses the app's actual URLSession transport and outbox. There is no JS
// relay, hand-written crypto, or mock MobileTransportProtocol in this test.
private enum Mismatch: String, Error { case shape, state, timeout, lostFinal, metadata, duplicate, leaked }
private func verify(_ condition: Bool, _ problem: Mismatch = .state) throws {
    if !condition { throw problem }
}
private func required<T>(_ value: T?) throws -> T {
    guard let result = value else { throw Mismatch.shape }
    return result
}
@MainActor
private func check(_ name: String, _ test: () async throws -> Void) async {
    let result: String
    do {
        try await test()
        result = "pass"
    } catch let e as Mismatch {
        result = e.rawValue
    } catch let e as MobileTransportError {
        switch e {
        case .rpc(let code): result = ["unavailable", "busy", "not_found", "unauthorized", "invalid_access", "malformed"].contains(code) ? code : "rpc"
        case .timeout: result = "timeout"
        case .offline: result = "offline"
        default: result = "transport"
        }
    } catch is DecodingError {
        result = "decode"
    } catch {
        result = "failed"
    }
    let line = try! JSONEncoder().encode(["name": name, "result": result])
    FileHandle.standardOutput.write(line + Data([10]))
}

@main @MainActor
struct PhoneBusiness {
    static func main() async throws {
        let invitation = try PairingURI(required(readLine()))
        guard invitation.lan?.host == "127.0.0.1", invitation.relay == nil else { throw Mismatch.shape }
        let identity = MobileIdentity(), deviceID = UUID().uuidString
        let link = RelayTransportClient(pairing: invitation, identity: identity, deviceID: deviceID,
                                         deviceName: "QA iPhone", autoReconnect: false, requestTimeout: .seconds(8))
        let base = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        let preview = MobilePreviewCache(url: base.appendingPathComponent("index"), deviceID: deviceID,
                                         macIK: invitation.ik, identity: identity)
        let outbox = base.appendingPathComponent("outbox")
        var engine = try SyncOutboxEngine(fileURL: outbox, transport: link, preview: preview)
        let events = await link.events()
        var voice: MobileVoicePipeline?
        var liveEvents = [MobileEnvelope]()
        let observer = Task { @MainActor in
            for await event in events {
                if event.kind == .voice {
                    voice?.receive(event, nowMs: Int64(Date().timeIntervalSince1970 * 1000))
                } else { liveEvents.append(event) }
            }
        }
        defer { observer.cancel() }
        func eventually(_ predicate: () async throws -> Bool) async throws {
            for _ in 0..<100 {
                if try await predicate() { return }
                try await Task.sleep(for: .milliseconds(40))
            }
            throw Mismatch.timeout
        }
        func rpc(_ op: String, _ body: MobileBody = [:]) async throws -> MobileBody {
            try await link.request(op: op, body: body, opId: UUID().uuidString).body
        }
        await check("transport") {
            try await link.connect()
            try verify(await link.state == .connectedLAN)
            let ping = try await link.request(.init(kind: .ping, op: "ping"))
            try verify(ping.kind == .pong)
            let old = await link.sessionID
            await link.disconnect()
            try await link.connect()
            try verify(await link.sessionID != old)
        }
        await check("snapshot") {
            let first = try await rpc("sync.snapshot", ["offset": 0])
            try verify(first["next_offset"]?.int != nil)
            try await engine.synchronize()
            let state = engine.snapshot
            try verify(state.memories.count == 5 && state.todos.count == 2)
            try verify(state.memories.allSatisfy { !$0.isPrivate && !$0.isFrozen && $0.body.count == 24000 }, .leaked)
            try verify(state.devices.first?.id == deviceID && state.maxMobileAccess == .readOnly)
            await engine.flushPreview()
            let cached = try required(preview.load())
            try verify(cached.index.memories.count == 5 && cached.index.memories.allSatisfy { $0.body.isEmpty })
        }
        await check("outbox") {
            await link.disconnect()
            let local = try engine.enqueue(op: "todo.create", body: ["text": "offline 🧭"])
            try engine.enqueue(op: "todo.update", body: ["todo_id": .string(local), "patch": ["priority": true]])
            engine.detach()
            engine = try SyncOutboxEngine(fileURL: outbox, transport: link, preview: preview)
            try verify(engine.pending.count == 2 && engine.showingPreview)
            try await engine.reconnect()
            try await engine.synchronize()
            let items = engine.snapshot.todos.filter { $0.text == "offline 🧭" }
            try verify(items.count == 1 && items.first?.priority == true && items.first?.id != local, .duplicate)
            try verify(engine.pending.isEmpty && !engine.showingPreview)
            let replay = try await link.request(op: "todo.create", body: ["text": "offline 🧭"], opId: local)
            try verify(replay.body["deduped"] == true && replay.body["todo_id"]?.string == items.first?.id)
        }
        await check("conflict") {
            let original = try required(engine.snapshot.todos.first { $0.text == "desktop task" })
            let key = JSONValue.string(original.id)
            let id = try engine.enqueue(op: "todo.update", body: ["todo_id": key, "patch": ["text": "mobile"]], baseRev: original.rev)
            _ = try await link.request(op: "todo.update", body: ["todo_id": key, "patch": ["text": "other", "priority": true]], opId: UUID().uuidString, baseRev: original.rev)
            try await engine.drain()
            try verify(engine.conflicts.first?.conflictingFields == ["text"])
            try engine.resolveConflict(id: id, choice: .keepMobile)
            try await engine.drain()
            try await engine.synchronize()
            let current = try required(engine.snapshot.todos.first { $0.id == original.id })
            try verify(current.text == "mobile" && current.priority && engine.conflicts.isEmpty)
            try verify(liveEvents.contains { $0.op == "todo.update" && $0.cursor != nil })
        }
        await check("proposal") {
            let row = try required(engine.snapshot.todos.first { $0.proposedCompletion != nil })
            let token = try required(row.proposedCompletion?.signature)
            try engine.enqueue(op: "todo.resolve_proposal", body: ["todo_id": .string(row.id), "signature": .string(token), "accept": true], baseRev: row.rev)
            try await engine.drain()
            try await engine.synchronize()
            try verify(engine.snapshot.todos.first { $0.id == row.id }?.isFinished == true)
        }
        await check("memory") {
            try engine.enqueue(op: "memory.create", body: ["title": "Contact", "body": "context", "people_group": "family", "category": "people", "state": 1, "fields": ["0": "colleague"]])
            try await engine.drain()
            try await engine.synchronize()
            let contact = try required(engine.snapshot.memories.first { $0.title == "Contact" })
            try verify(contact.peopleGroup == .family && contact.fields["0"] == "colleague")
            for op in ["pin", "freeze", "unfreeze"] {
                try engine.enqueue(op: "memory.organize", body: ["ids": [.string(contact.id)], "action": .string(op)])
                try await engine.drain()
                try await engine.synchronize()
                let current = engine.snapshot.memories.first { $0.id == contact.id }
                try verify(op == "freeze" ? current == nil : current?.pinned == true)
            }
            do {
                _ = try await rpc("memory.list", ["include_private": true])
                throw Mismatch.leaked
            } catch MobileTransportError.rpc("private_locked") {}
        }
        await check("chat") {
            let body: MobileBody = ["text": "Swift 🧭", "new_chat": true, "scope": "selected", "attachments": []]
            let opID = try engine.enqueue(op: "chat.send", body: body, highRisk: true,
                                          now: Date().addingTimeInterval(-400))
            try await engine.drain()
            try verify(engine.pending.first?.status == .needsConfirmation)
            try engine.confirm(id: opID)
            try await engine.drain()
            try await engine.synchronize()
            let chat = try required(engine.snapshot.chats.first { $0.title == "Swift 🧭" })
            try verify(chat.id != opID && engine.pending.isEmpty)
            let id = JSONValue.string(chat.id)
            var page = MobileChat()
            try await eventually {
                let body = try await rpc("chat.get", ["chat_id": id, "limit": 1])
                page = try JSONValue.object(body).decode(MobileChat.self)
                return !page.running
            }
            try verify(page.entries.last?.text.contains("Swift 🧭") == true && page.hasMore)
            let prev = try await rpc("chat.get", ["chat_id": id, "before_seq": .int(required(page.entries.first?.seq))])
            let older = try JSONValue.object(prev).decode(MobileChat.self)
            try verify(older.entries.first?.user == true && older.entries.first?.text == "Swift 🧭")
            try verify(older.entryCount == 2)
            try await eventually { liveEvents.contains { $0.op == "chat.done" && $0.body["chat_id"] == id } }
        }
        await check("workAccess") {
            do {
                _ = try await rpc("work.launch", ["agent": "codex", "access": "fullAccess", "memory_scope": "off", "prompt": "test"])
                throw Mismatch.leaked
            } catch MobileTransportError.rpc("invalid_access") {}
        }
        var running: MobileWorkSession?
        await check("work") {
            let start = try await rpc("work.launch", ["agent": "codex", "access": "readOnly", "memory_scope": "off", "prompt": "模拟提问"])
            let id = try required(start["session_id"])
            func session() async throws -> MobileWorkSession {
                let list = try await rpc("work.list")
                let rows = try required(list["work_sessions"]).decode([MobileWorkSession].self)
                return try required(rows.first { $0.id == id.string })
            }
            try await eventually {
                running = try await session()
                return running?.gates.first != nil
            }
            var selected = try required(running)
            let gate = try required(selected.gates.first)
            func page(_ direction: String, _ seq: Int) async throws -> MobileWorkStreamPage {
                let response = try await rpc("work.stream", ["direction": .string(direction), "session_id": id, "limit": 60, "seq": .int(seq)])
                return try JSONValue.object(response).decode(MobileWorkStreamPage.self)
            }
            try selected.apply(try await page("hydrate", 0), direction: .hydrate)
            _ = try await rpc("work.answer_gate", ["session_id": id, "gate_id": .string(gate.id), "choice": "继续"])
            try await eventually { try await !session().live }
            let seq = selected.lines.last?.seq ?? 0
            try selected.apply(try await page("after", seq), direction: .after)
            try verify(selected.lines.count == 2 && selected.lines.last?.text.contains("选择：继续") == true, .lostFinal)
            let final = try await session()
            try verify(final.lastSeq == selected.lines.last?.seq && final.gates.isEmpty)
            let before = try await page("older", 2)
            try selected.apply(before, direction: .older)
            try verify(before.lines.count == 1 && selected.lines.count == 2 && selected.lines.first?.mine == true)
        }
        await check("workMetadata") {
            let row = try required(running)
            try verify(row.startedAt != nil && row.lastSeq == 1, .metadata)
        }
        await check("review") {
            let digest = try await rpc("dream.status")
            _ = try JSONValue.object(digest).decode(MobileDreamDigest.self)
            let report = try await rpc("review.get")
            let review = try JSONValue.object(report).decode(MobileDailyReview.self)
            try verify(review.completedTodos.contains { $0.text == "review this" })
            try verify(review.hourlyActivity.first?["hours"]?.array?.count == 24)
        }
        for rate in [16000, 24000] {
            await check("voice" + String(rate)) {
                let pipe = MobileVoicePipeline(sampleRate: rate)
                voice = pipe
                let ask = pipe.startRequest(chatID: UUID().uuidString, engine: rate == 16000 ? .local : .codex)
                let answer = try await link.request(ask)
                try pipe.begin(answer)
                for turn in 1...2 {
                    let bytes = Data(repeating: UInt8(turn), count: rate / 25)
                    let audio = try required(pipe.sendAudio(bytes, rms: 0.08, nowMs: Int64(1000 * turn)))
                    try await link.send(audio)
                    try await eventually { pipe.buffer.count == 1 }
                    try verify(pipe.turnID == turn && pipe.phase == .speaking)
                    let frame = try required(pipe.tick(nowMs: Int64(Date().timeIntervalSince1970 * 1000) + 1000))
                    try verify(frame.pcm == bytes && frame.turnID == turn && !frame.concealed)
                    if turn == 1 { try await link.send(required(pipe.bargeIn(nowMs: 1500))) }
                }
                try await link.send(required(pipe.hangup(keepBackgroundTurn: false)))
                _ = try await link.request(.init(kind: .ping, op: "ping"))
                let assigned = try required(answer.body["chat_id"]?.string)
                let resumed = try await link.request(pipe.startRequest(chatID: assigned, engine: rate == 16000 ? .local : .codex))
                try verify(resumed.body["chat_id"]?.string == assigned)
                try pipe.begin(resumed)
                try await link.send(required(pipe.hangup(keepBackgroundTurn: false)))
                voice = nil
            }
        }
        await link.disconnect()
    }
}
