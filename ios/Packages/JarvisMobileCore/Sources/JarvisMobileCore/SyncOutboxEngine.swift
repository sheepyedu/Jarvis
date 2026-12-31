import Foundation
import Observation

/// A single writer for the optimistic view and its underlying authoritative replica.
/// The durable outbox is separate from the optional encrypted read-only index.
/// Conflict server versions and the complete snapshot are never serialized.
@MainActor @Observable
public final class SyncOutboxEngine {
    public private(set) var snapshot: SyncSnapshot
    public private(set) var pending: [OutboxMutation] = []
    public private(set) var conflicts: [MobileSyncConflict] = []
    public private(set) var needsSnapshot = false
    public private(set) var isDraining = false
    public private(set) var previewSavedAt: Date?
    public var showingPreview: Bool { previewSavedAt != nil }
    @ObservationIgnored private var cache: MobilePreviewCache?
    @ObservationIgnored private var writePreview: Task<Void, Never>?
    @ObservationIgnored private var skipPreview = false
    @ObservationIgnored private var generation = UUID()
    @ObservationIgnored private var previewGeneration = 0
    public let highRiskHoldSeconds: TimeInterval
    public var cursor: Int { snapshot.syncCursor }
    @ObservationIgnored private var base: SyncSnapshot
    @ObservationIgnored private var fileURL: URL?
    @ObservationIgnored private var transport: (any MobileTransportProtocol)?
    @ObservationIgnored private var refreshing: Task<Void, Error>?
    @ObservationIgnored private var inFlight: String?
    @ObservationIgnored private var hasSnapshot: Bool
    @ObservationIgnored private var minimumSnapshotCursor = 0

    public init(
        snapshot: SyncSnapshot? = nil, highRiskHoldSeconds: TimeInterval = 300,
        transport: (any MobileTransportProtocol)? = nil
    ) {
        let initial = snapshot?.publicView ?? .init()
        self.snapshot = initial
        base = initial
        hasSnapshot = snapshot != nil
        self.highRiskHoldSeconds = highRiskHoldSeconds
        self.transport = transport
    }

    public convenience init(
        fileURL: URL, snapshot: SyncSnapshot? = nil, highRiskHoldSeconds: TimeInterval = 300,
        transport: (any MobileTransportProtocol)? = nil, preview: MobilePreviewCache? = nil
    ) throws {
        self.init(snapshot: snapshot, highRiskHoldSeconds: highRiskHoldSeconds, transport: transport)
        self.fileURL = fileURL
        cache = preview
        if snapshot == nil, let preview {
            if let restored = preview.load() {
                base = restored.index
                self.snapshot = base
                previewSavedAt = restored.saved
                // No partial preview may ever be acknowledged as a full replica.
                needsSnapshot = true
            } else {
                preview.remove()
            }
        }
        if FileManager.default.fileExists(atPath: fileURL.path) {
            let stored = try JSONDecoder().decode([OutboxMutation].self, from: Data(contentsOf: fileURL))
            var ids = Set<String>()
            for var item in stored {
                guard let uuid = UUID(uuidString: item.opId), ids.insert(uuid.uuidString).inserted,
                    !item.isPrivate, !OutboxMutation.sensitive(.object(item.body))
                else { throw SyncError.invalidMutation }
                // Server versions are deliberately volatile. Recheck against fresh Mac state.
                if item.status == .conflicted { item.status = .queued }
                pending.append(item)
            }
            try update()
        }
    }

    public func attach(_ transport: any MobileTransportProtocol) { self.transport = transport }

    /// Fence writes from old socket replies and outstanding encodes before
    /// switching pairings or removing files upon revocation.
    public func detach() {
        generation = UUID()
        refreshing?.cancel()
        writePreview?.cancel()
        cache = nil
        transport = nil
        fileURL = nil
    }

    private func invalidatePreview() {
        writePreview?.cancel()
        writePreview = nil
        cache?.remove()
    }

    private func publishPreview(immediate: Bool = false) {
        guard cache != nil, hasSnapshot, !skipPreview else { return }
        previewGeneration &+= 1
        guard writePreview == nil else { return }
        writePreview = Task { [weak self] in
            if !immediate { try? await Task.sleep(for: .milliseconds(350)) }
            guard !Task.isCancelled, let self else { return }
            self.writePreview = nil
            await self.flushPreview()
        }
    }

