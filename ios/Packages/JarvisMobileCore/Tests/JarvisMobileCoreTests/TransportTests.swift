import XCTest

@testable import JarvisMobileCore

final class RecoveryTests: XCTestCase {
    func testExactBackoffLadder() {
        var ladder = ReconnectLadder()
        XCTAssertEqual(
            (0...10).map { ladder.nextDelay(now: Double($0), jitter: 0) },
            [1, 2, 5, 5, 10, 10, 10, 30, 30, 30, 30])
    }
    func testJitterBounds() {
        var ladder = ReconnectLadder()
        XCTAssertEqual(ladder.nextDelay(now: 0, jitter: -1), 1)
        XCTAssertEqual(ladder.nextDelay(now: 1, jitter: 0.5), 2.2, accuracy: 0.00001)
        XCTAssertEqual(ladder.nextDelay(now: 2, jitter: 2), 6)
    }
    func testShortConnectionDoesNotReset() {
        var ladder = ReconnectLadder()
        _ = ladder.nextDelay(now: 0, jitter: 0)
        ladder.connected(at: 100)
        XCTAssertEqual(ladder.nextDelay(now: 159.999, jitter: 0), 2)
    }
    func testSteadyConnectionResets() {
        var ladder = ReconnectLadder()
        _ = ladder.nextDelay(now: 0)
        ladder.connected(at: 3)
        XCTAssertEqual(ladder.nextDelay(now: 63, jitter: 0), 1)
    }
    func testBriefBlipHidden() {
        var reveal = CalmStatusReveal()
        XCTAssertFalse(reveal.update(healthy: false, now: 5))
        XCTAssertFalse(reveal.update(healthy: false, now: 6.999))
        XCTAssertFalse(reveal.update(healthy: true, now: 7))
    }
    func testRevealAfterTwoSeconds() {
        var reveal = CalmStatusReveal()
        _ = reveal.update(healthy: false, now: 100)
        XCTAssertTrue(reveal.update(healthy: false, now: 102))
    }
    func testMinimumVisibleTwoSeconds() {
        var reveal = CalmStatusReveal()
        _ = reveal.update(healthy: false, now: 0)
        _ = reveal.update(healthy: false, now: 2)
        _ = reveal.update(healthy: true, now: 2.1)
        XCTAssertTrue(reveal.update(healthy: true, now: 3.99))
        XCTAssertFalse(reveal.update(healthy: true, now: 4))
    }
    func testHealthyHoldRequiresContinuousSecond() {
        var reveal = CalmStatusReveal()
        _ = reveal.update(healthy: false, now: 0)
        _ = reveal.update(healthy: false, now: 2)
        _ = reveal.update(healthy: true, now: 10)
        _ = reveal.update(healthy: false, now: 10.9)
        _ = reveal.update(healthy: true, now: 11)
        XCTAssertTrue(reveal.update(healthy: true, now: 11.99))
        XCTAssertFalse(reveal.update(healthy: true, now: 12))
    }
    func testRepeatedShortBlipsDoNotAccumulate() {
        var reveal = CalmStatusReveal()
        for i in 0...50 {
            XCTAssertFalse(reveal.update(healthy: false, now: Double(i) * 2))
            XCTAssertFalse(reveal.update(healthy: true, now: Double(i) * 2 + 1))
        }
    }
}

