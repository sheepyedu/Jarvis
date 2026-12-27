import Foundation

// Real WatchTodoSyncEngine instances and coordinated files. The Mac receipt
// producer is simulated here. WatchMacSyncChecks exercises the actual bridge.
private struct Case {
    let id: String
    let width: Int
    let shared: Bool
    let intent: String
    let transport: String
    let restart: Bool

    func run(root: URL) throws -> Int {
        let fm = FileManager.default
        let dir = root.appendingPathComponent(id)
        defer { try? fm.removeItem(at: dir) }
        let cloud = dir.appendingPathComponent("Cloud")
        let snapshot = WatchSyncContract.todoSnapshotURL(in: cloud)
        let actions = WatchSyncContract.todoActionsURL(in: cloud)
        try fm.createDirectory(at: snapshot.deletingLastPathComponent(), withIntermediateDirectories: true)
        let start = Date(timeIntervalSince1970: 1_766_830_000)
        let late = start.addingTimeInterval(transport == "72h" ? 259_200 : 15)
        let ids = (0..<(shared ? 1 : width)).map { _ in UUID() }
        let devices = Array(0..<width)
        let initial = intent == "reopen"
        let finished = intent == "complete"
        func makeSnapshot(_ date: Date, done: Bool, ack: [UUID] = [], schema: Int = 1) throws -> Data {
            let rows = ids.enumerated().map { i, id in
                WatchTodoItem(id: id, title: "Case \(i)", dueAt: start, createdAt: start,
                              finishedAt: done ? date : nil)
            }
            let value = WatchTodoSnapshot(version: schema, updatedAt: date, sourceHost: "Fixture",
                                          completedTodayCount: done ? ids.count : 0, openCount: done ? 0 : ids.count,
                                          todayOrOverdueCount: done ? 0 : ids.count, items: rows, acknowledgedActionIds: ack)
            return try WatchSyncJSON.encoder().encode(value)
        }
        func check(_ condition: Bool, _ reason: String) throws {
            if !condition { throw NSError(domain: "WatchMatrix", code: 1, userInfo: [NSLocalizedDescriptionKey: reason]) }
        }
        func device(_ i: Int) -> WatchTodoSyncEngine {
            WatchTodoSyncEngine(documentsURL: cloud, localCacheDirectory: dir.appendingPathComponent("cache-\(i)"), deviceId: "w\(i)")
        }
        try makeSnapshot(start, done: initial).write(to: snapshot, options: .atomic)
        let peers = devices.map(device)
        for i in devices {
            let state = peers[i].refresh(now: start)
            try check(state.openItems.count == (initial ? 0 : ids.count), "initial state")
            if ["offline", "72h"].contains(transport) {
                peers[i].useDocuments(at: dir.appendingPathComponent("mirror-\(i)"))
            }
        }
        // Each active worker owns a separate engine, cache and device identity.
        DispatchQueue.concurrentPerform(iterations: width) { i in
            let todo = ids[shared ? 0 : i]
            let when = start.addingTimeInterval(1 + Double(i) * 0.01)
            if intent == "undo" { peers[i].toggleCompletion(todoId: todo, completed: true, at: when) }
            peers[i].toggleCompletion(todoId: todo, completed: finished, at: when)
            peers[i].toggleCompletion(todoId: todo, completed: finished, at: when)
        }
        let operations = peers.flatMap { $0.currentState(now: start).pendingActions }
        let expected = width * (intent == "undo" ? 2 : 1)
        try check(operations.count == expected && Set(operations.map(\.id)).count == expected, "retry UUID")
        for i in devices {
            let merged = peers[i].currentState(now: start).mergedItems
            try check(merged.first(where: { $0.id == ids[shared ? 0 : i] })?.isCompleted == finished, "optimistic state")
        }
        switch transport {
        case "72h", "offline":
            try check(!fm.fileExists(atPath: actions.path), "offline leaked to cloud")
            try makeSnapshot(late, done: initial).write(to: snapshot, options: .atomic)
        case "corrupt":
            try Data("{".utf8).write(to: snapshot, options: .atomic)
        case "stale":
            try makeSnapshot(start.addingTimeInterval(-120), done: !initial).write(to: snapshot, options: .atomic)
        case "lostFile":
            for file in try fm.contentsOfDirectory(at: actions, includingPropertiesForKeys: nil) { try fm.removeItem(at: file) }
        case "connected": break
        default: fatalError("Unknown case")
        }
        let resumed = restart ? devices.map(device) : peers
        for i in devices {
            resumed[i].useDocuments(at: cloud)
            let state = resumed[i].refresh(now: late)
            try check(state.pendingActions.map(\.id) == peers[i].currentState(now: late).pendingActions.map(\.id),
                      "pending IDs changed")
            try check(state.pendingActions.count == expected / width, "lost pending")
            try check(state.snapshot?.updatedAt == (["72h", "offline"].contains(transport) ? late : start), "invalid snapshot")
        }
        let files = try fm.contentsOfDirectory(at: actions, includingPropertiesForKeys: nil)
        let decoded = try files.map { try WatchSyncJSON.decoder().decode(WatchTodoAction.self, from: Data(contentsOf: $0)) }
        try check(decoded.count == expected && Set(decoded.map(\.id)) == Set(operations.map(\.id)), "cloud action UUIDs")
        for i in devices {
            let rows = decoded.filter { $0.deviceId == "w\(i)" }.sorted { $0.timestamp < $1.timestamp }
            try check(rows.last?.completed == finished && rows.last?.todoId == ids[shared ? 0 : i], "ordering or identity")
        }
        let ack = devices.compactMap { resumed[$0].currentState(now: late).pendingActions.last?.id }
        for file in files { try fm.removeItem(at: file) }
        try makeSnapshot(late.addingTimeInterval(1), done: finished, ack: ack).write(to: snapshot, options: .atomic)
        for peer in resumed {
            let result = peer.refresh(now: late)
            try check(result.pendingActions.isEmpty && result.mergedItems.allSatisfy { $0.isCompleted == finished }, "ACK convergence")
        }
        try check(try fm.contentsOfDirectory(atPath: actions.path).isEmpty, "replayed acknowledged action")
        return expected
    }
}