    public func flushPreview() async {
        guard let cache, hasSnapshot, !skipPreview else { return }
        writePreview?.cancel()
        let value = base
        let savedGeneration = previewGeneration
        let job = Task { [weak self] in
            let data = await Task.detached(priority: .utility) { try? cache.encode(value) }.value
            guard let self, !Task.isCancelled else { return }
            self.writePreview = nil
            guard let data else { cache.remove(); return }
            do { try cache.save(data) } catch { cache.remove() }
            if self.previewGeneration != savedGeneration { self.publishPreview() }
        }
        writePreview = job
        await job.value
    }

    @discardableResult
    public func enqueue(
        op: String, body: MobileBody, baseRev: Int? = nil, opId: String = UUID().uuidString,
        highRisk: Bool = false, isPrivate: Bool = false, now: Date = Date()
    ) throws -> String {
        guard let uuid = UUID(uuidString: opId), !op.isEmpty, baseRev.map({ $0 >= 0 }) ?? true,
            !["memory.unlock_private", "memory.list", "voice.audio_up", "voice.audio_down"].contains(op)
        else { throw SyncError.invalidMutation }
        var body = body
        // A private create must never become public merely because a caller
        // supplied the privacy flag outside the method-specific patch.
        if isPrivate && op == "memory.create" {
            if var patch = body["patch"]?.object {
                patch["is_private"] = true
                body["patch"] = .object(patch)
            } else {
                body["is_private"] = true
            }
        }
        if let previous = pending.first(where: { UUID(uuidString: $0.opId) == uuid }) {
            guard previous.op == op, previous.body == body else { throw SyncError.invalidMutation }
            return previous.opId
        }
        var item = OutboxMutation(
            opId: opId, op: op, body: body, baseRev: baseRev, queuedAt: now,
            highRisk: highRisk || OutboxMutation.risky(op, body),
            isPrivate: isPrivate || OutboxMutation.sensitive(.object(body)))
        if item.entity == "todo" || item.entity == "memory" {
            guard body["task_domain"] == nil && item.patch["task_domain"] == nil else {
                throw SyncError.invalidMutation
            }
        }
        if op == "memory.create" || op == "memory.update" {
            for case let category? in [body["category"], body["patch"]?.object?["category"]] {
                guard category.string.flatMap(MobileMemoryCategory.init(rawValue:)) != nil else {
                    throw SyncError.invalidMutation
                }
            }
        }
        if let id = item.entityID, ["todo.update", "todo.delete", "memory.update"].contains(op) {
            if item.baseRev == nil { item.baseRev = try snapshot.version(entity: item.entity, id: id)?["rev"]?.int }
            if item.entity == "memory" && !snapshot.memories.contains(where: { $0.id == id && !$0.isPrivate }) {
                item.isPrivate = true
            }
        }
        // Validate typed edits before mutating the queue.
        var preview = snapshot
        try preview.project(item)
        pending.append(item)
        do { try update() } catch {
            pending.removeAll { $0.opId == opId }
            conflicts.removeAll { $0.opId == opId }
            try rebuild()
            throw error
        }
        return opId
    }

    public func confirm(id: String, now: Date = Date()) throws {
        guard let index = pending.firstIndex(where: { $0.id == id && $0.status == .needsConfirmation }) else {
            throw SyncError.unknownItem
        }
        pending[index].status = .queued
        pending[index].queuedAt = now
        pending[index].confirmed = true
        try update()
    }

    public func dependentCount(id: String) -> Int {
        guard let creator = pending.first(where: { $0.id == id }) else { return 0 }
        return pending.filter { $0.depends(on: creator) }.count
    }

    public func discard(id: String, includingDependents: Bool = false) throws {
        guard let item = pending.first(where: { $0.id == id }) else { throw SyncError.unknownItem }
        let ids = Set(pending.filter { $0.id == id || $0.depends(on: item) }.map(\.id))
        guard (includingDependents || ids.count == 1), !ids.contains(where: { $0 == inFlight }) else {
            throw SyncError.invalidMutation
        }
        let previous = (pending, conflicts, snapshot)
        pending.removeAll { ids.contains($0.id) }
        conflicts.removeAll { ids.contains($0.opId) }
        do { try update() } catch {
            (pending, conflicts, snapshot) = previous
            throw error
        }
    }