@MainActor
final class TransportTests: XCTestCase {
    func testRelayRouteContainsOnlyPublicFields() throws {
        let uri = try Fixture.uri()
        let url = try RelayTransportClient.relayURL(base: XCTUnwrap(uri.relay), routingID: uri.rid)
        XCTAssertEqual(url.absoluteString, "wss://relay.example.com/v1/ws?role=client&rid=" + uri.rid)
        XCTAssertFalse(url.absoluteString.contains(Base64URL.encode(uri.code)))
    }
    func testRelayPreservesBasePath() throws {
        let url = try RelayTransportClient.relayURL(
            base: XCTUnwrap(URL(string: "wss://example.com/base/")),
            routingID: Fixture.uri().rid)
        XCTAssertEqual(url.path, "/base/v1/ws")
    }
    func testRouteValidationBeforeSocketOpen() throws {
        let url = try XCTUnwrap(URL(string: "wss://example.com"))
        XCTAssertThrowsError(try RelayTransportClient.relayURL(base: url, routingID: "invalid"))
    }
    func testRejectExpiredPairingBeforeSocketOpen() async throws {
        let expired = try PairingURI(
            lan: URL(string: "ws://127.0.0.1:1"), pk: Fixture.bytes(1), ik: Fixture.bytes(2),
            code: Fixture.bytes(3), exp: 2, now: Date(timeIntervalSince1970: 0))
        let client = RelayTransportClient(
            pairing: expired, identity: .init(), deviceID: Fixture.id, autoReconnect: false)
        do {
            try await client.connect()
            XCTFail()
        } catch { XCTAssertEqual(error as? MobileProtocolError, .expired) }
    }
    func testHostMetadataExcludesSecret() throws {
        let uri = try Fixture.uri()
        let stored = try MobileJSON.body(MobileHost(uri))
        XCTAssertNil(stored["code"])
        XCTAssertNil(stored["rid"])
        XCTAssertEqual(try JSONValue.object(stored).decode(MobileHost.self), MobileHost(uri))
    }
    func testDisconnectedRequestFailsWithoutWaiting() async throws {
        let c = RelayTransportClient(pairing: try Fixture.uri(), identity: .init(), deviceID: Fixture.id)
        do {
            _ = try await c.request(op: "sync.snapshot")
            XCTFail()
        } catch { XCTAssertEqual(error as? MobileTransportError, .offline) }
    }
    func testLoopbackFramesAreOpaqueAndDeduped() async throws {
        let link = LoopbackTransport(keys: try Handshake().keys)
        try await link.connect()
        let envelope = MobileEnvelope(op: "work.launch", opId: Fixture.id, body: ["prompt": "CANARY"])
        let first = try await link.request(envelope)
        let second = try await link.request(envelope)
        let frames = await link.sentFrames
        XCTAssertEqual(frames.map(\.seq), [1, 1, 2, 2])
        XCTAssertFalse(String(describing: frames).contains("CANARY"))
        XCTAssertEqual(first.body["prompt"], second.body["prompt"])
        XCTAssertEqual(second.body["deduped"], true)
    }
    func testLoopbackRevocationIsTerminal() async throws {
        let link = LoopbackTransport()
        try await link.connect()
        var events = await link.events().makeAsyncIterator()
        try await link.emit(.init(kind: .event, op: "device.revoke_notice"))
        let event = await events.next()
        XCTAssertEqual(event?.op, "device.revoke_notice")
        do {
            try await link.connect()
            XCTFail()
        } catch { XCTAssertEqual(error as? MobileProtocolError, .revoked) }
    }
    func testLoopbackFanout() async throws {
        let link = LoopbackTransport()
        try await link.connect()
        var a = await link.events().makeAsyncIterator()
        var b = await link.events().makeAsyncIterator()
        let msg = MobileEnvelope(kind: .event, op: "chat.delta", cursor: 12, body: ["text": "hi"])
        try await link.emit(msg)
        let first = await a.next()
        let second = await b.next()
        XCTAssertEqual(first, msg)
        XCTAssertEqual(second, msg)
    }
}

