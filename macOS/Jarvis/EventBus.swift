import Foundation
import os

extension JarvisEvent {
    enum Name: String, CaseIterable, Sendable {
        case chatStarted = "chat.started"
        case chatFinished = "chat.finished"
        case memoryChanged = "memory.changed"
        case dreamBatchCommitted = "dream.batchCommitted"
        case homeToolStarted = "home.tool.started"
        case homeToolFinished = "home.tool.finished"
    }

    var name: Name {
        switch self {
        case .homeRequestStarted: .chatStarted
        case .homeRequestFinished: .chatFinished
        case .memoryChanged: .memoryChanged
        case .dreamBatchCommitted: .dreamBatchCommitted
        case .homeToolStarted: .homeToolStarted
        case .homeToolFinished: .homeToolFinished
        }
    }
}

/// Each observer has its own bounded FIFO. A slow observer cannot hold up another one.
final class EventBus: Sendable {
    struct Notification: Sendable {
        let eventID = UUID()
        let occurredAt = Date()
        let event: JarvisEvent
    }

    private struct Subscription: Sendable {
        let names: Set<JarvisEvent.Name>
        let queue: AsyncStream<Notification>.Continuation
        let worker: Task<Void, Never>

        func stop() {
            worker.cancel()
            queue.finish()
        }
    }

    private struct State {
        var observers: [UUID: Subscription] = [:]
        var stopped = false
        var dropped = 0
        var failures = 0
    }
    private let state = OSAllocatedUnfairLock(initialState: State())
    private let capacity: Int

    init(capacity: Int = 128) {
        precondition(capacity > 0)
        self.capacity = capacity
    }

    deinit { stop() }

    var dropped: Int { state.withLock { $0.dropped } }
    var failures: Int { state.withLock { $0.failures } }
    var stopped: Bool { state.withLock { $0.stopped } }

    var sink: JarvisEventSink {
        stopped ? .noop : JarvisEventSink { [weak self] in self?.enqueue($0) }
    }

    @discardableResult
    func subscribe(to names: Set<JarvisEvent.Name>, _ handle: @escaping @Sendable (Notification) throws -> Void) -> UUID? {
        guard !names.isEmpty else { return nil }
        let id = UUID()
        let (stream, queue) = AsyncStream<Notification>.makeStream(bufferingPolicy: .bufferingOldest(capacity))
        let worker = Task.detached(priority: .utility) { [weak self] in
            for await item in stream {
                guard !Task.isCancelled else { break }
                do { try handle(item) }
                catch { self?.state.withLock { $0.failures += 1 } }
            }
        }
        let subscription = Subscription(names: names, queue: queue, worker: worker)
        let registered = state.withLock { state in
            guard !state.stopped else { return false }
            state.observers[id] = subscription
            return true
        }
        if !registered { subscription.stop() }
        return registered ? id : nil
    }

    func unsubscribe(_ id: UUID) {
        state.withLock { $0.observers.removeValue(forKey: id) }?.stop()
    }

    func stop() {
        let subscriptions = state.withLock { state in
            state.stopped = true
            defer { state.observers.removeAll() }
            return state.observers.values
        }
        for subscription in subscriptions { subscription.stop() }
    }

    private func enqueue(_ event: JarvisEvent) {
        let observers = state.withLock { $0.observers.values }
        let item = Notification(event: event)
        for observer in observers where observer.names.contains(event.name) {
            if case .dropped = observer.queue.yield(item) {
                state.withLock { $0.dropped += 1 }
            }
        }
    }
}