    /// A resolution is a new intent. Retransmissions of the original operation
    /// always retain its op_id, even after a crash or lost receipt.
    public func resolveConflict(id: String, choice: ConflictChoice) throws {
        guard let conflict = conflicts.first(where: { $0.id == id }),
            let index = pending.firstIndex(where: { $0.id == conflict.opId })
        else { throw SyncError.unknownItem }
        var item = pending.remove(at: index)
        conflicts.removeAll { $0.id == id }
        var patch = conflict.clientPatch
        if choice == .useMac { for key in conflict.conflictingFields { patch[key] = nil } }
        if choice == .keepMobile || (!patch.isEmpty && item.op != "todo.delete") {
            item.opId = UUID().uuidString
            item.baseRev = conflict.serverVersion["rev"]?.int
            item.status = .queued
            item.attempts = 0
            if item.op != "todo.delete" {
                item.body = [conflict.entity + "_id": .string(conflict.entityID), "patch": .object(patch)]
            }
            pending.insert(item, at: index)
        }
        try update()
    }

    public func install(_ value: SyncSnapshot) throws {
        try install(value, suppressCache: false)
    }

    private func install(_ value: SyncSnapshot, suppressCache: Bool) throws {
        guard value.syncCursor >= 0 else { throw SyncError.inconsistentSnapshot }
        invalidatePreview()
        skipPreview = suppressCache
        previewSavedAt = nil
        base = value.publicView
        hasSnapshot = true
        needsSnapshot = false
        minimumSnapshotCursor = 0
        try update()
        publishPreview(immediate: true)
    }

    /// Event cursors must be contiguous. A receipt cursor alone never advances
    /// this watermark because it can skip unrelated writes from another device.
    @discardableResult
    public func apply(_ delta: SyncDeltaEvent) throws -> Bool {
        if delta.seq <= base.syncCursor { return false }
        if cache != nil {
            if OutboxMutation.sensitive(.object(delta.body)) {
                skipPreview = true
                invalidatePreview()
            } else if delta.op.hasSuffix(".delete") {
                invalidatePreview()
            }
        }
        guard !needsSnapshot, delta.seq - base.syncCursor == 1 else {
            needsSnapshot = true
            minimumSnapshotCursor = max(minimumSnapshotCursor, delta.seq)
            return false
        }
        try base.applyServer(delta.op, delta.body)
        base.syncCursor = delta.seq
        if let opId = delta.opId, pending.contains(where: { $0.id == opId }) {
            finish(opId: opId, receipt: delta.body)
        }
        try update()
        if delta.op != "chat.delta" { publishPreview() }
        return true
    }

    public func receive(_ delta: SyncDeltaEvent) async throws {
        try apply(delta)
        if needsSnapshot { try await rehydrate() }
    }

    public func receive(_ envelope: MobileEnvelope) async throws {
        if envelope.kind == .res {
            try reconcile(envelope)
            return
        }
        guard envelope.kind == .event else { return }
        if envelope.body["gap"]?.bool == true {
            needsSnapshot = true
            try await rehydrate()
        } else if let cursor = envelope.cursor {
            try await receive(.init(seq: cursor, op: envelope.op, body: envelope.body, opId: envelope.opId))
        }
    }

    public func reconnect(now: Date = Date()) async throws {
        try holdStale(now)
        guard let transport else { throw MobileTransportError.offline }
        try await transport.connect()
        try await synchronize()
        try await drain(now: now)
    }

    public func synchronize() async throws {
        let epoch = generation
        guard let transport else { throw MobileTransportError.offline }
        if needsSnapshot || !hasSnapshot {
            try await rehydrate()
        } else {
            while true {
                let before = cursor
                let page = try await transport.request(op: "sync.delta", body: ["since_seq": .int(before)]).body
                guard generation == epoch else { throw CancellationError() }
                if page["gap"]?.bool == true {
                    needsSnapshot = true
                    try await rehydrate()
                    break
                }
                guard let events = page["events"]?.array else { throw SyncError.invalidDelta }
                for event in events {
                    try apply(event.decode(SyncDeltaEvent.self))
                    if needsSnapshot { break }
                }
                if needsSnapshot || (page["sync_cursor"]?.int ?? cursor) > cursor {
                    needsSnapshot = true
                    try await rehydrate()
                    break
                }
                if page["has_more"]?.bool != true { break }
                guard cursor > before else { throw SyncError.invalidDelta }
            }
        }
        guard generation == epoch else { throw CancellationError() }
        _ = try await transport.request(op: "sync.ack", body: ["cursor": .int(cursor)])
    }

