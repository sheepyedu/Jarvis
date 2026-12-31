import Combine
import CryptoKit
import Foundation

struct MobileSyncDelta {
    let seq: Int64
    let op: String
    let body: MobileJSON
    var packet: MobileJSON { ["seq": seq, "cursor": seq, "op": op, "body": body] }
}

/// The in-memory backend uses the same domain types and mutation code as the desktop.
@MainActor final class MobileTestBackend {
    var desk = PersonalDesk()
    var memories: [MemoryRecord] = []
    var dream = DreamHistory()
    var triggers = [String]()
}

@MainActor final class MobileSyncCoordinator {
    private struct Revision: Codable {
        var rev: Int64 = 0
        var fieldRevs = [String: Int64]()
        var hashes = [String: String]()
        var visible = false
    }
    private struct Receipt: Codable {
        let op: String
        let created: Date
        var used: Date
        var result: Data?
    }
    private struct Checkpoint: Codable {
        var cursor: Int64 = 0
        var revisions = [String: Revision]()
        var snooze = [String: Date]()
    }
    private var checkpoint = Checkpoint()
    private var receipts = [String: Receipt]()
    private var storageError = false
    private let files: MobileFiles
    private let test: MobileTestBackend?
    private weak var app: JarvisStore?
    private weak var memory: MemoryStore?
    private var subscriptions = Set<AnyCancellable>()
    private var dirty = true
    private var peopleRequests = [String: PeopleView.ActivityRequest]()
    private var peopleCounts = [String: Int]()
    private var peopleTask: Task<Void, Never>?
    private var peopleNextCheck = Date.distantPast
    private var peopleRetry = Date.distantFuture
    private var reviewDirty = true
    private var previousReview: String?
    private var reviewNextCheck = Date.distantPast
    private var signalTask: Task<Void, Never>?
    private var signalDay: String?
    private var signalSources = Set<String>()
    private var signals = [DaySignal]()
    private var signalEpoch = UUID()
    private var leases = [String: Date]()
    private var unlockedAt = [String: Int64]()
    private var ack = [String: Int64]()
    private var events = [MobileSyncDelta]()
    private struct ChatRevision: Equatable {
        let count: Int
        let title: String
        let archived: Bool
        let tools: [String]?
    }
    private var previousChats = [UUID: ChatRevision]()
    private var sequenceBase = [UUID: (UUID, Int)]()
    private var lastLive = ""
    private var lastLiveTools = [String]()
    private var pending: UUID?
    private var started = false
    private var stateDirty = false
    var syncCursor: Int64 { checkpoint.cursor }
    var onEvent: ((MobileSyncDelta) -> Void)?
    var sendPush: ((String) async throws -> MobileJSON)?
    var voiceStart: ((MobileJSON, MobilePairedDevice, String) throws -> MobileJSON)?

    init(root: URL = ConnectorBridge.home, backend: MobileTestBackend? = nil) {
        files = MobileFiles(root: root)
        test = backend
        do {
            if let raw = try files.read("sync-v1.json", limit: 128 << 20) {
                checkpoint = try JSONDecoder().decode(Checkpoint.self, from: raw)
                guard checkpoint.cursor >= 0, checkpoint.cursor < Int64.max - 1_000_000 else { throw MobileError.storage }
                // No journal of user text on disk. Crossing a restart always requires a fresh snapshot.
                checkpoint.cursor += 1
                stateDirty = true
            }
            if let raw = try files.read("receipts-v1.json") {
                receipts = try JSONDecoder().decode([String: Receipt].self, from: raw)
                prune(Date())
            }
        } catch { storageError = true }
    }

    func bind(app: JarvisStore, memories: MemoryStore) {
        guard test == nil else { return }
        self.app = app
        self.memory = memories
        subscriptions.removeAll()
        BriefingStore.shared.$pages.dropFirst().sink { [weak self] _ in self?.reviewDirty = true }
            .store(in: &subscriptions)
        ConnectorHub.shared.$items.dropFirst().sink { [weak self] _ in
            self?.peopleNextCheck = .distantPast
            self?.reviewNextCheck = .distantPast
        }.store(in: &subscriptions)
        app.$desk.dropFirst().sink { [weak self] _ in self?.dirty = true }.store(in: &subscriptions)
        memories.$memoryIndex.dropFirst().sink { [weak self] _ in self?.dirty = true }.store(in: &subscriptions)
        for publisher in [app.$tone.map { _ in () }.eraseToAnyPublisher(), app.$theme.map { _ in () }.eraseToAnyPublisher(),
                          app.$english.map { _ in () }.eraseToAnyPublisher()] {
            publisher.dropFirst().receive(on: DispatchQueue.main).sink { [weak self] in
                guard let self else { return }
                emit("preferences.update", preferences)
            }.store(in: &subscriptions)
        }
        DreamRuntime.shared.$history.dropFirst().receive(on: DispatchQueue.main).sink { [weak self] _ in
            guard let self else { return }
            emit("dream.status", dreamStatus())
        }.store(in: &subscriptions)
        dirty = true
    }

    func detach() {
        subscriptions.removeAll()
        leases.removeAll()
        unlockedAt.removeAll()
        events.removeAll()
        peopleTask?.cancel()
        peopleTask = nil
        peopleRequests.removeAll()
        peopleCounts.removeAll()
        peopleNextCheck = .distantPast
        signalTask?.cancel()
        signalTask = nil
        signalEpoch = UUID()
        signals.removeAll()
        signalSources.removeAll()
        signalDay = nil
        reviewDirty = true
        previousReview = nil
        reviewNextCheck = .distantPast
        previousChats.removeAll()
        sequenceBase.removeAll()
        lastLive = ""
        lastLiveTools.removeAll()
        pending = nil
        if started { checkpoint.cursor += 1; stateDirty = true; try? flush() }
        started = false
        app = nil
        memory = nil
    }