@main struct WatchMatrix {
    static func main() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("watch-matrix-\(UUID())")
        defer { try? fm.removeItem(at: root) }
        var n = 0, failures = 0
        let out = URL(fileURLWithPath: CommandLine.arguments[1])
        try fm.createDirectory(at: out, withIntermediateDirectories: true)
        var results = Data()
        var table = "id\tdevices\tsharedTodo\tintent\tdelivery\trestart\toperations\tstatus\n"
        for width in [1, 2, 4, 8] {
            for shared in (width == 1 ? [false] : [false, true]) {
                for intent in ["complete", "reopen", "undo"] {
                    for delivery in ["connected", "offline", "72h", "stale", "corrupt", "lostFile"] {
                        for restart in [false, true] {
                            n += 1
                            let id = String(format: "W%03d", n)
                            let scenario = Case(id: id, width: width, shared: shared, intent: intent, transport: delivery, restart: restart)
                            let start = Date()
                            var count = 0
                            var status = "PASS"
                            do { count = try scenario.run(root: root) }
                            catch { failures += 1; status = "FAIL \(error.localizedDescription)" }
                            let result: [String: Any] = ["id": id, "devices": width, "sharedTodo": shared, "intent": intent,
                                "delivery": delivery, "restart": restart, "status": status, "operations": count,
                                "elapsedMs": Int(1000 * Date().timeIntervalSince(start))]
                            results.append(try JSONSerialization.data(withJSONObject: result, options: [.sortedKeys]))
                            results.append(10)
                            table += "\(id)\t\(width)\t\(shared)\t\(intent)\t\(delivery)\t\(restart)\t\(count)\t\(status)\n"
                        }
                    }
                }
            }
            print("Watch concurrency \(width) cumulative \(n) failures \(failures)")
        }
        try results.write(to: out.appendingPathComponent("cases.jsonl"), options: .atomic)
        try table.write(to: out.appendingPathComponent("cases.tsv"), atomically: true, encoding: .utf8)
        print("Watch matrix \(n-failures)/\(n) PASS")
        if failures != 0 { exit(1) }
    }
}