    public func rehydrate() async throws {
        if let refreshing { return try await refreshing.value }
        guard let transport else { throw MobileTransportError.offline }
        let task = Task {
            // Offset pages from different revisions may overlap or omit rows.
            // Retry a moving snapshot instead of publishing a mixed revision.
            for _ in 0..<3 {
                var offset = 0
                var accumulated: SyncSnapshot?
                var suppressCache = false
                while true {
                    let page = try await transport.request(op: "sync.snapshot", body: ["offset": .int(offset)]).body
                    try Task.checkCancellation()
                    if cache != nil && OutboxMutation.sensitive(.object(page)) {
                        suppressCache = true
                        skipPreview = true
                        invalidatePreview()
                    }
                    guard page["sync_cursor"]?.int != nil else { throw SyncError.inconsistentSnapshot }
                    let decoded = try JSONValue.object(page).decode(SyncSnapshot.self).publicView
                    if var first = accumulated {
                        guard first.syncCursor == decoded.syncCursor else { break }
                        first.todos += decoded.todos
                        first.chats += decoded.chats
                        first.memories += decoded.memories
                        first.workSessions += decoded.workSessions
                        accumulated = first
                    } else {
                        accumulated = decoded
                    }
                    guard let next = page["next_offset"]?.int else {
                        guard let complete = accumulated,
                            complete.syncCursor >= max(base.syncCursor, minimumSnapshotCursor)
                        else { break }
                        try install(complete, suppressCache: suppressCache)
                        return
                    }
                    guard next > offset else { throw SyncError.inconsistentSnapshot }
                    offset = next
                }
            }
            throw SyncError.inconsistentSnapshot
        }
        refreshing = task
        defer { refreshing = nil }
        try await task.value
    }

    private func holdStale(_ now: Date) throws {
        var changed = false
        for i in pending.indices
        where pending[i].highRisk && pending[i].status == .queued
            && now.timeIntervalSince(pending[i].queuedAt) > highRiskHoldSeconds
        {
            pending[i].status = .needsConfirmation
            pending[i].confirmed = false
            changed = true
        }
        if changed { try update() }
    }

    /// Failed sends stay at the head of the FIFO. Held drafts and conflicts never
    /// prevent unrelated low-risk operations from reaching the Mac.
    public func drain(now: Date = Date()) async throws {
        guard !isDraining else { return }
        guard let transport else { throw MobileTransportError.offline }
        guard !showingPreview else { throw SyncError.inconsistentSnapshot }
        let epoch = generation
        isDraining = true
        defer {
            isDraining = false
            inFlight = nil
        }
        try holdStale(now)
        while let index = nextIndex() {
            try Task.checkCancellation()
            pending[index].attempts += 1
            // A crash between dispatch and receipt leaves an uncertain operation.
            // Retry that exact ID before classifying its own delta as a conflict.
            if pending[index].attempts == 1 { try persist() }
            let item = pending[index]
            inFlight = item.id
            let request = item.envelope
            let receipt = try await transport.request(request)
            guard generation == epoch else { throw CancellationError() }
            guard receipt.kind == .res, receipt.id == request.id, receipt.op == item.op,
                receipt.opId == nil || receipt.opId == item.id
            else { throw SyncError.invalidReceipt }
            inFlight = nil
            try reconcile(receipt, opId: item.id)
        }
    }

    private func nextIndex() -> Int? {
        var blocked = Set<String>()
        for i in pending.indices {
            let item = pending[i]
            let keys = item.referencedIDs.map { item.entity + "/" + $0 }
            if item.status == .queued && blocked.isDisjoint(with: keys) { return i }
            blocked.formUnion(keys)
        }
        return nil
    }

    public func reconcile(_ receipt: MobileEnvelope, opId: String? = nil) throws {
        guard receipt.kind == .res, let id = opId ?? receipt.opId ?? receipt.body["op_id"]?.string else {
            throw SyncError.invalidReceipt
        }
        guard let index = pending.firstIndex(where: { $0.id == id }) else { return }
        let item = pending[index]
        let body = receipt.body
        if cache != nil && (item.isPrivate || OutboxMutation.sensitive(.object(body))) {
            invalidatePreview()
            skipPreview = true
        }
        guard receipt.op == item.op else { throw SyncError.invalidReceipt }
        if body["error"]?.string != nil || body["ok"]?.bool == false {
            throw MobileTransportError.rpc(body["error"]?.string ?? "failed")
        }
        if body["needs_confirm"]?.bool == true || body["status"] == "needs_confirm" {
            pending[index].status = .needsConfirmation
            pending[index].confirmed = false
        } else if body["conflict"]?.bool == true {
            guard let version = body["server_version"]?.object,
                let entityID = body["entity_id"]?.string ?? item.entityID,
                let fields = body["conflicting_fields"]?.array?.compactMap(\.string), !fields.isEmpty
            else {
                throw SyncError.invalidReceipt
            }
            if body["never_cache"]?.bool == true || OutboxMutation.sensitive(.object(version)) {
                pending[index].isPrivate = true
            }
            try base.applyServer(item.entity + ".update", version)
            markConflict(index, entityID, version, fields)
        } else {
            if let version = body[item.entity]?.object ?? body["server_version"]?.object {
                try base.applyServer(item.entity + ".update", version)
            } else if body["field_revs"] != nil && body["id"] != nil {
                try base.applyServer(item.entity + ".update", body)
            } else {
                try base.project(item, receipt: body)
            }
            finish(opId: id, receipt: body[item.entity]?.object ?? body["server_version"]?.object ?? body)
        }
        try update()
        if item.op.hasSuffix(".delete") { invalidatePreview() }
        publishPreview()
    }