    func lock(deviceID: String) {
        leases = leases.filter { !$0.key.hasPrefix(deviceID + "/") }
    }
    func disconnect(deviceID: String, sid: String) {
        leases[deviceID + "/" + sid] = nil
        unlockedAt[deviceID + "/" + sid] = nil
    }

    private var desk: PersonalDesk { app?.desk ?? test?.desk ?? PersonalDesk() }
    private var records: [MemoryRecord] { memory?.allRecords ?? test?.memories ?? [] }
    private var safeTodos: [JournalTodo] {
        let hidden = Set(records.filter { $0.isPrivate || $0.isFrozen }.map(\.id))
        let blocked = Set((desk.taskPairs ?? []).filter { hidden.contains($0.task) || $0.muted == true }.map(\.todo))
        return desk.todos.filter { $0.privateTaskID == nil && !hidden.contains($0.id) && !blocked.contains($0.id) }
    }
    private var preferences: MobileJSON {
        ["language": app?.english == true ? "en" : "zh-Hans", "theme": app?.theme.rawValue ?? "system",
         "tone": app?.tone.rawValue ?? "system", "appearance": app?.theme.rawValue ?? "system"]
    }
    private func prune(_ now: Date, to limit: Int = 10_000) {
        receipts = receipts.filter { now.timeIntervalSince($0.value.created) < 7 * 86400 }
        if receipts.count > limit {
            for row in receipts.sorted(by: { $0.value.used < $1.value.used }).prefix(receipts.count - limit) {
                receipts[row.key] = nil
            }
        }
    }
    private func saveLedger() throws {
        do { try files.save(JSONEncoder().encode(receipts), as: "receipts-v1.json") }
        catch { storageError = true; throw MobileError.storage }
    }
    private func flush() throws {
        guard stateDirty else { return }
        do {
            try files.save(JSONEncoder().encode(checkpoint), as: "sync-v1.json")
            stateDirty = false
        } catch { storageError = true; throw MobileError.storage }
    }

    private func emit(_ op: String, _ body: MobileJSON) {
        checkpoint.cursor += 1
        stateDirty = true
        let event = MobileSyncDelta(seq: syncCursor, op: op, body: body)
        events.append(event)
        if events.count > 2000 { events.removeFirst(events.count - 2000) }
        onEvent?(event)
    }

    private func delta(_ since: Int64) -> MobileJSON {
        let first = events.first.map { $0.seq - 1 } ?? syncCursor
        guard since >= first && since <= syncCursor else { return ["gap": true, "sync_cursor": syncCursor] }
        var page = [MobileJSON](), count = 0
        for event in events where event.seq > since {
            let size = (try? event.packet.mobileData().count) ?? 380_000
            if count + size > 350_000 {
                if page.isEmpty { return ["gap": true, "sync_cursor": syncCursor] }
                break
            }
            count += size + 1
            page.append(event.packet)
        }
        let end = page.last?.mobileInt("seq") ?? since
        return ["gap": false, "events": page, "sync_cursor": end, "cursor": end, "has_more": end < syncCursor]
    }
    private func key(_ kind: String, _ id: UUID) -> String { kind + "/" + id.uuidString }
    private func todoFields(_ row: JournalTodo) -> MobileJSON {
        var result: MobileJSON = ["text": row.text, "due": NSNull(), "priority": row.priority, "finished": NSNull(),
                                  "created": row.created.formatted(.iso8601), "proposed_completion": NSNull()]
        if let finished = row.finished { result["finished"] = finished.formatted(.iso8601) }
        if let due = row.due { result["due"] = due.formatted(.iso8601) }
        if let proposal = row.proposedCompletion {
            result["proposed_completion"] = ["reason": proposal.reason, "at": proposal.at.formatted(.iso8601),
                                             "signature": proposal.signature, "sources": proposal.sources] as MobileJSON
        }
        return result
    }
    private func memoryFields(_ row: MemoryRecord) -> MobileJSON {
        var fields: MobileJSON = ["title": row.title, "body": row.body, "category": row.category.rawValue, "is_private": row.isPrivate,
            "updated": row.updated.formatted(.iso8601), "source": row.source, "state": row.state, "fields": row.fields,
            "pinned": row.pinned, "frozen": row.isFrozen]
        if row.category == .people {
            fields["people_group"] = row.circle.rawValue
            fields["last_activity"] = row.lastActivity?.formatted(.iso8601)
            // Never misrepresent lifetime totals as a rolling contact count.
            switch row.activity(peopleCounts) {
            case .manual(let heat): fields["heat_override"] = heat
            case .cached(let n), .chat(let n), .baseline(let n): fields["interactions"] = max(0, n)
            case .unknown, .sample: break
            }
        }
        return fields
    }
    private func entity(_ kind: String, _ id: UUID, _ fields: MobileJSON) -> MobileJSON {
        let revision = checkpoint.revisions[key(kind, id)] ?? Revision()
        var result = fields
        result["id"] = id.uuidString
        result[kind + "_id"] = id.uuidString
        result["rev"] = revision.rev
        result["field_revs"] = revision.fieldRevs
        return result
    }
    private func todoRow(_ row: JournalTodo) -> MobileJSON { entity("todo", row.id, todoFields(row)) }
    private func memoryRow(_ row: MemoryRecord) -> MobileJSON { entity("memory", row.id, memoryFields(row)) }

