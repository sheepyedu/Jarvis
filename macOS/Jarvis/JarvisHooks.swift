import Foundation
import Synchronization
import os

enum JarvisHookPoint: String, CaseIterable, Sendable {
    case connectorBeforeStore = "connector.before_store"
    case connectorAfterSync = "connector.after_sync"
    case dreamBeforePass = "dream.before_pass"
    case dreamAfterCommit = "dream.after_commit"
    case chatBeforeSend = "chat.before_send"
    case workBeforeDispatch = "work.before_dispatch"
    case workAfterResult = "work.after_result"
    case modelInput = "model.input"
    case chatStarted = "chat.started"
    case chatFinished = "chat.finished"
    case memoryChanged = "memory.changed"
    case homeToolStarted = "home.tool.started"
    case homeToolFinished = "home.tool.finished"

    fileprivate var mask: UInt16 {
        switch self {
        case .connectorBeforeStore: 1
        case .connectorAfterSync: 2
        case .dreamBeforePass: 4
        case .dreamAfterCommit: 8
        case .chatBeforeSend: 16
        case .workBeforeDispatch: 32
        case .workAfterResult: 64
        case .modelInput: 128
        case .chatStarted: 256
        case .chatFinished: 512
        case .memoryChanged: 1024
        case .homeToolStarted: 2048
        case .homeToolFinished: 4096
        }
    }

    // A compiled-in test handler alone never opts a user into a new hook.
    fileprivate var requiresTest: Bool {
        switch self {
        case .modelInput, .chatStarted, .chatFinished, .memoryChanged, .homeToolStarted, .homeToolFinished: true
        default: false
        }
    }

    fileprivate var queued: Bool {
        switch self {
        case .chatStarted, .chatFinished, .memoryChanged, .homeToolStarted, .homeToolFinished, .dreamAfterCommit: true
        default: false
        }
    }
}

/// Value semantics keep an interceptor's edits local until the complete chain succeeds.
struct JarvisHookPayload: Sendable {
    var source = ""
    var scope = ""
    var metadata: [String: String] = [:]
    var body = Data()
}

