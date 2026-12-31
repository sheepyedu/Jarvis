import XCTest

@testable import JarvisMobileCore

@MainActor
final class SyncTests: XCTestCase {
    private var now: Date { Fixture.now }
    private var todo: MobileTodo {
        .init(id: "a", text: "old", created: now, rev: 5, fieldRevs: ["text": 3, "priority": 5])
    }
    private var memory: MobileMemory {
        .init(
            id: "m", title: "project", body: "public", category: .projects, updated: now, rev: 4,
            fieldRevs: ["title": 3, "body": 4])
    }
    private var initial: SyncSnapshot { .init(syncCursor: 10, todos: [todo], memories: [memory]) }
    private func store(_ transport: LoopbackTransport? = nil) -> SyncOutboxEngine {
        .init(snapshot: initial, transport: transport)
    }
    private func file() -> URL {
        let dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent(".build/outbox-tests/" + UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir.appendingPathComponent("outbox.json")
    }
    private func patch(_ engine: SyncOutboxEngine, _ fields: MobileBody = ["text": "phone"]) throws {
        try engine.enqueue(op: "todo.update", body: ["todo_id": "a", "patch": .object(fields)], now: now)
    }
    private func change(text: String? = nil, priority: Bool? = nil, seq: Int = 11) throws -> SyncDeltaEvent {
        var row = todo
        row.rev = 6
        if let text {
            row.text = text
            row.fieldRevs["text"] = 6
        }
        if let priority {
            row.priority = priority
            row.fieldRevs["priority"] = 6
        }
        return try .init(seq: seq, op: "todo.update", body: MobileJSON.body(row))
    }
    private func conflict() throws -> SyncOutboxEngine {
        let engine = store()
        try patch(engine)
        try engine.apply(change(text: "Mac"))
        return engine
    }

    func testHeldChatBlocksOnlyItsDependentsAcrossRelaunch() async throws {
        let url = file()
        let link = LoopbackTransport { request in
            request.response(body: request.op == "chat.send" ? ["chat_id": "assigned"] : ["ok": true])
        }
        try await link.connect()
        let engine = try SyncOutboxEngine(fileURL: url, snapshot: initial, transport: link)
        let id = try engine.enqueue(op: "chat.send", body: ["new_chat": true, "text": "one"], highRisk: true, now: now)
        try engine.enqueue(op: "chat.steer", body: ["chat_id": .string(id), "text": "two"], now: now.addingTimeInterval(290))
        try engine.enqueue(op: "todo.create", body: ["text": "independent"], now: now)
        try await engine.drain(now: now.addingTimeInterval(301))
        let sent = await link.requests.map(\.op)
        XCTAssertEqual(sent, ["todo.create"])
        XCTAssertTrue(engine.snapshot.chats.isEmpty)
        let restored = try SyncOutboxEngine(fileURL: url, snapshot: initial, transport: link)
        try await restored.drain(now: now.addingTimeInterval(302))
        XCTAssertEqual(restored.pending.map(\.status), [.needsConfirmation, .queued])
        try restored.confirm(id: id, now: now.addingTimeInterval(303))
        try await restored.drain(now: now.addingTimeInterval(304))
        let requests = await link.requests
        XCTAssertEqual(requests.map(\.op), ["todo.create", "chat.send", "chat.steer"])
        XCTAssertEqual(requests.last?.body["chat_id"], "assigned")
        XCTAssertTrue(restored.pending.isEmpty)
    }

    func testDiscardCreateRequiresExplicitDependentConsent() throws {
        let engine = store()
        let id = try engine.enqueue(op: "chat.send", body: ["new_chat": true, "text": "one"])
        try engine.enqueue(op: "chat.stop", body: ["chat_id": .string(id)])
        try engine.enqueue(op: "chat.stop", body: ["chat_id": "existing"])
        XCTAssertEqual(engine.dependentCount(id: id), 1)
        XCTAssertThrowsError(try engine.discard(id: id))
        XCTAssertEqual(engine.pending.count, 3)
        try engine.discard(id: id, includingDependents: true)
        XCTAssertEqual(engine.pending.map { $0.body["chat_id"] }, ["existing"])
        XCTAssertTrue(engine.snapshot.chats.isEmpty)
    }

    func testOfflineMemoryPinUsesPermanentID() async throws {
        let link = LoopbackTransport { req in
            req.response(body: req.op == "memory.create" ? ["memory_id": "assigned"] : ["ok": true])
        }
        try await link.connect()
        let engine = store(link)
        let id = try engine.enqueue(op: "memory.create", body: ["title": "new"])
        try engine.enqueue(op: "memory.organize", body: ["ids": [.string(id)], "action": "pin"])
        try await engine.drain()
        let requests = await link.requests
        XCTAssertEqual(requests.last?.body["ids"], ["assigned"])
        XCTAssertTrue(engine.snapshot.memories.first { $0.id == "assigned" }?.pinned == true)
    }

    func testOptimisticOfflineUpdate() throws {
        let engine = store()
        try patch(engine)
        XCTAssertEqual(engine.snapshot.todos.first?.text, "phone")
        XCTAssertEqual(engine.pending.first?.baseRev, 5)
        XCTAssertEqual(engine.cursor, 10)
    }
    func testOptimisticToggle() throws {
        let engine = store()
        try patch(engine, ["finished": true])
        XCTAssertEqual(engine.snapshot.todos.first?.finished, now)
        try patch(engine, ["finished": false])
        XCTAssertNil(engine.snapshot.todos.first?.finished)
    }
    func testOptimisticCreateThenDiscard() throws {
        let engine = store()
        let id = try engine.enqueue(op: "todo.create", body: ["text": "offline"])
        XCTAssertEqual(engine.snapshot.todos.first?.id, id)
        try engine.discard(id: id)
        XCTAssertEqual(engine.snapshot, initial)
    }
    func testInvalidCreateDoesNotPoisonQueue() throws {
        let engine = store()
        XCTAssertThrowsError(try engine.enqueue(op: "todo.create", body: [:]))
        XCTAssertTrue(engine.pending.isEmpty)
    }
    func testInvalidOperationID() {
        let engine = store()
        XCTAssertThrowsError(try engine.enqueue(op: "todo.delete", body: ["todo_id": "a"], opId: "not-a-uuid"))
    }
    func testDuplicateLocalEnqueue() throws {
        let engine = store()
        for _ in 0..<10 { try engine.enqueue(op: "todo.create", body: ["text": "once"], opId: Fixture.id) }
        XCTAssertEqual(engine.pending.count, 1)
        XCTAssertThrowsError(try engine.enqueue(op: "todo.create", body: ["text": "different"], opId: Fixture.id))
    }
    func testOptimisticChatSend() throws {
        let engine = store()
        try engine.enqueue(op: "chat.send", body: ["new_chat": true, "text": "hello"])
        XCTAssertEqual(engine.snapshot.chats.first?.entries.first?.text, "hello")
        XCTAssertTrue(engine.snapshot.chats.first?.running == true)
    }
    func testSameOpIDOnTenLostReplies() async throws {
        let link = LoopbackTransport { $0.response(body: ["todo_id": "created", "rev": 1]) }
        try await link.connect()
        await link.dropNextReplies(10)
        let engine = store(link)
        let op = try engine.enqueue(op: "todo.create", body: ["text": "one"])
        for count in 1...10 {
            do {
                try await engine.drain()
                XCTFail("Lost reply must leave the queue intact")
            } catch { XCTAssertEqual(error as? MobileTransportError, .timeout) }
            XCTAssertEqual(engine.pending.first?.attempts, count)
        }
        try await engine.drain()
        let requests = await link.requests
        let executions = await link.executions
        XCTAssertEqual(requests.count, 11)
        XCTAssertEqual(Set(requests.compactMap(\.opId)), [op])
        XCTAssertEqual(Set(requests.map(\.id)).count, 11)
        XCTAssertEqual(executions.count, 1)
        XCTAssertTrue(engine.pending.isEmpty)
        XCTAssertEqual(engine.snapshot.todos.filter { $0.id == "created" }.count, 1)
    }
    func testOfflineDoesNotRemoveHead() async throws {
        let engine = store(LoopbackTransport())
        try patch(engine)
        do {
            try await engine.drain()
            XCTFail()
        } catch { XCTAssertEqual(error as? MobileTransportError, .offline) }
        XCTAssertEqual(engine.pending.count, 1)
    }
    func testDiskReloadPreservesIdentityAndOptimism() throws {
        let url = file()
        let first = try SyncOutboxEngine(fileURL: url, snapshot: initial)
        try patch(first)
        let loaded = try SyncOutboxEngine(fileURL: url, snapshot: initial)
        XCTAssertEqual(loaded.pending, first.pending)
        XCTAssertEqual(loaded.snapshot, first.snapshot)
    }
    func testPrivateCreateNeverOnDisk() throws {
        let url = file()
        let engine = try SyncOutboxEngine(fileURL: url, snapshot: initial)
        try engine.enqueue(op: "memory.create", body: ["title": "vault", "is_private": true, "body": "CANARY"])
        try engine.enqueue(op: "memory.create", body: ["title": "nonsecret", "body": "visible", "is_private": false])
        let raw = try String(contentsOf: url, encoding: .utf8)
        XCTAssertFalse(raw.contains("CANARY"))
        XCTAssertFalse(raw.contains("vault"))
        XCTAssertTrue(raw.contains("visible"))
        XCTAssertEqual(engine.pending.count, 2)
        XCTAssertEqual(try SyncOutboxEngine(fileURL: url).pending.count, 1)
    }
    func testPrivateUpdateWithoutVisibleRecord() throws {
        let url = file()
        let engine = try SyncOutboxEngine(fileURL: url, snapshot: initial)
        try engine.enqueue(
            op: "memory.update", body: ["memory_id": "unknown", "patch": ["body": "HIDDEN"]], baseRev: 4)
        XCTAssertFalse(try String(contentsOf: url, encoding: .utf8).contains("HIDDEN"))
    }
    func testExplicitFlagCoversAttachments() throws {
        let url = file()
        let engine = try SyncOutboxEngine(fileURL: url)
        try engine.enqueue(op: "chat.send", body: ["text": "SECRET"], isPrivate: true)
        try engine.enqueue(op: "chat.send", body: ["attachments": [["never_cache": true, "body": "SECRET"]]])
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "[]")
    }
    func testPrivateTransitionScrubsPrecedingWrites() throws {
        let url = file()
        let engine = try SyncOutboxEngine(fileURL: url, snapshot: initial)
        try engine.enqueue(op: "memory.update", body: ["memory_id": "m", "patch": ["body": "FIRST"]])
        XCTAssertTrue(try String(contentsOf: url, encoding: .utf8).contains("FIRST"))
        try engine.enqueue(
            op: "memory.update", body: ["memory_id": "m", "patch": ["body": "SECRET", "is_private": true]])
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "[]")
        XCTAssertTrue(engine.snapshot.memories.isEmpty)
    }
    func testRemoteHideScrubsQueuedRecord() throws {
        let url = file()
        let engine = try SyncOutboxEngine(fileURL: url, snapshot: initial)
        try engine.enqueue(op: "memory.update", body: ["memory_id": "m", "body": "draft"])
        try engine.apply(.init(seq: 11, op: "memory.delete", body: ["memory_id": "m"]))
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "[]")
        XCTAssertEqual(engine.pending.count, 1)
    }
    func testPrivateSnapshotExcluded() throws {
        var state = initial
        state.memories[0].isPrivate = true
        let engine = SyncOutboxEngine(snapshot: state)
        XCTAssertTrue(engine.snapshot.memories.isEmpty)
        try engine.install(state)
        XCTAssertTrue(engine.snapshot.memories.isEmpty)
    }
    func testAttachmentNeverCacheFlagCannotBeOverridden() throws {
        let url = file()
        let engine = try SyncOutboxEngine(fileURL: url)
        try engine.enqueue(
            op: "memory.create", body: ["title": "vault", "metadata": ["isPrivate": true]], isPrivate: false)
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "[]")
    }
    func testHighRiskBoundary() async throws {
        let link = LoopbackTransport()
        try await link.connect()
        let engine = store(link)
        try engine.enqueue(op: "work.launch", body: ["prompt": "run"], now: now)
        try await engine.drain(now: now.addingTimeInterval(300))
        XCTAssertTrue(engine.pending.isEmpty)
    }
    func testHighRiskReconnectHoldsAndDrainsUnrelatedFIFO() async throws {
        let link = LoopbackTransport { request in
            if request.op == "sync.delta" {
                return request.response(body: ["gap": false, "events": [], "sync_cursor": 10])
            }
            return request.response(body: ["ok": true])
        }
        let engine = store(link)
        try engine.enqueue(op: "work.launch", body: [:], now: now)
        try engine.enqueue(op: "chat.send", body: ["scope": "fullAccess", "text": "move"], now: now)
        try engine.enqueue(op: "dream.action", body: ["decision": "snooze"], now: now)
        try patch(engine)
        try await engine.reconnect(now: now.addingTimeInterval(301))
        let methods = await link.requests.map(\.op)
        XCTAssertEqual(methods, ["sync.delta", "sync.ack", "dream.action", "todo.update"])
        XCTAssertEqual(engine.pending.map(\.status), [.needsConfirmation, .needsConfirmation])
    }
    func testConfirmKeepsIDAndSetsConfirmed() async throws {
        let link = LoopbackTransport()
        try await link.connect()
        let engine = store(link)
        let op = try engine.enqueue(op: "work.launch", body: [:], now: now)
        let later = now.addingTimeInterval(800)
        try await engine.drain(now: later)
        try engine.confirm(id: op, now: later)
        try await engine.drain(now: later)
        let actual = await link.requests.first
        XCTAssertEqual(actual?.opId, op)
        XCTAssertEqual(actual?.body["confirmed"], true)
    }
    func testServerHoldDoesNotLoop() async throws {
        let link = LoopbackTransport { $0.response(body: ["needs_confirm": true]) }
        try await link.connect()
        let engine = store(link)
        try engine.enqueue(op: "chat.send", body: ["text": "hi"])
        try await engine.drain()
        XCTAssertEqual(engine.pending.first?.status, .needsConfirmation)
    }
    func testDifferentFieldAutoMerge() throws {
        let engine = store()
        try patch(engine)
        try engine.apply(change(priority: true))
        XCTAssertEqual(engine.snapshot.todos.first?.text, "phone")
        XCTAssertEqual(engine.snapshot.todos.first?.priority, true)
        XCTAssertEqual(engine.snapshot.todos.first?.rev, 6)
        XCTAssertTrue(engine.conflicts.isEmpty)
    }
    func testSameFieldConflict() throws {
        let engine = try conflict()
        XCTAssertEqual(engine.conflicts.first?.conflictingFields, ["text"])
        XCTAssertEqual(engine.conflicts.first?.clientPatch["text"], "phone")
        XCTAssertEqual(engine.conflicts.first?.serverVersion["text"], "Mac")
        XCTAssertEqual(engine.pending.first?.status, .conflicted)
    }
    func testConflictUseMac() throws {
        let engine = try conflict()
        try engine.resolveConflict(id: XCTUnwrap(engine.conflicts.first?.id), choice: .useMac)
        XCTAssertEqual(engine.snapshot.todos.first?.text, "Mac")
        XCTAssertTrue(engine.pending.isEmpty)
        XCTAssertTrue(engine.conflicts.isEmpty)
    }
    func testConflictKeepMobile() throws {
        let engine = try conflict()
        let id = try XCTUnwrap(engine.conflicts.first?.id)
        try engine.resolveConflict(id: id, choice: .keepMobile)
        XCTAssertEqual(engine.snapshot.todos.first?.text, "phone")
        XCTAssertEqual(engine.pending.first?.baseRev, 6)
        XCTAssertNotEqual(engine.pending.first?.opId, id)
        XCTAssertTrue(engine.conflicts.isEmpty)
    }
    func testUseMacPreservesOtherLocalFields() throws {
        let engine = store()
        try patch(engine, ["text": "phone", "priority": true])
        try engine.apply(change(text: "Mac"))
        try engine.resolveConflict(id: XCTUnwrap(engine.conflicts.first?.id), choice: .useMac)
        XCTAssertEqual(engine.snapshot.todos.first?.text, "Mac")
        XCTAssertEqual(engine.snapshot.todos.first?.priority, true)
        XCTAssertEqual(engine.pending.first?.patch, ["priority": true])
    }
    func testMemoryConflict() throws {
        let engine = store()
        try engine.enqueue(op: "memory.update", body: ["memory_id": "m", "body": "mobile"])
        var mac = memory
        mac.body = "Mac"
        mac.rev = 5
        mac.fieldRevs["body"] = 5
        try engine.apply(.init(seq: 11, op: "memory.update", body: MobileJSON.body(mac)))
        XCTAssertEqual(engine.conflicts.first?.conflictingFields, ["body"])
        try engine.resolveConflict(id: XCTUnwrap(engine.conflicts.first?.id), choice: .useMac)
        XCTAssertEqual(engine.snapshot.memories.first?.body, "Mac")
    }
    func testServerConflictReceipt() async throws {
        let version = try change(text: "Mac").body
        let link = LoopbackTransport {
            $0.response(body: [
                "conflict": true, "entity": "todo", "entity_id": "a",
                "server_version": .object(version), "client_patch": ["text": "phone"], "conflicting_fields": ["text"],
            ])
        }
        try await link.connect()
        let engine = store(link)
        try patch(engine)
        try await engine.drain()
        XCTAssertEqual(engine.conflicts.count, 1)
        XCTAssertEqual(engine.conflicts.first?.entityID, "a")
    }
    func testOwnDeltaDoesNotConflict() throws {
        let engine = store()
        try patch(engine)
        try engine.apply(change(text: "phone"))
        XCTAssertTrue(engine.conflicts.isEmpty)
    }
    func testDuplicateDeltaIgnored() throws {
        let engine = store()
        XCTAssertTrue(try engine.apply(change(text: "first")))
        XCTAssertFalse(try engine.apply(change(text: "stale")))
        XCTAssertEqual(engine.snapshot.todos.first?.text, "first")
    }
    func testReceiptCannotSkipCursor() throws {
        let engine = store()
        try patch(engine)
        try engine.reconcile(
            .init(
                kind: .res, op: "todo.update", opId: engine.pending.first?.id,
                cursor: 99, body: ["id": "a", "rev": 7]))
        XCTAssertEqual(engine.cursor, 10)
        XCTAssertEqual(engine.snapshot.todos.first?.rev, 7)
        XCTAssertTrue(engine.pending.isEmpty)
    }
    func testAssignedIDRewritesQueuedEdits() async throws {
        let link = LoopbackTransport {
            $0.response(body: ["todo_id": "permanent", "rev": .int($0.op == "todo.create" ? 1 : 2)])
        }
        try await link.connect()
        let engine = store(link)
        let id = try engine.enqueue(op: "todo.create", body: ["text": "first"])
        try engine.enqueue(op: "todo.update", body: ["todo_id": .string(id), "text": "edit"])
        try await engine.drain()
        let sent = await link.requests
        XCTAssertEqual(sent.last?.body["todo_id"], "permanent")
        XCTAssertEqual(sent.last?.baseRev, 1)
        XCTAssertEqual(engine.snapshot.todos.first?.text, "edit")
        XCTAssertEqual(engine.snapshot.todos.first?.rev, 2)
    }
    func testGapTriggersSnapshotAndReappliesOutbox() async throws {
        let row = try change(priority: true).body
        let link = LoopbackTransport { $0.response(body: ["sync_cursor": 17, "todos": [.object(row)]]) }
        try await link.connect()
        let engine = store(link)
        try patch(engine)
        let id = engine.pending.first?.opId
        try await engine.receive(change(seq: 15))
        let methods = await link.requests.map(\.op)
        XCTAssertEqual(methods, ["sync.snapshot"])
        XCTAssertFalse(engine.needsSnapshot)
        XCTAssertEqual(engine.cursor, 17)
        XCTAssertEqual(engine.pending.first?.opId, id)
        XCTAssertEqual(engine.snapshot.todos.first?.priority, true)
        XCTAssertEqual(engine.snapshot.todos.first?.text, "phone")
    }
    func testCompactionAndPagedSnapshot() async throws {
        let link = LoopbackTransport { request in
            switch request.op {
            case "sync.delta": return request.response(body: ["gap": true])
            case "sync.snapshot" where request.body["offset"] == 0:
                return request.response(body: [
                    "sync_cursor": 25, "next_offset": 1, "todos": [["id": "a", "text": "a"]],
                ])
            case "sync.snapshot":
                return request.response(body: ["sync_cursor": 25, "todos": [["id": "b", "text": "b"]]])
            default: return request.response(body: request.body)
            }
        }
        try await link.connect()
        let engine = store(link)
        try await engine.synchronize()
        XCTAssertEqual(engine.snapshot.todos.map(\.id), ["a", "b"])
        let ack = await link.requests.last
        XCTAssertEqual(ack?.body["cursor"], 25)
    }
    func testBadOffsetRejectedWithoutPartialInstall() async throws {
        let link = LoopbackTransport { $0.response(body: ["sync_cursor": 11, "next_offset": 0]) }
        try await link.connect()
        let engine = store(link)
        do {
            try await engine.rehydrate()
            XCTFail()
        } catch { XCTAssertEqual(error as? SyncError, .inconsistentSnapshot) }
        XCTAssertEqual(engine.snapshot, initial)
    }
    func testLegacyCategoryIsReadOnlyForSync() throws {
        let engine = store()
        let old: MobileBody = ["id": "m", "title": "散步", "category": "life", "fields": ["1": "每晚"], "rev": 5]
        try engine.apply(.init(seq: 11, op: "memory.update", body: old))
        let note = try XCTUnwrap(engine.snapshot.memories.first)
        XCTAssertEqual(note.category, .knowledge)
        XCTAssertEqual(note.body, "频率：每晚")
        XCTAssertTrue(note.fields.isEmpty)
        XCTAssertThrowsError(try engine.enqueue(op: "memory.create", body: ["title": "散步", "category": "life"]))
        XCTAssertThrowsError(try engine.enqueue(op: "memory.create", body: ["category": "life", "patch": ["title": "散步"]]))
        XCTAssertThrowsError(try engine.enqueue(op: "memory.update", body: ["memory_id": "m", "patch": ["category": "life"]]))
        XCTAssertTrue(engine.pending.isEmpty)
        XCTAssertEqual(engine.snapshot.memories.first, note)

        // An intent saved by an earlier build must still render safely and keep its original operation payload.
        let pending = OutboxMutation(
            opId: UUID().uuidString, op: "memory.create",
            body: ["title": "散步", "category": "life", "fields": ["1": "每晚"]],
            baseRev: nil, queuedAt: now, highRisk: false, isPrivate: false)
        let url = file()
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode([pending]).write(to: url)
        let restored = try SyncOutboxEngine(fileURL: url, snapshot: initial)
        XCTAssertEqual(restored.pending, [pending])
        let restoredNote = try XCTUnwrap(restored.snapshot.memories.first { $0.id == pending.id })
        XCTAssertEqual(restoredNote.category, .knowledge)
        XCTAssertEqual(restoredNote.body, "频率：每晚")
        XCTAssertTrue(restoredNote.fields.isEmpty)
    }
    func testRetiredTaskDomainIsReadOnlyForQueuedOperations() throws {
        let engine = store()
        XCTAssertThrowsError(try engine.enqueue(op: "todo.create", body: ["text": "T", "task_domain": "work"]))
        XCTAssertThrowsError(try patch(engine, ["task_domain": "life"]))
        XCTAssertThrowsError(try engine.enqueue(op: "memory.create", body: ["title": "T", "category": "tasks", "task_domain": "life"]))
        XCTAssertThrowsError(try engine.enqueue(op: "memory.update", body: ["memory_id": "m", "patch": ["task_domain": "work"]]))
        XCTAssertTrue(engine.pending.isEmpty)

        let old = [
            OutboxMutation(opId: UUID().uuidString, op: "memory.create",
                body: ["title": "T", "category": "tasks", "task_domain": "life", "memory_domain": "work"],
                baseRev: nil, queuedAt: now, highRisk: false, isPrivate: false),
            OutboxMutation(opId: UUID().uuidString, op: "todo.update",
                body: ["todo_id": "a", "patch": ["text": "Renamed", "task_domain": "work"]],
                baseRev: 5, queuedAt: now, highRisk: false, isPrivate: false),
        ]
        let url = file()
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(old).write(to: url)
        let restored = try SyncOutboxEngine(fileURL: url, snapshot: initial)
        XCTAssertEqual(restored.pending, old)
        let task = try XCTUnwrap(restored.snapshot.memories.first { $0.id == old[0].id })
        XCTAssertEqual(task.category, .tasks)
        XCTAssertEqual(task.memoryDomain, "mixed")
        XCTAssertEqual(restored.snapshot.todos.first?.text, "Renamed")
    }
    func testPeopleGroupFollowsOfflineEditsAcrossLaunch() throws {
        let url = file()
        let engine = try SyncOutboxEngine(fileURL: url, snapshot: initial)
        let id = try engine.enqueue(op: "memory.create", body: ["category": "people", "title": "A", "people_group": "family"])
        XCTAssertEqual(engine.snapshot.memories.first { $0.id == id }?.circle, .family)
        try engine.enqueue(op: "memory.update", body: ["memory_id": .string(id), "patch": ["people_group": "friends"]])
        XCTAssertEqual(engine.snapshot.memories.first { $0.id == id }?.circle, .friends)
        let restored = try SyncOutboxEngine(fileURL: url, snapshot: initial)
        XCTAssertEqual(restored.snapshot.memories.first { $0.id == id }?.circle, .friends)
        XCTAssertEqual(restored.pending.count, 2)
    }
    func testDeltaDelete() throws {
        let engine = store()
        try engine.apply(.init(seq: 11, op: "todo.delete", body: ["todo_id": "a"]))
        XCTAssertTrue(engine.snapshot.todos.isEmpty)
    }
    func testUncertainCommitAfterRelaunchReusesID() async throws {
        let url = file()
        let link = LoopbackTransport { $0.response(body: ["todo_id": "a", "rev": 6]) }
        try await link.connect()
        await link.dropNextReplies(1)
        let first = try SyncOutboxEngine(fileURL: url, snapshot: initial, transport: link)
        try patch(first, ["text": "  phone  "])
        do {
            try await first.drain()
            XCTFail()
        } catch { XCTAssertEqual(error as? MobileTransportError, .timeout) }
        let next = try SyncOutboxEngine(fileURL: url, snapshot: initial, transport: link)
        try next.apply(change(text: "phone"))
        try await next.drain()
        let calls = await link.executions
        XCTAssertEqual(calls.count, 1)
        XCTAssertEqual(next.snapshot.todos.first?.text, "phone")
        XCTAssertTrue(next.pending.isEmpty)
    }
    func testPrivateCreateFlagReachesHost() async throws {
        let link = LoopbackTransport { $0.response(body: ["id": "private-id", "rev": 1, "never_cache": true]) }
        try await link.connect()
        let engine = store(link)
        try engine.enqueue(op: "memory.create", body: ["title": "vault", "body": "secret"], isPrivate: true)
        XCTAssertEqual(engine.snapshot.memories, initial.memories)
        try await engine.drain()
        let sent = await link.requests.first
        XCTAssertEqual(sent?.body["is_private"], true)
        XCTAssertEqual(engine.snapshot.memories, initial.memories)
    }
    func testSnapshotOlderThanObservedGapCannotReplaceState() async throws {
        let link = LoopbackTransport { $0.response(body: ["sync_cursor": 11]) }
        try await link.connect()
        let engine = store(link)
        try patch(engine)
        do {
            try await engine.receive(change(seq: 19))
            XCTFail()
        } catch { XCTAssertEqual(error as? SyncError, .inconsistentSnapshot) }
        XCTAssertTrue(engine.needsSnapshot)
        XCTAssertEqual(engine.cursor, 10)
        XCTAssertEqual(engine.snapshot.todos.first?.text, "phone")
    }
    func testFailedReceiptRemainsPending() async throws {
        let link = LoopbackTransport { $0.response(body: ["ok": false, "error": "busy"]) }
        try await link.connect()
        let engine = store(link)
        try patch(engine)
        do {
            try await engine.drain()
            XCTFail()
        } catch { XCTAssertEqual(error as? MobileTransportError, .rpc("busy")) }
        XCTAssertEqual(engine.pending.count, 1)
    }
}