    /// Persist field fingerprints only. A private transition also compacts any
    /// earlier public version still present in the in-memory delta history.
    private func observe(_ kind: String, _ id: UUID, _ fields: MobileJSON, visible: Bool) throws {
        let k = key(kind, id)
        var prior = checkpoint.revisions[k] ?? Revision()
        var changes = [String: String]()
        for (field, value) in fields {
            let hash = MobileCrypto.digest(try [field: value].mobileData())
            if hash != prior.hashes[field] { changes[field] = hash }
        }
        // Optional fields can disappear (e.g. unpinning a manual position).
        let removed = prior.hashes.keys.filter { fields[$0] == nil }
        guard !removed.isEmpty || !changes.isEmpty || prior.visible != visible else { return }
        let wasVisible = prior.visible
        prior.rev += 1
        for field in removed {
            prior.hashes[field] = nil
            prior.fieldRevs[field] = prior.rev
        }
        for (field, hash) in changes {
            prior.fieldRevs[field] = prior.rev
            prior.hashes[field] = hash
        }
        prior.visible = visible
        checkpoint.revisions[k] = prior
        stateDirty = true
        if wasVisible && !visible {
            events.removeAll()
            emit(kind + ".delete", ["id": id.uuidString, kind + "_id": id.uuidString])
        } else if started && visible {
            emit(kind + (wasVisible ? ".update" : ".create"), entity(kind, id, fields))
        }
    }

    // Gate expensive reads on actual phone sync. Never scan connector databases on
    // the UI tick. Keep a short in-memory result, invalidated on account changes.
    private func updateSummaries(now: Date) {
        guard let app, test == nil else { return }
        let home = app.home.deletingLastPathComponent()
        if now >= peopleNextCheck || dirty {
            peopleNextCheck = now.addingTimeInterval(30)
            let requests = PeopleView.activityRequests(PeopleView.sources(in: .shared),
                records: records.filter { !$0.isPrivate && !$0.isFrozen })
            if requests != peopleRequests || now >= peopleRetry {
                peopleRetry = .distantFuture
                peopleTask?.cancel()
                peopleRequests = requests
                peopleCounts = [:]
                dirty = true
                if !requests.isEmpty {
                    peopleTask = Task { [weak self] in
                        let result = await PeopleView.loadActivity(requests, root: home)
                        guard !Task.isCancelled, let self, self.peopleRequests == requests,
                              requests == PeopleView.activityRequests(PeopleView.sources(in: .shared),
                                records: self.records.filter { !$0.isPrivate && !$0.isFrozen }) else { return }
                        self.peopleCounts = result.values.reduce(into: [:]) { counts, result in
                            counts.merge(result.counts, uniquingKeysWith: max)
                        }
                        self.dirty = true
                        if result.count < requests.count { self.peopleRetry = Date().addingTimeInterval(60) }
                    }
                }
            }
        }
        guard now >= reviewNextCheck else { return }
        reviewNextCheck = now.addingTimeInterval(30)
        let today = DreamHistory.stamp(now)
        let selected = UserDefaults.standard.string(forKey: ReviewActivitySelection.key) ?? ReviewActivitySelection.standard
        let enabled = ReviewActivitySelection(selected).readable(in: ConnectorHub.shared.items)
        if today != signalDay || enabled != signalSources {
            signals = []
            signalDay = today
            signalSources = enabled
        }
        BriefingStore.shared.load(BriefingKey(.review, day: now, home: app.home))
        BriefingStore.shared.load(BriefingKey(.weekly, day: ReportWeek.containing(now).sunday, home: app.home))
        reviewDirty = true
        signalTask?.cancel()
        signalEpoch = UUID()
        guard !enabled.isEmpty else { return }
        let epoch = signalEpoch
        signalTask = Task { [weak self] in
            let worker = Task.detached(priority: .utility) {
                DaySignal.load(date: now, enabled: enabled, root: home)
            }
            let latest = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
            guard let self, !Task.isCancelled, self.signalEpoch == epoch else { return }
            self.signals = latest
            self.reviewDirty = true
        }
    }

    func refresh() throws {
        guard !storageError else { throw MobileError.storage }
        guard test != nil || (app != nil && memory != nil) else { throw MobileError.unavailable }
        updateSummaries(now: Date())
        if dirty || test != nil {
            reviewDirty = true
            var keys = Set<String>()
            for row in safeTodos {
                keys.insert(key("todo", row.id))
                try observe("todo", row.id, todoFields(row), visible: true)
            }
            for row in records {
                keys.insert(key("memory", row.id))
                try observe("memory", row.id, memoryFields(row), visible: !row.isPrivate && !row.isFrozen)
            }
            for k in Array(checkpoint.revisions.keys) where !keys.contains(k) {
                let old = checkpoint.revisions.removeValue(forKey: k)
                stateDirty = true
                if old?.visible == true, let split = k.firstIndex(of: "/") {
                    let kind = String(k[..<split]), id = String(k[k.index(after: split)...])
                    if kind == "todo" && !desk.todos.isEmpty && desk.todos.contains(where: { $0.id.uuidString == id }) {
                        events.removeAll()
                    }
                    emit(kind + ".delete", ["id": id, kind + "_id": id])
                }
            }
            let chats = desk.chats
            let current = Dictionary(chats.map {
                ($0.id, ChatRevision(count: $0.entries.count, title: $0.title, archived: $0.archived, tools: $0.entries.last?.tools))
            }, uniquingKeysWith: { _, last in last })
            if started {
                for chat in chats where current[chat.id] != previousChats[chat.id] { emit("chat.update", chatRow(chat)) }
                for id in previousChats.keys where current[id] == nil { emit("chat.delete", ["chat_id": id.uuidString]) }
            }
            previousChats = current
            dirty = false
        }
        let active = app?.pending
        if pending != active {
            if let previous = pending {
                var done: MobileJSON = ["chat_id": previous.uuidString, "failed": app?.failed == previous]
                done["tools"] = desk.chats.first { $0.id == previous }?.entries.last?.tools
                emit("chat.done", done)
            }
            pending = active
            lastLive = ""
            lastLiveTools.removeAll()
        }
        if let active, let frame = app?.liveChat {
            let text = frame.text, tools = frame.activity.completedTools
            if text != lastLive || tools != lastLiveTools {
                let append = text.hasPrefix(lastLive)
                let fragment = append ? String(text.dropFirst(lastLive.count)) : text
                emit("chat.delta", ["chat_id": active.uuidString, "text": fragment, "reset": !append, "tools": tools])
                lastLive = text
                lastLiveTools = tools
            }
        }
        if reviewDirty {
            let current = try review([:], cached: true)
            let hash = MobileCrypto.digest(try current.mobileData())
            if started && previousReview != hash { emit("review.update", current) }
            previousReview = hash
            reviewDirty = false
        }
        started = true
        try flush()
    }

