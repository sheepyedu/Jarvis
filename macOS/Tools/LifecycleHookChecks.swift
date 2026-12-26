import Foundation
import os

@MainActor enum LifecycleHookChecks {
    final class Recorder: Sendable {
        private let rows = OSAllocatedUnfairLock(initialState: [JarvisEvent]())
        var events: [JarvisEvent] { rows.withLock { $0 } }
        var sink: JarvisEventSink { JarvisEventSink { [self] event in rows.withLock { $0.append(event) } } }
    }

    private enum Probe: Error { case stop }

    private static func wait(until ready: () -> Bool) async throws {
        for _ in 0..<500 {
            if ready() { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        throw WorkIssue.timeout
    }

    static func run(_ root: URL) async throws {
        try await delivery()
        try await memory(root.appendingPathComponent("observed"))
        try dreaming(root.appendingPathComponent("receipts"))
        try await chat(root.appendingPathComponent("requests"))
        print("PASS bounded observers, memory binding, committed receipts, Home lifecycle and scoped tools")
    }

    private static func delivery() async throws {
        let bus = EventBus(capacity: 1)
        let sink = bus.sink
        let slow = DispatchSemaphore(value: 0)
        let fast = Recorder()
        let entered = Recorder()
        let id = bus.subscribe(to: [.memoryChanged]) { item in
            entered.sink.emit?(item.event)
            _ = slow.wait(timeout: .now() + 5)
        }!
        defer { slow.signal() }
        bus.subscribe(to: [.chatStarted]) { item in
            fast.sink.emit?(item.event)
            throw Probe.stop
        }
        sink.emit?(.memoryChanged)
        try await wait { entered.events.count == 1 }
        sink.emit?(.memoryChanged)
        sink.emit?(.memoryChanged)
        let request = UUID()
        sink.emit?(.homeRequestStarted(id: request))
        try await wait { bus.failures == 1 }
        precondition(bus.dropped == 1 && fast.events == [.homeRequestStarted(id: request)])
        bus.unsubscribe(id)
        slow.signal()
        bus.stop()
        sink.emit?(.memoryChanged)
        precondition(bus.sink.emit == nil && bus.subscribe(to: [.memoryChanged]) { _ in } == nil)
        precondition(entered.events == [.memoryChanged])
    }

    private static func memory(_ root: URL) async throws {
        let app = JarvisStore(dataFolder: root.appendingPathComponent("desktop"))
        let library = MemoryStore(folder: root.appendingPathComponent("memory"))
        precondition(app.events.emit == nil && JarvisStore.eventSink(library).emit == nil)
        precondition(library.add(title: "existing", body: "initial"))
        let bridge = PluginBridge()
        let recorded = Recorder()
        bridge.bus.subscribe(to: [.memoryChanged]) { recorded.sink.emit?($0.event) }
        app.events = bridge.bindOnce(to: library)
        app.events = bridge.bindOnce(to: library)
        var activities = 0
        library.onActivity = { _ in activities += 1 }
        precondition(library.save(MemoryRecord(title: "private", body: "hidden", category: .life, isPrivate: true)))
        do {
            try DreamTransaction.commit(app: app, library: library) { _, staged in
                precondition(staged.add(title: "discard", body: "shadow"))
                throw Probe.stop
            }
        } catch Probe.stop {}
        try await Task.sleep(for: .milliseconds(80))
        precondition(recorded.events.isEmpty)
        precondition(library.add(title: "published", body: "visible"))
        try await wait { !recorded.events.isEmpty }
        precondition(activities > 0)
        let other = MemoryStore(folder: root.appendingPathComponent("other"))
        app.events = bridge.bindOnce(to: other)
        precondition(library.add(title: "old", body: "ignored"))
        precondition(other.add(title: "new", body: "published"))
        try await wait { recorded.events.count >= 2 }
        bridge.stop()
        precondition(bridge.bindOnce(to: other).emit == nil)
        precondition(other.add(title: "off", body: "ignored"))
        try await Task.sleep(for: .milliseconds(80))
        precondition(recorded.events == [.memoryChanged, .memoryChanged])
    }

    private static func dreaming(_ root: URL) throws {
        let app = JarvisStore(dataFolder: root.appendingPathComponent("desktop"))
        let library = MemoryStore(folder: root.appendingPathComponent("memory"))
        let recorder = Recorder()
        app.events = recorder.sink
        func install(_ key: String, replay: Bool = false, allowed: Bool = true) throws -> UUID {
            let end = Date()
            let pass = DreamPass(app, library, stage: .increment, start: end.addingTimeInterval(-60), end: end,
                                 replay: replay, rows: [], history: try DreamHistory.read(app.home), allowed: { allowed })
            var entry = DreamEntry(stage: pass.stage, start: pass.start, end: end, replay: replay)
            entry.trace.task = key
            let draft = DreamPass.Draft(entry: entry, response: [:], creates: [], index: [:])
            return try pass.install(draft, all: [], unavailable: []).1.id
        }
        let first = try install("first")
        let repeated = try install("first")
        precondition(first == repeated)
        _ = try install("replay", replay: true)
        do {
            _ = try install("denied", allowed: false)
            preconditionFailure("committed after denial")
        } catch MemoryTools.Issue.unavailable {}
        let second = try install("second")
        precondition(first != second && recorder.events == [
            .dreamBatchCommitted(id: first, stage: "increment"), .dreamBatchCommitted(id: second, stage: "increment"),
        ])
    }

    private static func chat(_ root: URL) async throws {
        let app = JarvisStore(dataFolder: root.appendingPathComponent("desktop"))
        let library = MemoryStore(folder: root.appendingPathComponent("memory"))
        let recorder = Recorder()
        app.events = recorder.sink
        app.homeAccess = .selected
        app.chatInput.agent = .codex
        app.chatInput.options = .standard(.codex)
        app.send(records: [])
        precondition(recorder.events.isEmpty)
        app.draft = "STREAM_ABORT"
        app.send(records: [])
        app.cancel()
        app.openChat()
        app.draft = "WORKER_CODEX"
        app.send(records: [])
        try await wait { app.pending == nil && recorder.events.count >= 4 }
        let events = recorder.events
        guard case .homeRequestStarted(let old) = events[0], case .homeRequestStarted(let new) = events[1]
        else { preconditionFailure() }
        precondition(old != new && events.count == 4)
        precondition(events.contains(.homeRequestFinished(id: old, status: .cancelled)))
        precondition(events.contains(.homeRequestFinished(id: new, status: .succeeded)))

        app.openChat()
        app.homeAccess = .memory
        precondition(library.add(title: "fixture", body: "SYNTHETIC_MEMORY"))
        app.draft = "帮我汇总一下本周的更新"
        app.send(records: library.records)
        try await wait { app.pending == nil }
        let calls = Array(recorder.events.dropFirst(4))
        guard calls.count == 4, case .homeRequestStarted(let request) = calls[0],
              case .homeToolStarted(let id, "memory_search") = calls[1] else { preconditionFailure() }
        precondition(calls[2] == .homeToolFinished(id: id, success: true))
        precondition(calls[3] == .homeRequestFinished(id: request, status: .succeeded))

        var client = HomeChat(access: .memory, sources: [], directory: root)
        client.fixture = root
        var host = try ChatHost(client)
        host.events = recorder.sink
        _ = host.invoke("unknown", [:])
        _ = host.invoke("memory_get", ["id": UUID().uuidString])
        let failed = Array(recorder.events.dropFirst(8))
        guard failed.count == 2, case .homeToolStarted(let call, "memory_get") = failed[0] else { preconditionFailure() }
        precondition(failed[1] == .homeToolFinished(id: call, success: false))

        app.openChat()
        app.draft = String(repeating: "X", count: 512_001)
        app.send(records: [])
        try await wait { app.pending == nil }
        let oversized = Array(recorder.events.dropFirst(10))
        guard oversized.count == 2, case .homeRequestStarted(let rejected) = oversized[0]
        else { preconditionFailure() }
        precondition(oversized[1] == .homeRequestFinished(id: rejected, status: .incomplete))
    }
}