actor JarvisHookRegistry {
    static let shared = JarvisHookRegistry()
    typealias Handler = @Sendable (JarvisHookPayload) async throws -> JarvisHookPayload

    struct Counts: Equatable, Sendable {
        var hits = 0
        var failures = 0
        var dropped = 0
    }

    private struct Entry: Sendable {
        let id: String
        let generation = UUID()
        let handler: Handler
    }

    private struct Delivery: Sendable {
        let point: JarvisHookPoint
        let generation: UUID
        let test: UUID?
        let payload: JarvisHookPayload
    }

    /// One bounded FIFO per observer ID, shared by its start and finish events.
    private struct Queue: Sendable {
        let input: AsyncStream<Delivery>.Continuation
        let task: Task<Void, Never>
        func stop() { input.finish(); task.cancel() }
    }

    private struct State: Sendable {
        var handlers: [JarvisHookPoint: [Entry]] = [:]
        var queues: [String: Queue] = [:]
        // Test state is strictly process-local. Never save payloads or hook errors.
        var tests: [JarvisHookPoint: UUID] = [:]
        var counts: [JarvisHookPoint: Counts] = [:]

        func enabled(_ point: JarvisHookPoint) -> Bool {
            tests[point] != nil || (!point.requiresTest && handlers[point]?.isEmpty == false)
        }

        mutating func hit(_ point: JarvisHookPoint) {
            if tests[point] != nil { counts[point, default: Counts()].hits += 1 }
        }
    }

    // Synchronous callers (including committed transactions) must capture the current
    // registration order without an actor hop. Never invoke a handler under the lock.
    private nonisolated let state = OSAllocatedUnfairLock(initialState: State())
    private nonisolated let active = Atomic<UInt16>(0)
    private let capacity: Int

    init(capacity: Int = 128) { self.capacity = max(1, capacity) }

    deinit { state.withLock { Array($0.queues.values) }.forEach { $0.stop() } }

    nonisolated func hasHandlers(_ point: JarvisHookPoint) -> Bool {
        active.load(ordering: .acquiring) & point.mask != 0
    }

    nonisolated func testID(for point: JarvisHookPoint) -> UUID? {
        guard hasHandlers(point) else { return nil }
        return state.withLock { $0.tests[point] }
    }

    private nonisolated func update(_ change: (inout State) -> Void) {
        let retired = state.withLock { state -> [Queue] in
            change(&state)
            var mask: UInt16 = 0
            var ids = Set<String>()
            for point in JarvisHookPoint.allCases where state.enabled(point) {
                mask |= point.mask
                if point.queued { ids.formUnion((state.handlers[point] ?? []).map(\.id)) }
            }
            active.store(mask, ordering: .releasing)
            return Set(state.queues.keys).subtracting(ids).compactMap { state.queues.removeValue(forKey: $0) }
        }
        retired.forEach { $0.stop() }
    }

    func register(point: JarvisHookPoint, id: String, handler: @escaping Handler) {
        update { state in
            let entry = Entry(id: id, handler: handler)
            if let index = state.handlers[point]?.firstIndex(where: { $0.id == id }) {
                state.handlers[point]?[index] = entry
            } else {
                state.handlers[point, default: []].append(entry)
            }
        }
    }

    func unregister(point: JarvisHookPoint, id: String) {
        update { state in state.handlers[point]?.removeAll { $0.id == id } }
    }

    nonisolated func setTesting(_ points: Set<JarvisHookPoint>) {
        update { state in
            state.tests = state.tests.filter { points.contains($0.key) }
            for point in points where state.tests[point] == nil { state.tests[point] = UUID() }
        }
    }

    nonisolated var counts: [JarvisHookPoint: Counts] { state.withLock { $0.counts } }
    nonisolated func clearCounts() { state.withLock { $0.counts.removeAll() } }
    nonisolated func recordFailure(_ point: JarvisHookPoint, test: UUID?) {
        guard let test else { return }
        state.withLock {
            if $0.tests[point] == test { $0.counts[point, default: Counts()].failures += 1 }
        }
    }

    // Take one immutable snapshot per turn. A test without installed text processors
    // still exercises the real input path, counting fields without inspecting content.
    nonisolated func snapshot(for point: JarvisHookPoint) -> [Handler] {
        guard hasHandlers(point) else { return [] }
        return state.withLock { state -> [Handler] in
            guard state.enabled(point) else { return [] }
            var list = (state.handlers[point] ?? []).map(\.handler)
            if point == .modelInput, let token = state.tests[point] {
                list.insert({ [weak self] payload in
                    self?.state.withLock {
                        if $0.tests[point] == token { $0.hit(point) }
                    }
                    return payload
                }, at: 0)
            } else { state.hit(point) }
            return list
        }
    }

    nonisolated func run(point: JarvisHookPoint, payload: JarvisHookPayload) async throws -> JarvisHookPayload {
        var result = payload
        for handler in snapshot(for: point) {
            try Task.checkCancellation()
            result = try await handler(result)
        }
        return result
    }

    /// Existing post-sync and post-Work hooks retain their completion semantics.
    nonisolated func emit(point: JarvisHookPoint, payload: JarvisHookPayload) async {
        if point.queued { notify(point: point, payload: payload); return }
        for handler in snapshot(for: point) { _ = try? await handler(payload) }
    }

    private nonisolated func queue(for id: String) -> Queue {
        let (output, input) = AsyncStream<Delivery>.makeStream(bufferingPolicy: .bufferingOldest(capacity))
        let task = Task.detached(priority: .utility) { [weak self] in
            for await item in output {
                guard !Task.isCancelled else { break }
                let handler = self?.state.withLock { state -> Handler? in
                    guard state.tests[item.point] == item.test, state.enabled(item.point) else { return nil }
                    return state.handlers[item.point]?.first { $0.generation == item.generation }?.handler
                }
                guard let handler else { continue }
                do { _ = try await handler(item.payload) }
                catch {
                    if !Task.isCancelled {
                        self?.recordFailure(item.point, test: item.test)
                    }
                }
            }
        }
        return Queue(input: input, task: task)
    }

    /// Observers get metadata only. Enqueue after a successful commit, never inside it.
    nonisolated func notify(point: JarvisHookPoint, payload: JarvisHookPayload) {
        guard point.queued, hasHandlers(point) else { return }
        let info = JarvisHookPayload(source: payload.source, scope: payload.scope, metadata: payload.metadata)
        state.withLock { state in
            guard state.enabled(point) else { return }
            state.hit(point)
            for entry in state.handlers[point] ?? [] {
                let queue = state.queues[entry.id] ?? queue(for: entry.id)
                state.queues[entry.id] = queue
                let item = Delivery(point: point, generation: entry.generation, test: state.tests[point], payload: info)
                if case .dropped = queue.input.yield(item) {
                    state.counts[point, default: Counts()].dropped += 1
                }
            }
        }
    }
}