    private static let mutations: Set<String> = [
        "todo.create", "todo.update", "todo.delete", "todo.resolve_proposal", "memory.create", "memory.update",
        "memory.organize", "chat.send", "chat.steer",
        "dream.action", "dream.trigger", "push.test", "voice.start"
    ]

    /// Persist a reservation before calling a potentially re-entrant or non-transactional
    /// native API. A crash between dispatch and receipt must never relaunch a task.
    func handle(_ request: MobileJSON, device: MobilePairedDevice, sid: String, now: Date = Date()) async throws -> MobileJSON {
        guard !device.revoked else { throw MobileError.revoked }
        guard let op = request.mobileString("op"), let body = request["body"] as? MobileJSON else { throw MobileError.malformed }
        guard op == "work.list" || !op.hasPrefix("work.") else { throw MobileError.unsupported }
        try refresh()
        let session = device.id + "/" + sid
        let opID = request.mobileString("op_id") ?? body.mobileString("op_id")
        let mutation = Self.mutations.contains(op) || (op == "chat.stop" && opID != nil)
        let base = request.mobileInt("base_rev") ?? body.mobileInt("base_rev")
        var receiptKey: String?
        if mutation {
            guard let opID, let uuid = UUID(uuidString: opID) else { throw MobileError.invalid_op_id }
            let k = device.id + "/" + uuid.uuidString
            prune(now)
            if var prior = receipts[k] {
                guard prior.op == op else { throw MobileError.invalid_op_id }
                guard let raw = prior.result else { throw MobileError.busy }
                prior.used = now
                receipts[k] = prior
                try saveLedger()
                var result = try MobileCrypto.json(raw)
                result["deduped"] = true
                return result
            }
            if op == "chat.send" {
                let ts = request.mobileInt("ts") ?? body.mobileInt("queued_at_ms")
                if let ts, now.timeIntervalSince1970 - Double(ts) / 1000 > 300, body.mobileBool("confirmed") != true {
                    return ["needs_confirm": true, "status": "needs_confirm"]
                }
            }
            prune(now, to: 9999)
            receipts[k] = Receipt(op: op, created: now, used: now, result: nil)
            try saveLedger()
            receiptKey = k
        }
        var result: MobileJSON
        do {
            let unlocked = device.allowPrivateMemory && (leases[session] ?? .distantPast) > now
            switch op {
            case "sync.snapshot":
                result = try snapshot(device, body: body)
            case "sync.delta":
                result = delta(body.mobileInt("since_seq") ?? request.mobileInt("cursor") ?? 0)
            case "sync.ack":
                guard let cursor = body.mobileInt("cursor") ?? request.mobileInt("cursor"), (0...syncCursor).contains(cursor)
                else { throw MobileError.invalid_revision }
                ack[device.id] = max(cursor, ack[device.id] ?? 0)
                result = ["cursor": cursor]
            case "memory.unlock_private":
                result = try unlock(body, device: device, sid: sid, now: now)
            case "memory.list":
                let include = body.mobileBool("include_private") == true
                guard !include || unlocked else { throw MobileError.private_locked }
                let query = body.mobileString("query") ?? "", category = body.mobileString("category") ?? ""
                let rows = records.filter {
                    (include || !$0.isPrivate) && (!$0.isFrozen || body.mobileBool("include_frozen") == true) &&
                    (category.isEmpty || $0.category.rawValue == category) &&
                    (query.isEmpty || $0.searchText(app?.english ?? false).localizedCaseInsensitiveContains(query))
                }
                result = try paged(["memories": rows.map(memoryRow)], body: body)
                result["never_cache"] = include
            case "memory.create", "memory.update", "memory.organize":
                result = try editMemory(op, body, base: base, unlocked: unlocked)
            case "todo.create", "todo.update", "todo.delete", "todo.resolve_proposal":
                result = try editTodo(op, body, base: base)
            case "chat.list", "chat.get", "chat.send", "chat.stop", "chat.steer":
                result = try chat(op, body, device: device, unlocked: unlocked)
            case "dream.status", "dream.action", "dream.trigger":
                result = try dream(op, body, now: now)
            case "review.get":
                result = try review(body)
            case "work.list":
                result = ["work_sessions": [MobileJSON]()]
            case "push.test":
                guard let sendPush else { throw MobileError.unavailable }
                result = try await sendPush(device.id)
            case "voice.start":
                guard let voiceStart else { throw MobileError.unavailable }
                result = try voiceStart(body, device, sid)
            default: throw MobileError.unsupported
            }
        } catch {
            if let receiptKey {
                receipts.removeValue(forKey: receiptKey)
                try saveLedger()
            }
            throw error
        }
        if let receiptKey {
            if result.mobileBool("conflict") == true {
                result["op_id"] = opID
                // The conflict may contain a private body. There was no committed operation.
                receipts.removeValue(forKey: receiptKey)
            } else {
                receipts[receiptKey]?.result = try result.mobileData()
                let point: JarvisHookPoint = op.hasPrefix("memory.") ? .memoryChanged :
                    op.hasPrefix("chat.") ? .chatStarted : .homeToolFinished
                JarvisHookRegistry.shared.notify(point: point, payload: .init(source: "mobile", metadata: ["op": op]))
            }
            try saveLedger()
            try refresh()
        }
        return result
    }

