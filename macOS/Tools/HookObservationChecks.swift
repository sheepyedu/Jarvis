import Foundation
import os

/// Synthetic Home and memory fixtures only. Events sharing an observer ID use one FIFO.
@MainActor enum HookObservationChecks {
    private enum Probe: Error { case stop }
    private struct Event: Sendable {
        let point: JarvisHookPoint
        let fields: [String: String]
        var id: String? { fields["id"] }
    }
    private final class Recorder: Sendable {
        private let rows = OSAllocatedUnfairLock(initialState: [Event]())
        var events: [Event] { rows.withLock { $0 } }
        func append(_ point: JarvisHookPoint, _ payload: JarvisHookPayload) {
            precondition(payload.body.isEmpty)
            if point == .memoryChanged {
                precondition(payload.source == "memory" && payload.scope.isEmpty && payload.metadata.isEmpty)
            } else {
                precondition(UUID(uuidString: payload.metadata["id"] ?? "") != nil)
                let dream = point == .dreamAfterCommit
                precondition(payload.source == (dream ? "dream" : "home"))
                precondition(payload.scope == (dream ? "increment" : ""))
                precondition(Set(payload.metadata.keys).isSubset(of: ["id", "name", "success", "stage", "status"]))
            }
            rows.withLock { $0.append(Event(point: point, fields: payload.metadata)) }
        }
    }