    private func finish(opId: String, receipt: MobileBody) {
        guard let index = pending.firstIndex(where: { $0.id == opId }) else { return }
        let completed = pending.remove(at: index)
        conflicts.removeAll { $0.opId == opId }
        let old = completed.entityID ?? completed.opId
        let key = completed.entity + "_id"
        let assigned = receipt[key]?.string ?? receipt["id"]?.string ?? old
        for i in pending.indices where pending[i].entity == completed.entity && pending[i].referencedIDs.contains(old) {
            if pending[i].op == "memory.organize" {
                if old != assigned, let ids = pending[i].body["ids"]?.array {
                    pending[i].body["ids"] = .array(ids.map { $0.string == old ? .string(assigned) : $0 })
                }
                continue
            }
            if old != assigned { pending[i].body[key] = .string(assigned) }
            if let rev = receipt["rev"]?.int, pending[i].attempts == 0 {
                // Only advance past our own changes. A concurrent write to a
                // different queued field must still surface as a conflict.
                let fields = Set(pending[i].patch.keys)
                if completed.op.hasSuffix(".create") || fields.isSubset(of: Set(completed.patch.keys)) {
                    pending[i].baseRev = rev
                }
            }
        }
    }

    private func markConflict(_ index: Int, _ id: String, _ version: MobileBody, _ fields: [String]) {
        let item = pending[index]
        pending[index].status = .conflicted
        conflicts.removeAll { $0.opId == item.opId }
        conflicts.append(
            .init(
                id: item.opId, opId: item.opId, entity: item.entity, entityID: id,
                serverVersion: version, clientPatch: item.patch, conflictingFields: fields.sorted()))
    }

    private func update() throws {
        let privateIDs = Set(
            pending.compactMap { item in
                item.entity == "memory" && item.isPrivate ? item.entityID : nil
            })
        for i in pending.indices {
            let item = pending[i]
            guard let id = item.entityID else { continue }
            if item.entity == "memory"
                && (privateIDs.contains(id)
                    || (hasSnapshot && !base.memories.contains(where: { $0.id == id })
                        && !pending.contains(where: { $0.op == "memory.create" && $0.opId == id })))
            {
                pending[i].isPrivate = true
            }
            guard item.opId != inFlight, item.status != .needsConfirmation,
                item.attempts == 0 || item.status == .conflicted,
                ["todo.update", "todo.delete", "memory.update"].contains(item.op),
                let rev = item.baseRev, let version = try base.version(entity: item.entity, id: id),
                let revisions = version["field_revs"]?.object
            else { continue }
            let fields = revisions.compactMap { key, value -> String? in
                guard (value.int ?? 0) > rev else { return nil }
                if item.op == "todo.delete" { return key }
                guard let local = item.patch[key], local != (version[key] ?? .null) else { return nil }
                if key == "finished", local.bool == (version[key] != nil && version[key] != .null) { return nil }
                return key
            }
            if !fields.isEmpty { markConflict(i, id, version, fields) }
        }
        try rebuild()
        try persist()
    }

    private func rebuild() throws {
        var projected = base
        let held = pending.filter { $0.status == .needsConfirmation }
        for item in pending where item.status != .needsConfirmation && !held.contains(where: { item.depends(on: $0) }) {
            try projected.project(item)
        }
        snapshot = projected
    }

    private func persist() throws {
        guard let fileURL else { return }
        let safe = pending.filter { !$0.isPrivate && !OutboxMutation.sensitive(.object($0.body)) }
        let bytes = try JSONEncoder().encode(safe)
        try FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700])
        #if os(iOS)
            try bytes.write(to: fileURL, options: [.atomic, .completeFileProtection])
        #else
            try bytes.write(to: fileURL, options: .atomic)
        #endif
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
    }
}