    private func snapshot(_ device: MobilePairedDevice, body: MobileJSON) throws -> MobileJSON {
        var state = try paged(["chats": desk.chats.map(chatRow), "todos": safeTodos.map(todoRow),
            "memories": records.filter { !$0.isPrivate && !$0.isFrozen }.map(memoryRow),
            "work_sessions": [MobileJSON]()], body: body, budget: 260_000)
        state["preferences"] = preferences
        state["dream_digest"] = dreamStatus()
        state["daily_review"] = try review([:], cached: true)
        state["sync_cursor"] = syncCursor
        let capabilities = ["chat", "todo", "memory", "dream", "review", "voice"] +
            (device.allowPrivateMemory ? ["private_memory"] : [])
        state["capabilities"] = capabilities
        state["max_mobile_access"] = device.maxAccess.wire
        state["devices"] = [["id": device.id, "name": device.name, "access": device.maxAccess.wire,
                              "paired_at": device.pairedAt.formatted(.iso8601), "last_seen": device.lastSeenAt.formatted(.iso8601),
                              "capabilities": capabilities] as MobileJSON]
        return state
    }

    private func paged(_ sections: [String: [MobileJSON]], body: MobileJSON, budget: Int = 345_000) throws -> MobileJSON {
        let offset = max(0, Int(body.mobileInt("offset") ?? 0))
        var index = 0, bytes = 0, more = false
        var result = MobileJSON()
        for name in sections.keys.sorted() {
            var page = [MobileJSON]()
            for item in sections[name] ?? [] {
                if index < offset { index += 1; continue }
                let size = try item.mobileData().count + 1
                if more || bytes + size > budget {
                    guard bytes > 0 else { throw MobileError.oversized }
                    more = true
                    break
                }
                page.append(item)
                bytes += size
                index += 1
            }
            result[name] = page
        }
        if more { result["next_offset"] = index }
        return result
    }

    static func challenge(sid: String, timestamp: Int64) -> Data {
        MobileCrypto.bytes("jarvis-private-v1:" + sid + ":") + MobileCrypto.be(UInt64(bitPattern: timestamp))
    }
    private func unlock(_ body: MobileJSON, device: MobilePairedDevice, sid: String, now: Date) throws -> MobileJSON {
        let session = device.id + "/" + sid
        guard device.allowPrivateMemory, let ts = body.mobileInt("biometric_attestation_ts"), ts > 0,
              abs(now.timeIntervalSince1970 - Double(ts) / (ts > 10_000_000_000 ? 1000 : 1)) <= 60,
              ts > (unlockedAt[session] ?? 0), let sig = try? MobileCrypto.decode(body.mobileString("challenge_sig"), length: 64),
              let key = try? Curve25519.Signing.PublicKey(rawRepresentation: device.clientIK),
              key.isValidSignature(sig, for: Self.challenge(sid: sid, timestamp: ts)) else { throw MobileError.private_locked }
        unlockedAt[session] = ts
        leases[session] = now.addingTimeInterval(300)
        return ["unlocked": true, "lease_seconds": 300, "expires_at": Int64(now.timeIntervalSince1970) + 300, "never_cache": true]
    }

    private func conflict(_ kind: String, id: UUID, server: MobileJSON, patch: MobileJSON, base: Int64?,
                          deletion: Bool = false) throws -> MobileJSON? {
        guard let rev = checkpoint.revisions[key(kind, id)], let base, base >= 0, base <= rev.rev else {
            throw MobileError.invalid_revision
        }
        let fields = rev.fieldRevs.filter { (deletion || patch[$0.key] != nil) && $0.value > base }.keys.sorted()
        guard !fields.isEmpty else { return nil }
        return ["conflict": true, "entity": kind, "entity_id": id.uuidString, "server_version": server,
                "client_patch": patch, "conflicting_fields": fields]
    }

    private func uuid(_ body: MobileJSON, _ field: String) throws -> UUID {
        guard let id = body.mobileString(field).flatMap(UUID.init(uuidString:)) else { throw MobileError.malformed }
        return id
    }
    private func text(_ body: MobileJSON, _ key: String, _ limit: Int = 32000) throws -> String {
        guard let value = body.mobileString(key)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !value.isEmpty, value.utf8.count <= limit, !value.utf8.contains(0) else { throw MobileError.malformed }
        return value
    }
    private func date(_ value: Any?) throws -> Date? {
        if value == nil || value is NSNull { return nil }
        if let s = value as? String {
            if let d = try? Date(s, strategy: .iso8601.time(includingFractionalSeconds: true)) { return d }
            if let d = try? Date(s, strategy: .iso8601) { return d }
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.dateFormat = "yyyy-MM-dd"
            if let d = f.date(from: s), f.string(from: d) == s { return d }
        }
        if let n = value as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() {
            let s = n.doubleValue / (abs(n.doubleValue) > 1e11 ? 1000 : 1)
            if abs(s) < 253402300800 { return Date(timeIntervalSince1970: s) }
        }
        throw MobileError.malformed
    }
    private func changes(_ body: MobileJSON, allowed: Set<String>) throws -> MobileJSON {
        let patch: MobileJSON
        if let value = body["patch"] {
            guard let fields = value as? MobileJSON, Set(fields.keys).isSubset(of: allowed) else { throw MobileError.malformed }
            patch = fields
        } else { patch = body.filter { allowed.contains($0.key) } }
        guard !patch.isEmpty else { throw MobileError.malformed }
        return patch
    }
    private func editTodo(_ op: String, _ body: MobileJSON, base: Int64?) throws -> MobileJSON {
        let creating = op == "todo.create"
        let id = try creating ? UUID() : uuid(body, "todo_id")
        var item = JournalTodo(id: id, text: "")
        if !creating {
            guard let found = safeTodos.first(where: { $0.id == id }) else { throw MobileError.not_found }
            item = found
        }
        if op == "todo.delete" {
            if let conflict = try conflict("todo", id: id, server: todoRow(item), patch: [:], base: base, deletion: true) {
                return conflict
            }
            if let app {
                let old = app.desk
                app.discardTodo(item)
                if app.storageProblem { app.adoptDreamDesk(old); throw MobileError.storage }
            } else { test?.desk.todos.removeAll { $0.id == id } }
            dirty = true
            return ["todo_id": id.uuidString, "deleted": true]
        }
        if op == "todo.resolve_proposal" {
            guard let accept = body.mobileBool("accept"), let proposal = item.proposedCompletion,
                  body["signature"] == nil || body.mobileString("signature") == proposal.signature
            else { throw MobileError.invalid_revision }
            item.resolveProposal(completed: accept)
        } else {
            let patch = try changes(body, allowed: ["text", "due", "priority", "finished"])
            if !creating, let conflict = try conflict("todo", id: id, server: todoRow(item), patch: patch, base: base) {
                return conflict
            }
            if creating || patch["text"] != nil { item.text = try text(patch, "text", 6400) }
            if patch["due"] != nil { item.due = try date(patch["due"]) }
            if patch["priority"] != nil {
                guard let value = patch.mobileBool("priority") else { throw MobileError.malformed }
                item.priority = value
            }
            if patch["finished"] != nil {
                if let value = patch.mobileBool("finished") { item.finished = value ? (item.finished ?? Date()) : nil }
                else { item.finished = try date(patch["finished"]) }
            }
        }
        if let app {
            guard app.persist(item) else { throw MobileError.storage }
        } else if let test {
            test.desk.todos.removeAll { $0.id == id }
            test.desk.todos.insert(item, at: 0)
        }
        dirty = true
        try refresh()
        return ["todo_id": id.uuidString, "id": id.uuidString, "rev": checkpoint.revisions[key("todo", id)]?.rev ?? 1]
    }

