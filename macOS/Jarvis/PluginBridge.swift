import Combine
import Foundation

/// Bind only the live desktop library. Shadow stores and command-line modes have no subscription.
@MainActor final class PluginBridge {
    let bus: EventBus
    private weak var bound: MemoryStore?
    private var observation: AnyCancellable?

    init(capacity: Int = 128) {
        bus = EventBus(capacity: capacity)
    }

    func bindOnce(to memory: MemoryStore) -> JarvisEventSink {
        guard !bus.stopped else { return .noop }
        let sink = bus.sink
        guard bound !== memory else { return sink }
        observation?.cancel()
        bound = memory

        // Keep the baseline even if rapid commits coalesce before the worker starts.
        let initial = memory.memoryIndex.active
        let (snapshots, queue) = AsyncStream<[MemoryRecord]>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let worker = Task.detached(priority: .utility) {
            var visible = initial.filter { !$0.isPrivate }
            for await records in snapshots {
                guard !Task.isCancelled else { break }
                let updated = records.filter { !$0.isPrivate }
                guard updated != visible else { continue }
                visible = updated
                // Return to the main actor after the synchronous commit has released its lock.
                await MainActor.run {
                    if !Task.isCancelled { sink.emit?(.memoryChanged) }
                }
            }
        }
        let subscription = memory.$memoryIndex.dropFirst().sink { queue.yield($0.active) }
        observation = AnyCancellable {
            subscription.cancel()
            worker.cancel()
            queue.finish()
        }
        return sink
    }

    func stop() {
        observation?.cancel()
        observation = nil
        bound = nil
        bus.stop()
    }
}