    private static func wait(until ready: () -> Bool) async throws {
        for _ in 0..<600 {
            if ready() { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        throw WorkIssue.timeout
    }

    static func run(_ root: URL) async throws {
        let hooks = JarvisHookRegistry.shared
        let chatPoints: Set<JarvisHookPoint> = [.chatStarted, .chatFinished, .homeToolStarted, .homeToolFinished]
        let points = chatPoints.union([.dreamAfterCommit, .memoryChanged])
        let recorder = Recorder()
        let observer = UUID().uuidString
        for point in points {
            await hooks.register(point: point, id: observer) {
                recorder.append(point, $0)
                return $0
            }
        }
        defer {
            HookMemoryObservation.shared.setEnabled(false)
            hooks.setTesting([])
            hooks.clearCounts()
        }
        precondition(!hooks.hasHandlers(.memoryChanged) && !hooks.hasHandlers(.chatStarted))
        hooks.notify(point: .chatStarted, payload: .init(source: "home"))
        hooks.setTesting(points)
        try await memory(root.appendingPathComponent("hook-memory"), recorder)
        try await dreaming(root.appendingPathComponent("hook-receipts"), recorder)
        try await chat(root.appendingPathComponent("hook-home"), recorder)
        for point in points { await hooks.unregister(point: point, id: observer) }
        print("PASS Hook opt-in, active memory binding, receipts, cancellation, Home and deduplicated tool events")
    }

    private static func memory(_ root: URL, _ recorder: Recorder) async throws {
        let app = JarvisStore(dataFolder: root.appendingPathComponent("desktop"))
        let library = MemoryStore(folder: root.appendingPathComponent("memory"))
        let bridge = HookMemoryObservation.shared
        bridge.bind(library)
        precondition(library.add(title: "existing", body: "initial"))
        bridge.setEnabled(true)
        bridge.bind(library)
        var activities = 0
        library.onActivity = { _ in activities += 1 }
        precondition(library.save(MemoryRecord(title: "private", body: "hidden", category: .knowledge, isPrivate: true)))
        do {
            try DreamTransaction.commit(app: app, library: library) { _, staged in
                precondition(staged.add(title: "discard", body: "shadow"))
                throw Probe.stop
            }
        } catch Probe.stop {}
        try await Task.sleep(for: .milliseconds(80))
        precondition(recorder.events.isEmpty)
        precondition(library.add(title: "published", body: "visible"))
        try await wait { !recorder.events.isEmpty }
        precondition(activities > 0)
        let other = MemoryStore(folder: root.appendingPathComponent("other"))
        bridge.bind(other)
        precondition(library.add(title: "old", body: "ignored"))
        precondition(other.add(title: "new", body: "published"))
        try await wait { recorder.events.count >= 2 }
        bridge.setEnabled(false)
        precondition(other.add(title: "off", body: "ignored"))
        try await Task.sleep(for: .milliseconds(80))
        precondition(recorder.events.map(\.point) == [.memoryChanged, .memoryChanged])
    }

    private static func dreaming(_ root: URL, _ recorder: Recorder) async throws {
        let app = JarvisStore(dataFolder: root.appendingPathComponent("desktop"))
        let library = MemoryStore(folder: root.appendingPathComponent("memory"))
        func install(_ key: String, replay: Bool = false, allowed: Bool = true) throws -> UUID {
            let end = Date()
            let pass = DreamPass(app, library, stage: .increment, start: end.addingTimeInterval(-60), end: end,
                                 replay: replay, rows: [], history: try DreamHistory.read(app.home), allowed: { allowed })
            var entry = DreamEntry(stage: pass.stage, start: pass.start, end: end, replay: replay)
            entry.trace.task = key
            let draft = DreamPass.Draft(entry: entry, response: [:], creates: [], index: [:])
            return try pass.install(draft, all: [], unavailable: []).1.id
        }
        let offset = recorder.events.count
        let first = try install("first")
        let repeated = try install("first")
        precondition(first == repeated)
        _ = try install("replay", replay: true)
        do {
            _ = try install("denied", allowed: false)
            preconditionFailure("committed after denial")
        } catch MemoryTools.Issue.unavailable {}
        let second = try install("second")
        try await wait { recorder.events.count >= offset + 2 }
        let entries = recorder.events.dropFirst(offset)
        precondition(first != second && entries.compactMap(\.id) == [first.uuidString, second.uuidString])
        precondition(entries.allSatisfy { $0.point == .dreamAfterCommit && $0.fields["stage"] == "increment" })
    }

    private static func chat(_ root: URL, _ recorder: Recorder) async throws {
        let app = JarvisStore(dataFolder: root.appendingPathComponent("desktop"))
        let library = MemoryStore(folder: root.appendingPathComponent("memory"))
        app.homeAccess = .selected
        app.chatInput.agent = .codex
        app.chatInput.options = .standard(.codex)
        let offset = recorder.events.count
        app.send(records: [])
        app.draft = "STREAM_ABORT"
        app.send(records: [])
        app.cancel()
        app.openChat()
        app.draft = "WORKER_CODEX"
        app.send(records: [])
        try await wait { app.pending == nil && recorder.events.count >= offset + 4 }
        let events = Array(recorder.events.dropFirst(offset))
        precondition(events.map(\.point) == [.chatStarted, .chatStarted, .chatFinished, .chatFinished])
        precondition(events[0].id != events[1].id)
        precondition(events.contains { $0.id == events[0].id && $0.fields["status"] == "cancelled" })
        precondition(events.contains { $0.id == events[1].id && $0.fields["status"] == "succeeded" })

        app.openChat()
        app.homeAccess = .memory
        precondition(library.add(title: "fixture", body: "SYNTHETIC_MEMORY"))
        app.draft = "帮我汇总一下本周的更新"
        app.send(records: library.records)
        try await wait { app.pending == nil && recorder.events.count >= offset + 8 }
        let calls = Array(recorder.events.dropFirst(offset + 4))
        precondition(calls.map(\.point) == [.chatStarted, .homeToolStarted, .homeToolFinished, .chatFinished])
        precondition(calls[0].id == calls[3].id && calls[3].fields["status"] == "succeeded")
        precondition(calls[1].id == calls[2].id && calls[1].fields["name"] == "memory_search")
        precondition(calls[2].fields["success"] == "true")

        var client = HomeChat(access: .memory, sources: [], directory: root)
        client.fixture = root
        var host = try ChatHost(client)
        _ = host.invoke("memory_get", ["id": UUID().uuidString])
        host.observesHomeTools = true
        _ = host.invoke("unknown", [:])
        _ = host.invoke("memory_get", ["id": UUID().uuidString])
        try await wait { recorder.events.count >= offset + 10 }
        let failed = Array(recorder.events.dropFirst(offset + 8))
        precondition(failed.map(\.point) == [.homeToolStarted, .homeToolFinished])
        precondition(failed[0].id == failed[1].id && failed[0].fields["name"] == "memory_get")
        precondition(failed[1].fields["success"] == "false")

        app.openChat()
        app.draft = String(repeating: "X", count: 512_001)
        app.send(records: [])
        try await wait { app.pending == nil && recorder.events.count >= offset + 12 }
        let oversized = Array(recorder.events.dropFirst(offset + 10))
        precondition(oversized.map(\.point) == [.chatStarted, .chatFinished])
        precondition(oversized[0].id == oversized[1].id && oversized[1].fields["status"] == "incomplete")

        let hooks = JarvisHookRegistry.shared
        app.openChat()
        app.draft = "STREAM_ABORT"
        app.send(records: [])
        app.cancel()
        let before = hooks.counts[.chatFinished]?.hits
        hooks.setTesting([])
        hooks.setTesting([.chatStarted, .chatFinished])
        try await Task.sleep(for: .milliseconds(80))
        precondition(hooks.counts[.chatFinished]?.hits == before)
    }
}