    private func editMemory(_ op: String, _ body: MobileJSON, base: Int64?, unlocked: Bool) throws -> MobileJSON {
        if op == "memory.organize" {
            guard let strings = body["ids"] as? [String], (1...256).contains(strings.count),
                  let action = body.mobileString("action") else { throw MobileError.malformed }
            let ids = strings.compactMap(UUID.init(uuidString:))
            let unique = Set(ids)
            var rows = records
            let selected = rows.filter { unique.contains($0.id) }
            guard unique.count == strings.count, selected.count == unique.count else { throw MobileError.not_found }
            guard unlocked || !selected.contains(where: \.isPrivate) else { throw MobileError.private_locked }
            switch action {
            case "merge":
                guard ids.count > 1, let keep = ids.first, Set(selected.map(\.isPrivate)).count == 1 else { throw MobileError.malformed }
                let body = selected.map { $0.body.isEmpty ? $0.title : $0.body }.joined(separator: "\n\n")
                try MemoryConsolidation.remove(unique.subtracting([keep]), keeping: keep, body: body,
                                               rows: &rows, automatic: false, now: Date())
            case "archive", "freeze", "unfreeze", "pin", "unpin":
                for i in rows.indices where unique.contains(rows[i].id) {
                    if action == "pin" || action == "unpin" {
                        guard !rows[i].isFrozen else { throw MobileError.invalid_revision }
                        rows[i].pinned = action == "pin"
                    } else { rows[i].frozenAt = action == "unfreeze" ? nil : Date() }
                    rows[i].updated = Date()
                }
            default: throw MobileError.unsupported
            }
            if let memory {
                guard memory.commitConsolidation(rows) else { throw MobileError.storage }
            } else { test?.memories = rows }
            dirty = true
            return ["count": ids.count, "action": action]
        }

        let creating = op == "memory.create"
        let id = try creating ? UUID() : uuid(body, "memory_id")
        var row = MemoryRecord(id: id, title: "", body: "", category: .knowledge, source: "MemoraX Work")
        if !creating {
            guard let record = records.first(where: { $0.id == id && !$0.isFrozen }) else { throw MobileError.not_found }
            row = record
        }
        let patch = try changes(body, allowed: ["title", "body", "category", "people_group", "is_private", "state", "fields", "pinned"])
        guard unlocked || (!row.isPrivate && patch.mobileBool("is_private") != true) else { throw MobileError.private_locked }
        if !creating, let conflict = try conflict("memory", id: id, server: memoryRow(row), patch: patch, base: base) {
            var result = conflict
            if row.isPrivate { result["never_cache"] = true }
            return result
        }
        if creating || patch["title"] != nil { row.title = try text(patch, "title", 2048) }
        if patch["body"] != nil {
            guard let value = patch.mobileString("body"), value.utf8.count <= 128000 else { throw MobileError.malformed }
            row.body = value
        }
        if patch["category"] != nil {
            guard let value = patch.mobileString("category").flatMap(MemoryCategory.init(rawValue:)) else { throw MobileError.malformed }
            row.category = value
        }
        if patch["people_group"] != nil {
            guard row.category == .people, let group = patch.mobileString("people_group").flatMap(PeopleGroup.init(rawValue:))
            else { throw MobileError.malformed }
            row.peopleGroup = group
        }
        if patch["state"] != nil {
            guard let value = patch.mobileInt("state"), row.category.states.indices.contains(Int(value))
            else { throw MobileError.malformed }
            row.state = Int(value)
        }
        if patch["is_private"] != nil {
            guard let value = patch.mobileBool("is_private") else { throw MobileError.malformed }
            row.isPrivate = value
        }
        if patch["pinned"] != nil {
            guard let value = patch.mobileBool("pinned") else { throw MobileError.malformed }
            row.pinned = value
        }
        if patch["fields"] != nil {
            guard let value = patch["fields"] as? [String: String], value.count <= 128,
                  value.reduce(0, { $0 + $1.key.utf8.count + $1.value.utf8.count }) <= 64000 else { throw MobileError.malformed }
            row.fields = value
        }
        row.updated = Date()
        if let memory {
            guard memory.save(row) else { throw MobileError.storage }
        } else if let test {
            test.memories.removeAll { $0.id == id }
            test.memories.insert(row, at: 0)
        }
        dirty = true
        try refresh()
        return ["memory_id": id.uuidString, "id": id.uuidString, "rev": checkpoint.revisions[key("memory", id)]?.rev ?? 1,
                "never_cache": row.isPrivate]
    }

