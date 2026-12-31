import XCTest
@testable import JarvisMobileCore

@MainActor
final class PreviewCacheTests: XCTestCase {
    private let identity = MobileIdentity()
    private let deviceID = UUID().uuidString
    private let host = MobileIdentity().ik

    private func paths() throws -> (URL, MobilePreviewCache) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return (root.appendingPathComponent("outbox.json"),
                MobilePreviewCache(url: root.appendingPathComponent("preview.bin"), deviceID: deviceID,
                                   macIK: host, identity: identity))
    }

    private var initial: SyncSnapshot {
        .init(syncCursor: 41,
              chats: [.init(id: "chat", title: "Recent", entries: [.init(user: true, text: "SENSITIVE", time: Date())],
                            configuration: ["provider": "SENSITIVE"], preview: "SENSITIVE", running: true)],
              todos: [.init(id: "todo", text: "Event", priority: true, insight: "SENSITIVE", rev: 2),
                      .init(text: "SENSITIVE", privateTaskID: "id")],
              memories: [.init(id: "person", title: "Name", body: "SENSITIVE", category: .people,
                               fields: ["role": "SENSITIVE"], contactKey: "SENSITIVE",
                               interactions: 4, photo: Data("SENSITIVE".utf8), rev: 3),
                         .init(title: "SENSITIVE", category: .knowledge, isPrivate: true),
                         .init(title: "SENSITIVE", category: .tasks, privateReminder: .init(text: "SENSITIVE")),
                         .init(title: "SENSITIVE", category: .projects, frozen: true)],
              workSessions: [.init(id: "work", agent: .codex, title: "Research", cwd: "SENSITIVE",
                                   gates: [.init(question: "SENSITIVE")], liveText: "SENSITIVE")],
              dreamDigest: .init(summary: "SENSITIVE"), dailyReview: .init(dailySummary: "SENSITIVE"),
              capabilities: ["SENSITIVE"])
    }

    func testProtectedColdStartAllowlist() async throws {
        let (url, cache) = try paths()
        let first = try SyncOutboxEngine(fileURL: url, preview: cache)
        XCTAssertFalse(first.showingPreview)
        try first.install(initial)
        await first.flushPreview()
        let bytes = try Data(contentsOf: cache.url)
        XCTAssertNil(bytes.range(of: Data("Research".utf8)))
        let mode = try FileManager.default.attributesOfItem(atPath: cache.url.path)[.posixPermissions] as? NSNumber
        XCTAssertEqual(mode?.intValue, 0o600)
        let restored = try SyncOutboxEngine(fileURL: url, preview: cache)
        XCTAssertTrue(restored.showingPreview)
        XCTAssertTrue(restored.needsSnapshot)
        XCTAssertEqual(restored.cursor, 0)
        let s = restored.snapshot
        XCTAssertEqual(s.memories.map(\.title), ["Name"])
        XCTAssertEqual(s.memories.first?.interactions, 4)
        XCTAssertNil(s.memories.first?.photo)
        XCTAssertEqual(s.todos.map(\.text), ["Event"])
        XCTAssertEqual(s.chats.map(\.title), ["Recent"])
        XCTAssertEqual(s.chats.first?.running, false)
        XCTAssertEqual(s.workSessions.map(\.title), ["Research"])
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(s), as: UTF8.self).contains("SENSITIVE"))
    }

    func testDifferentPairsAndKeyRotationsCannotReadCache() async throws {
        let (_, cache) = try paths()
        try cache.save(cache.encode(initial))
        XCTAssertNotNil(cache.load())
        XCTAssertNil(MobilePreviewCache(url: cache.url, deviceID: UUID().uuidString, macIK: host, identity: identity).load())
        XCTAssertNil(MobilePreviewCache(url: cache.url, deviceID: deviceID, macIK: MobileIdentity().ik, identity: identity).load())
        XCTAssertNil(MobilePreviewCache(url: cache.url, deviceID: deviceID, macIK: host, identity: .init()).load())
    }

    func testExpiredOrDamagedCacheCannotBlockOutbox() async throws {
        let (url, cache) = try paths()
        let engine = try SyncOutboxEngine(fileURL: url, preview: cache)
        let id = try engine.enqueue(op: "todo.create", body: ["text": "pending"])
        try cache.save(cache.encode(initial, now: Date().addingTimeInterval(-8 * 86400)))
        XCTAssertNil(cache.load())
        try cache.save(Data("broken".utf8))
        let restored = try SyncOutboxEngine(fileURL: url, preview: cache)
        XCTAssertFalse(restored.showingPreview)
        XCTAssertEqual(restored.pending.first?.id, id)
        XCTAssertEqual(restored.snapshot.todos.first?.text, "pending")
    }

    func testColdStartRestoresLocalEditsAndRehydratesBeforeAck() async throws {
        let (url, cache) = try paths()
        let first = try SyncOutboxEngine(fileURL: url, snapshot: initial, preview: cache)
        let pendingID = try first.enqueue(op: "todo.update", body: ["todo_id": "todo", "patch": ["text": "local"]], baseRev: 2)
        await first.flushPreview()
        XCTAssertEqual(cache.load()?.index.todos.first?.text, "Event")
        let link = LoopbackTransport { request in
            if request.op == "sync.snapshot" {
                return request.response(body: ["sync_cursor": 43,
                    "todos": [["id": "todo", "text": "Event", "priority": false, "rev": 3, "field_revs": ["priority": 3]]]])
            }
            return request.response(body: request.body)
        }
        try await link.connect()
        let engine = try SyncOutboxEngine(fileURL: url, transport: link, preview: cache)
        XCTAssertEqual(engine.snapshot.todos.first?.text, "local")
        try await engine.synchronize()
        let calls = await link.requests
        XCTAssertEqual(calls.map(\.op), ["sync.snapshot", "sync.ack"])
        XCTAssertEqual(calls.last?.body["cursor"]?.int, 43)
        XCTAssertFalse(engine.showingPreview)
        XCTAssertEqual(engine.pending.first?.id, pendingID)
        XCTAssertEqual(engine.snapshot.todos.first?.text, "local")
        XCTAssertEqual(engine.snapshot.todos.first?.priority, false)
        XCTAssertTrue(engine.snapshot.memories.isEmpty)
    }

    func testDeleteEvictsCachedRowImmediately() async throws {
        let (url, cache) = try paths()
        let engine = try SyncOutboxEngine(fileURL: url, snapshot: initial, preview: cache)
        await engine.flushPreview()
        try engine.apply(.init(seq: 42, op: "memory.delete", body: ["id": "person"]))
        XCTAssertNil(cache.load())
        await engine.flushPreview()
        XCTAssertEqual(cache.load()?.index.memories.count, 0)
    }

    func testNeverCacheResponseSuppressesFurtherWrites() async throws {
        let (url, cache) = try paths()
        let engine = try SyncOutboxEngine(fileURL: url, snapshot: initial, preview: cache)
        await engine.flushPreview()
        try engine.apply(.init(seq: 42, op: "memory.update", body: ["id": "person", "never_cache": true]))
        await engine.flushPreview()
        XCTAssertNil(cache.load())
        try engine.install(.init(syncCursor: 45))
        await engine.flushPreview()
        XCTAssertNotNil(cache.load())
    }

    func testRevokedPairCannotRecreateItsFiles() async throws {
        let (url, cache) = try paths()
        let engine = try SyncOutboxEngine(fileURL: url, preview: cache)
        try engine.install(initial)
        engine.detach()
        try FileManager.default.removeItem(at: url)
        cache.remove()
        try engine.apply(.init(seq: 42, op: "todo.update", body: ["id": "todo", "text": "late"]))
        await engine.flushPreview()
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: cache.url.path))
    }

    func testSyncRepairsDroppedLastEventAndCachesResult() async throws {
        let (url, cache) = try paths()
        let link = LoopbackTransport { request in
            if request.op == "sync.delta" {
                return request.response(body: ["sync_cursor": 42, "events": [
                    ["seq": 42, "op": "todo.update", "body": ["id": "todo", "text": "recovered", "rev": 7]]
                ]])
            }
            return request.response(body: request.body)
        }
        try await link.connect()
        let engine = try SyncOutboxEngine(fileURL: url, snapshot: initial, transport: link, preview: cache)
        try await engine.synchronize()
        XCTAssertEqual(engine.cursor, 42)
        XCTAssertEqual(engine.snapshot.todos.first?.text, "recovered")
        await engine.flushPreview()
        XCTAssertEqual(cache.load()?.index.todos.first?.text, "recovered")
    }

    func testCacheIsBoundedEvenWithLargeAccounts() async throws {
        let (_, cache) = try paths()
        let values = (0..<1200).map { _ in MobileMemory(title: String(repeating: "a", count: 500), category: .knowledge) }
        let bytes = try cache.encode(.init(memories: values))
        try cache.save(bytes)
        XCTAssertLessThanOrEqual(bytes.count, 2 * 1024 * 1024)
        XCTAssertEqual(cache.load()?.index.memories.count, 512)
    }
}