final class ModelTests: XCTestCase {
    func testWireEnvelopeNames() throws {
        let request = MobileEnvelope(
            op: "todo.update", opId: Fixture.id, baseRev: 7, cursor: 18,
            ts: 1_798_369_000_123, body: ["patch": ["due": .null, "priority": true]])
        let object = try MobileJSON.body(request)
        XCTAssertEqual(object["op_id"]?.string, Fixture.id)
        XCTAssertEqual(object["base_rev"], 7)
        XCTAssertEqual(object["ts"], 1_798_369_000_123)
        XCTAssertEqual(try JSONValue.object(object).decode(MobileEnvelope.self), request)
    }
    func testCategoryParity() {
        let list = MobileMemoryCategory.allCases
        XCTAssertEqual(list.map { $0.name(false) }, ["人物", "项目", "任务", "知识"])
        XCTAssertEqual(list.map { $0.name(true) }, ["People", "Projects", "Tasks", "Knowledge"])
        XCTAssertEqual(list.map { $0.prompts.count }, [4, 5, 6, 5])
        XCTAssertEqual(list.map { $0.states.count }, [5, 5, 6, 7])
        XCTAssertEqual(
            list.map(\.icon),
            ["person.2.fill", "folder.fill", "checkmark.circle.fill", "book.closed.fill"])
    }
    func testLegacyLifeMemoryRetainsDetailsInKnowledgeNote() throws {
        let id = UUID().uuidString
        let linked = UUID().uuidString
        let row: JSONValue = [
            "id": .string(id), "title": "晨跑", "category": "life", "state": 4, "body": "河畔",
            "fields": ["0": "慢跑", "1": "每周六", "2": "清晨", "3": "增加一公里", "custom": "保留"],
            "links": [.string(linked)], "is_private": true, "pinned": true, "rev": 9, "field_revs": ["body": 8],
        ]
        let memory = try row.decode(MobileMemory.self)
        XCTAssertEqual(memory.id, id)
        XCTAssertEqual(memory.links, [linked])
        XCTAssertTrue(memory.isPrivate && memory.pinned)
        XCTAssertEqual(memory.category, .knowledge)
        XCTAssertEqual(memory.state, 0)
        XCTAssertEqual(memory.memoryDomain, "life")
        XCTAssertTrue(memory.fields.isEmpty)
        XCTAssertEqual(memory.body, "河畔\n\n原状态：趋势\n活动与场景：慢跑\n频率：每周六\n时间与地点：清晨\n习惯与变化：增加一公里\ncustom：保留")
        XCTAssertEqual(memory.rev, 9)
        XCTAssertEqual(memory.fieldRevs, ["body": 8])
        let encoded = try MobileJSON.body(memory)
        XCTAssertEqual(encoded["category"], "knowledge")
        XCTAssertEqual(try JSONValue.object(encoded).decode(MobileMemory.self).body, memory.body)
        XCTAssertTrue(SyncSnapshot(memories: [memory]).publicView.memories.isEmpty)
    }
    func testLegacyLifeStatesRetainScope() throws {
        for (index, expected) in ["", "原状态：计划", "原状态：自述", "原状态：观测", "原状态：趋势"].enumerated() {
            let old: JSONValue = [
                "id": "m", "category": "life", "title": "笔记", "state": .int(index),
                "fields": ["0": ""], "memory_domain": "mixed",
            ]
            let note = try old.decode(MobileMemory.self)
            XCTAssertEqual(note.body, expected)
            XCTAssertEqual(note.memoryDomain, "mixed")
            XCTAssertTrue(note.fields.isEmpty)
        }
        XCTAssertNil(MobileMemoryCategory(rawValue: "life"))
        let unknown: JSONValue = ["id": "m", "title": "?", "category": "other"]
        XCTAssertThrowsError(try unknown.decode(MobileMemory.self))
    }
    func testRetiredTaskDomainKeepsLegacyAccessScopeWithoutRestoringCategory() throws {
        let cases: [(String, String?, String)] = [
            ("life", nil, "life"), ("work", nil, "work"), ("life", "work", "mixed"),
            ("work", "life", "life"), ("work", "mixed", "mixed"),
        ]
        for (legacy, scope, expected) in cases {
            var task: MobileBody = [
                "id": "t", "title": "出行", "category": "tasks", "task_domain": .string(legacy), "state": 2,
                "is_private": true, "links": ["project"], "rev": 8,
                "private_reminder": ["id": "r", "text": "Reminder", "task_domain": .string(legacy), "private_task_id": "t"],
            ]
            if let scope { task["memory_domain"] = .string(scope) }
            let item = try JSONValue.object(task).decode(MobileMemory.self)
            XCTAssertEqual(item.category, .tasks)
            XCTAssertEqual(item.memoryDomain, expected)
            XCTAssertTrue(item.isPrivate)
            XCTAssertEqual(item.links, ["project"])
            XCTAssertEqual(item.state, 2)
            XCTAssertEqual(item.rev, 8)
            XCTAssertEqual(item.privateReminder?.privateTaskID, "t")
            let encoded = try MobileJSON.body(item)
            XCTAssertNil(encoded["task_domain"])
            XCTAssertNil(encoded["private_reminder"]?.object?["task_domain"])
            XCTAssertEqual(try JSONValue.object(encoded).decode(MobileMemory.self).memoryDomain, expected)
        }
        let unrelated: JSONValue = [
            "id": "k", "title": "Reference", "category": "knowledge", "memory_domain": "work", "task_domain": "life",
        ]
        XCTAssertEqual(try unrelated.decode(MobileMemory.self).memoryDomain, "work")
        let newTask = MobileMemory(title: "Task", category: .tasks)
        let payload = try MobileJSON.body(newTask)
        XCTAssertNil(payload["task_domain"])
        XCTAssertNil(payload["memory_domain"])
    }
    func testMacSparseSnapshot() throws {
        let raw = Data(
            #"""
            {"sync_cursor":12,"max_mobile_access":"workspaceWrite","capabilities":["chat","voice"],
            "chats":[{"id":"a","title":"title","entry_count":3,"updated":"2026-12-27T18:00:00Z"}],
            "todos":[{"id":"b","text":"work","priority":true,"due":null,"finished":null,"rev":8,"field_revs":{"text":7}}],
            "memories":[{"id":"c","title":"朋友","category":"people","state":1,"is_private":false,"interactions":4,"people_group":"family"}],
            "dream_digest":{"status":"idle","proposals":[{"id":"question","kind":"suggestion","title":"修改"}]},
            "daily_review":{"date_iso":"2026-12-27","completed_todos":[],"hourly_activity":[{"hours":[0,1,3]}]},
            "work_sessions":[{"id":"s","agent":"codex","is_remote":true,"host_name":"server","live":true,"gates":[{"id":"g","question":"Allow?","choices":["yes","no"]}]}],
            "devices":[{"id":"dev","access":"readOnly","name":"Phone"}]}
            """#.utf8)
        let state = try MobileJSON.decoder().decode(SyncSnapshot.self, from: raw)
        XCTAssertEqual(state.syncCursor, 12)
        XCTAssertEqual(state.chats.first?.entryCount, 3)
        XCTAssertEqual(state.todos.first?.fieldRevs["text"], 7)
        XCTAssertEqual(state.memories.first?.peopleGroup, .family)
        XCTAssertEqual(state.workSessions.first?.gates.first?.question, "Allow?")
        XCTAssertEqual(state.dreamDigest?.proposals.first?.title, "修改")
        XCTAssertEqual(state.dailyReview?.dateISO, "2026-12-27")
        XCTAssertEqual(state.maxMobileAccess, .workspaceWrite)
    }
    func testMemoryWireFields() throws {
        let row = MobileMemory(
            title: "test", category: .people, updated: Fixture.now, isPrivate: true, interactions: 6,
            peopleGroup: .family, frozenAt: Fixture.now, rev: 2, fieldRevs: ["pinned": 2])
        let object = try MobileJSON.body(row)
        XCTAssertEqual(object["is_private"], true)
        XCTAssertEqual(object["frozen_at"], "2026-12-27T10:56:40.000Z")
        XCTAssertEqual(object["people_group"], "family")
        XCTAssertEqual(try JSONValue.object(object).decode(MobileMemory.self), row)
    }
    func testChatHistoryAndWorkLines() throws {
        let state = SyncSnapshot(
            chats: [.init(entries: [.init(user: true, text: "测试", time: Fixture.now, seq: 1)])],
            workSessions: [
                .init(
                    agent: .dsh, status: "running", live: true,
                    lines: [.init(seq: 7, text: "answer", sentAt: Fixture.now)])
            ])
        XCTAssertEqual(try JSONValue.encode(state).decode(SyncSnapshot.self), state)
    }
    func testWorkPaginationMergeDoesNotRepeatBoundary() throws {
        var session = MobileWorkSession(id: "work", agent: .codex)
        let first = MobileWorkLine(seq: 1, text: "first")
        let second = MobileWorkLine(seq: 2, text: "second")
        try session.apply(
            .init(sessionID: "work", lines: [second], hasOlder: true, liveText: "live"), direction: .hydrate)
        try session.apply(.init(sessionID: "work", lines: [first, second]), direction: .older)
        XCTAssertEqual(session.lines.map(\.seq), [1, 2])
        XCTAssertEqual(session.liveText, "live")
        XCTAssertFalse(session.hasOlder)
        XCTAssertThrowsError(try session.apply(.init(sessionID: "another"), direction: .after))
    }
    func testKeychainRejectsInvalidDeviceBeforeAccess() {
        let store = MobileKeychain()
        XCTAssertThrowsError(try store.identity(deviceID: ""))
        XCTAssertThrowsError(try store.pushKey(deviceID: "not-a-device"))
    }
    func testEpochUnits() throws {
        XCTAssertEqual(try JSONValue.int(1_798_369_000).decode(Date.self), Fixture.now)
        XCTAssertEqual(try JSONValue.int(1_798_369_000_000).decode(Date.self), Fixture.now)
    }
}