    private func chatRow(_ chat: ChatLog) -> MobileJSON {
        var row: MobileJSON = ["chat_id": chat.id.uuidString, "id": chat.id.uuidString, "title": chat.title,
                               "entry_count": chat.entries.count, "running": app?.isChatPending(chat.id) == true]
        row["updated"] = chat.entries.last?.time.formatted(.iso8601)
        row["preview"] = chat.entries.last.map { String($0.text.prefix(160)) }
        row["tools"] = chat.entries.last?.tools
        row["archived_at"] = chat.archivedAt?.formatted(.iso8601)
        row["pinned_at"] = chat.pinnedAt?.formatted(.iso8601)
        return row
    }

    private func chat(_ op: String, _ body: MobileJSON, device: MobilePairedDevice, unlocked: Bool) throws -> MobileJSON {
        if op == "chat.list" { return try paged(["chats": desk.chats.map(chatRow)], body: body) }
        let newChat = op == "chat.send" && body.mobileBool("new_chat") == true
        let id = try newChat ? UUID() : uuid(body, "chat_id")
        let original = desk.chats.first { $0.id == id }
        guard newChat || original != nil else { throw MobileError.not_found }
        var log = original ?? ChatLog(id: id)
        switch op {
        case "chat.get":
            let limit = min(200, max(1, Int(body.mobileInt("limit") ?? 60)))
            let before = min(log.entries.count + 1, max(1, Int(body.mobileInt("before_seq") ?? Int64(log.entries.count + 1))))
            var packets = [MobileJSON](), bytes = 0
            for i in (0..<(before - 1)).reversed().prefix(limit) {
                let entry = log.entries[i]
                var item: MobileJSON = ["id": entry.id.uuidString, "user": entry.user, "seq": i + 1, "text": entry.text,
                                        "time": entry.time.formatted(.iso8601), "context_count": entry.contextCount]
                item["provider"] = entry.provider
                item["model"] = entry.model
                item["scope"] = entry.scope
                item["tools"] = entry.tools
                item["attachments"] = entry.attachments
                item["voice"] = entry.voice
                let size = try item.mobileData().count
                if bytes + size > 350000 {
                    guard !packets.isEmpty else { throw MobileError.oversized }
                    break
                }
                bytes += size
                packets.append(item)
            }
            var row = chatRow(log)
            row["entries"] = Array(packets.reversed())
            row["has_more"] = before - 1 > packets.count
            return row
        case "chat.stop":
            if let app {
                guard app.pending == id else { throw MobileError.not_found }
                app.cancel()
            }
            emit("chat.done", ["chat_id": id.uuidString, "stopped": true])
        case "chat.steer":
            let message = try text(body, "text")
            if let app {
                guard app.pending == id, let driver = app.guideDriver, driver.canGuide,
                      log.entries.last(where: \.user)?.scope != "full" || (device.maxAccess == .full && unlocked),
                      driver.guide(message, receipt: { _ in }) else { throw MobileError.busy }
            } else if let i = test?.desk.chats.firstIndex(where: { $0.id == id }) {
                test?.desk.chats[i].entries.append(Entry(user: true, text: message, guidance: true))
            }
        default:
            let message = try text(body, "text", 128000)
            let scope = body.mobileString("scope") ?? "selected"
            let selected = ["selected", "off", "readOnly", "restricted"].contains(scope)
            guard selected || ["memory", "full"].contains(scope) else { throw MobileError.invalid_access }
            if scope == "full" && (device.maxAccess != .full || !unlocked) { throw MobileError.invalid_access }
            let attachments = body["attachments"] as? [Any] ?? []
            let ids = attachments.compactMap { ($0 as? String ?? ($0 as? MobileJSON)?.mobileString("memory_id")).flatMap(UUID.init(uuidString:)) }
            guard ids.count == attachments.count, ids.count <= 5, Set(ids).count == ids.count,
                  ids.allSatisfy({ id in records.contains { $0.id == id && !$0.isFrozen && !$0.isPrivate } })
            else { throw MobileError.unauthorized }
            if let app {
                guard app.pending == nil, !app.voice.active, !app.firstRunning, !app.storageProblem,
                      app.chatInput.pendingTransfers == 0, selected || app.effectiveHomeAccess.rawValue == scope
                else { throw MobileError.busy }
                // Do not discard local files, memories, draft text or sidebar selection.
                let old = (app.chatID, app.chatInput.address, app.draft, app.chosen, app.chatInput.files, app.chatInput.error)
                defer {
                    app.chatID = old.0
                    app.chatInput.address = old.1
                    (app.draft, app.chosen, app.chatInput.files, app.chatInput.error) = (old.2, old.3, old.4, old.5)
                }
                app.chatID = original?.id
                app.chatInput.address = id
                (app.draft, app.chosen, app.chatInput.files) = (message, ids, [])
                app.send(records: records.filter { !$0.isPrivate }, singleAction: selected)
                guard app.pending == id else { throw MobileError.unavailable }
            } else if let test {
                log.entries.append(Entry(user: true, text: message, scope: scope))
                test.desk.chats.removeAll { $0.id == id }
                test.desk.chats.insert(log, at: 0)
                emit("chat.delta", ["chat_id": id.uuidString, "text": message, "role": "user"])
                emit("chat.done", ["chat_id": id.uuidString])
            }
        }
        dirty = true
        return ["chat_id": id.uuidString]
    }

    private var history: DreamHistory { test?.dream ?? DreamRuntime.shared.history }
    private func dreamStatus() -> MobileJSON {
        let data = history, latest = data.entries.last(where: { !$0.replay })
        let visible = Set(safeTodos.map(\.id))
        let pending = data.messages.filter {
            !$0.replay && $0.resolved == nil && ($0.todo.map(visible.contains) ?? true) &&
                (checkpoint.snooze[$0.id] ?? .distantPast) <= Date()
        }.suffix(40).map { note -> MobileJSON in
            ["id": note.id, "title": String(note.title.prefix(150)), "body": String(note.text.prefix(320)),
             "kind": note.kind, "at": note.at.formatted(.iso8601)]
        }
        let focus = (data.attention ?? []).filter {
            !$0.replay && $0.read == nil && $0.dismissedAt == nil && (checkpoint.snooze[$0.id] ?? .distantPast) <= Date()
        }.suffix(20).map { item -> MobileJSON in
            ["id": item.id, "at": item.at.formatted(.iso8601), "created": item.created.filter(visible.contains).map(\.uuidString),
             "due": item.due.filter(visible.contains).map(\.uuidString)]
        }
        var result: MobileJSON = ["summary": String((latest?.summary ?? "").prefix(4000)), "attention": focus,
            "proposals": pending.filter { $0.mobileString("kind") != "question" },
            "questions": pending.filter { $0.mobileString("kind") == "question" },
            "status": test == nil ? DreamRuntime.shared.running ?? (DreamRuntime.shared.paused ? "paused" : "idle") : "idle"]
        result["at"] = latest?.saved.formatted(.iso8601)
        result["next_run"] = (test == nil ? DreamRuntime.shared.nextTrigger : data.nextTrigger)?.formatted(.iso8601)
        return result
    }

    private func dream(_ op: String, _ body: MobileJSON, now: Date) throws -> MobileJSON {
        if op == "dream.status" { return dreamStatus() }
        if op == "dream.trigger" {
            let kind = try text(body, "kind")
            guard ["daily", "incremental"].contains(kind) else { throw MobileError.malformed }
            if let app, let memory {
                guard app.effectiveHomeAccess == .full, !DreamRuntime.shared.paused, DreamRuntime.shared.running == nil
                else { throw MobileError.busy }
                if kind == "daily" {
                    let args: MobileJSON = ["day": DreamHistory.stamp(now), "replace": true]
                    let status = try DreamingEngine.shared.command("review_generate", args: args, app: app, memories: memory, through: now)
                    guard status.mobileString("status") == "running" else { throw MobileError.unavailable }
                } else {
                    DreamRuntime.shared.tick(app: app, memories: memory, manual: true)
                    guard DreamRuntime.shared.running != nil else { throw MobileError.busy }
                }
            } else { test?.triggers.append(kind) }
            return ["accepted": true, "kind": kind]
        }
        let id = try text(body, "item_id", 256), action = try text(body, "decision", 32)
        guard ["accept", "dismiss", "snooze"].contains(action) else { throw MobileError.malformed }
        let message = history.messages.firstIndex { $0.id == id && !$0.replay && $0.resolved == nil }
        let focus = history.attention?.firstIndex { $0.id == id && !$0.replay && $0.read == nil && $0.dismissedAt == nil }
        guard message != nil || focus != nil else { throw MobileError.not_found }
        if action == "snooze" {
            checkpoint.snooze = checkpoint.snooze.filter { $0.value > now }
            checkpoint.snooze[id] = now.addingTimeInterval(3600)
            stateDirty = true
        } else if let app {
            if message != nil {
                DreamRuntime.shared.resolve(id, response: action == "accept" ? (body.mobileString("response") ?? action) : nil, app: app)
                guard history.messages.contains(where: { $0.id == id && $0.resolved != nil }) else { throw MobileError.storage }
            } else if !DreamRuntime.shared.markRead(id, app: app, dismiss: action == "dismiss") { throw MobileError.storage }
        } else if let message { test?.dream.messages[message].resolved = now }
        else if let focus { test?.dream.attention?[focus].read = now }
        emit("dream.status", dreamStatus())
        return ["item_id": id, "decision": action]
    }

    private func review(_ body: MobileJSON, cached: Bool = false) throws -> MobileJSON {
        let day = try date(body["date_iso"]) ?? Date()
        let completed = safeTodos.filter { $0.finished.map { Calendar.current.isDate($0, inSameDayAs: day) } == true }
        var result: MobileJSON = ["date_iso": DreamHistory.stamp(day), "completed_todos": completed.map(todoRow),
                                  "hourly_activity": [], "daily_summary": "", "weekly_summary": ""]
        if let app {
            let book = BriefingStore.shared
            let today = BriefingKey(.review, day: day, home: app.home)
            let week = BriefingKey(.weekly, day: ReportWeek.containing(day).sunday, home: app.home)
            if !cached {
                book.load(today)
                book.load(week)
            }
            result["daily_summary"] = book.pages[today]?.body ?? ""
            result["weekly_summary"] = book.pages[week]?.body ?? ""
            let selected = UserDefaults.standard.string(forKey: ReviewActivitySelection.key) ?? ReviewActivitySelection.standard
            let enabled = ReviewActivitySelection(selected).readable(in: ConnectorHub.shared.items)
            let activity = cached ? (signalDay == DreamHistory.stamp(day) ? signals.filter { enabled.contains($0.id) } : [])
                : DaySignal.load(date: day, enabled: enabled, root: app.home.deletingLastPathComponent())
            result["hourly_activity"] = activity.map { ["id": $0.id, "hours": $0.hours] as MobileJSON }
        }
        return result
    }
}
