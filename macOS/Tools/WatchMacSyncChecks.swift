import Foundation
import AVFoundation

@MainActor
private func runMacWatchSyncChecks() throws {
    let fm = FileManager.default
    let tmp = fm.temporaryDirectory.appendingPathComponent("oddot-mac-watch-sync-\(UUID().uuidString)", isDirectory: true)
    let home = tmp.appendingPathComponent("home", isDirectory: true)
    let oddotRoot = home.appendingPathComponent("Library/Application Support/Oddot", isDirectory: true)
    let watchDocs = tmp.appendingPathComponent("iCloudDrive/Documents", isDirectory: true)
    try fm.createDirectory(at: oddotRoot, withIntermediateDirectories: true)
    try fm.createDirectory(at: watchDocs, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: tmp) }

    func assertOK(_ cond: @autoclosure () -> Bool, _ msg: String) {
        if !cond() {
            fputs("FAIL: \(msg)\n", stderr)
            exit(1)
        }
    }

    let app = OddotStore(dataFolder: oddotRoot.appendingPathComponent("desktop", isDirectory: true))
    let memories = MemoryStore(folder: oddotRoot.appendingPathComponent("memory", isDirectory: true))
    app.assistantLibrary = memories
    app.bindTaskSync(memories)

    let now = Date()
    let publicTodo = JournalTodo(text: "确认手表端录音 iCloud 同步", due: now.addingTimeInterval(-1800), priority: true, created: now)
    let futureTodo = JournalTodo(text: "整理下周迭代清单", due: now.addingTimeInterval(86400 * 3), priority: false, created: now)
    assertOK(app.persist(publicTodo), "Persist publicTodo failed")
    assertOK(app.persist(futureTodo), "Persist futureTodo failed")

    // Add a private task in MemoryStore so TaskSync projects it as a private JournalTodo
    var privateTask = MemoryRecord(
        title: "私密银行卡续期",
        body: "机密事项不可同步到手表",
        category: .tasks,
        source: "manual",
        isPrivate: true
    )
    privateTask.importance = 2
    assertOK(memories.save(privateTask), "Save private task failed")
    app.syncTasks()

    let bridge = OddotWatchSync(
        stateRoot: oddotRoot.appendingPathComponent("watch", isDirectory: true),
        homeURL: home,
        fileManager: fm
    )
    bridge.config.containerID = "iCloud.com.example.oddot.pulse"
    assertOK(RecordingFolder.standard("oddot-pulse", home: home)?.path == bridge.recordingsURL.path,
             "Pulse preview must follow the configured container")
    bridge.config.enabled = true
    bridge.config.includePrivateTodos = false
    bridge.config.customDocumentsPath = watchDocs.path
    assertOK(RecordingFolder.standard("oddot-pulse", home: home)?.path == bridge.recordingsURL.path,
             "Pulse preview must follow a custom Documents directory")

    // 1. Export snapshot -> must include public todos, MUST exclude private task
    bridge.syncNow(app: app, memories: memories, forceExport: true)
    let snapData = try Data(contentsOf: bridge.todoSnapshotURL)
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    let snapshot = try decoder.decode(WatchSyncedTodoSnapshot.self, from: snapData)
    assertOK(snapshot.includesPrivate == false, "Snapshot must default to includesPrivate == false")
    assertOK(snapshot.items.contains(where: { $0.id == publicTodo.id }), "Missing publicTodo in Watch snapshot")
    assertOK(snapshot.items.contains(where: { $0.id == futureTodo.id }), "Missing futureTodo in Watch snapshot")
    assertOK(!snapshot.items.contains(where: { $0.title.contains("私密银行卡") }), "Private todo leaked to Watch snapshot!")
    assertOK(snapshot.todayOrOverdueCount >= 1, "Expected >= 1 todayOrOverdueCount")

    // 2. Simulate Apple Watch writing an append-only completion action for publicTodo AND an unauthorized private attempt
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    let action1 = WatchSyncedTodoAction(
        id: UUID(),
        todoId: publicTodo.id,
        completed: true,
        actedAt: now.addingTimeInterval(30),
        deviceId: "watch-sim-1"
    )
    let privateAttempt = WatchSyncedTodoAction(
        id: UUID(),
        todoId: privateTask.id,
        completed: true,
        actedAt: now.addingTimeInterval(35),
        deviceId: "watch-sim-1"
    )
    try fm.createDirectory(at: bridge.todoActionsURL, withIntermediateDirectories: true)
    let foreign = WatchSyncedTodoAction(id: UUID(), todoId: UUID(), completed: true, actedAt: now, deviceId: "other-watch")
    let foreignFile = bridge.todoActionsURL.appendingPathComponent(foreign.id.uuidString + ".json")
    try encoder.encode(foreign).write(to: foreignFile)
    try encoder.encode(action1).write(to: bridge.todoActionsURL.appendingPathComponent("\(action1.id.uuidString).json"))
    try encoder.encode(privateAttempt).write(to: bridge.todoActionsURL.appendingPathComponent("\(privateAttempt.id.uuidString).json"))

    let applied = bridge.syncNow(app: app, memories: memories, forceExport: false)
    assertOK(applied == 1, "Expected exactly 1 public action applied, got \(applied)")
    let updatedPublic = app.desk.todos.first(where: { $0.id == publicTodo.id })
    assertOK(updatedPublic?.finished != nil, "publicTodo must be marked finished on Mac")
    let updatedPrivateState = memories.records.first(where: { $0.id == privateTask.id })?.state ?? 0
    assertOK(updatedPrivateState < 4, "Private task must NOT be mutated while includePrivateTodos == false")

    // Verify refreshed snapshot acknowledges action1 and drops action files
    let snap2 = try decoder.decode(WatchSyncedTodoSnapshot.self, from: Data(contentsOf: bridge.todoSnapshotURL))
    assertOK(snap2.acknowledgedActionIds.contains(action1.id), "Snapshot must acknowledge applied Watch action ID")
    assertOK(!snap2.acknowledgedActionIds.contains(foreign.id) && fm.fileExists(atPath: foreignFile.path),
             "Do not acknowledge an operation for another Mac")
    let otherRoot = tmp.appendingPathComponent("other-profile")
    let otherApp = OddotStore(dataFolder: otherRoot.appendingPathComponent("desktop"))
    let otherMemories = MemoryStore(folder: otherRoot.appendingPathComponent("memory"))
    assertOK(otherApp.persist(JournalTodo(id: foreign.todoId, text: "Other Mac")), "Save other Mac to-do")
    let otherBridge = OddotWatchSync(stateRoot: otherRoot.appendingPathComponent("watch"), homeURL: home)
    otherBridge.config.customDocumentsPath = watchDocs.path
    assertOK(otherBridge.ingestWatchTodoActions(app: otherApp, memories: otherMemories) == 1,
             "The owning Mac must still be able to apply the operation")
    assertOK(otherApp.desk.todos.first?.finished != nil && !fm.fileExists(atPath: foreignFile.path),
             "Only the owning Mac can retire the operation")
    assertOK(snap2.completedTodayCount >= 1, "Snapshot completedTodayCount must increment")
    assertOK(!fm.fileExists(atPath: bridge.todoActionsURL.appendingPathComponent("\(action1.id.uuidString).json").path), "Processed action file should be cleaned up")

    // 3. Replay duplicate action1 -> idempotent (0 applied)
    try encoder.encode(action1).write(to: bridge.todoActionsURL.appendingPathComponent("\(action1.id.uuidString).json"))
    let replayApplied = bridge.syncNow(app: app, memories: memories, forceExport: false)
    assertOK(replayApplied == 0, "Replayed Watch action must be ignored idempotently")

    // 4. Write a synthetic Watch audio sidecar and verify recording stats aggregation
    let dayDir = bridge.recordingsURL.appendingPathComponent("2026-12-27", isDirectory: true)
    try fm.createDirectory(at: dayDir, withIntermediateDirectories: true)
    let manifest = WatchSyncedAudioManifest(
        version: 1,
        source: "oddot-watch",
        sessionId: "s1",
        clipIndex: 1,
        audioFile: "19-00-00.m4a",
        startedAtMs: 1_766_833_200_000,
        endedAtMs: 1_766_836_800_000,
        audioDurationSec: 360.0,
        filter: WatchSyncedAudioFilterStats(
            mode: "all_clear_speech",
            sensitivity: "standard",
            sampleRate: 16000,
            codec: "aac",
            monitoredDurationSec: 3600.0,
            keptDurationSec: 360.0,
            rejectedSilenceSec: 2800.0,
            rejectedNoiseSec: 440.0,
            interruptionCount: 1,
            routeChangeCount: 2
        )
    )
    try encoder.encode(manifest).write(to: dayDir.appendingPathComponent("19-00-00.oddot-audio.json"))
    bridge.syncNow(app: app, memories: memories, forceExport: false)
    assertOK(bridge.recordingStats.clipCount == 1, "Expected 1 Watch clip")
    assertOK(bridge.recordingStats.savedPercent == 90, "Expected 90% audio savings, got \(bridge.recordingStats.savedPercent)")
    assertOK(bridge.recordingStats.interruptionRecoveries == 3, "Expected 3 interruption/route recoveries")

    print("PASS Mac OddotWatchSync bidirectional todo + privacy + stats checks")

    #if WATCH_SHARED_INTEROP
    if let source = ProcessInfo.processInfo.environment["WATCH_AUDIO_FIXTURE_DIR"] {
        let pairs = bridge.recordingsURL.appendingPathComponent("Synthetic")
        try fm.copyItem(at: URL(fileURLWithPath: source), to: pairs)
        let files = fm.enumerator(at: pairs, includingPropertiesForKeys: nil)
        var seconds = 0.0
        var count = 0
        while let url = files?.nextObject() as? URL {
            guard url.pathExtension == "m4a" else { continue }
            let audio = try AVAudioFile(forReading: url)
            let manifest = try decoder.decode(WatchSyncedAudioManifest.self, from: Data(contentsOf: WatchSyncContract.sidecarURL(forAudioURL: url)))
            let actual = Double(audio.length) / audio.fileFormat.sampleRate
            assertOK(manifest.audioFile == url.lastPathComponent && abs(actual - manifest.audioDurationSec) < 0.2,
                     "AAC duration or sidecar mismatch")
            seconds += manifest.audioDurationSec
            count += 1
        }
        bridge.syncNow(app: app, memories: memories)
        assertOK(count == 2 && bridge.recordingStats.clipCount == 3 &&
                 abs(bridge.recordingStats.keptSeconds - seconds - 360.0) < 0.01, "Mac failed to ingest real Watch sidecars")
        print("PASS Mac opened both real Watch-core AACs and verified durations, sidecar names and aggregate stats")
    }

    // Exercise the actual Watch engine against the actual Mac bridge, in an isolated directory.
    let firstCache = tmp.appendingPathComponent("watch-a")
    let secondCache = tmp.appendingPathComponent("watch-b")
    let offline = tmp.appendingPathComponent("offline")
    let a = WatchTodoSyncEngine(documentsURL: watchDocs, localCacheDirectory: firstCache, deviceId: "watch-a")
    let b = WatchTodoSyncEngine(documentsURL: watchDocs, localCacheDirectory: secondCache, deviceId: "watch-b")
    assertOK(a.refresh().openItems.contains { $0.id == futureTodo.id }, "A did not receive Mac snapshot")
    assertOK(b.refresh().openItems.contains { $0.id == futureTodo.id }, "B did not receive Mac snapshot")
    a.useDocuments(at: offline)
    let when = Date(timeIntervalSince1970: floor(now.timeIntervalSince1970) - 10)
    let delayed = a.toggleCompletion(todoId: futureTodo.id, completed: true, at: when).action
    let repeated = a.toggleCompletion(todoId: futureTodo.id, completed: true, at: when).action
    assertOK(delayed.id == repeated.id, "Retry must reuse the original UUID")
    let first = b.toggleCompletion(todoId: futureTodo.id, completed: true, at: when.addingTimeInterval(0.21)).action
    let undo = b.toggleCompletion(todoId: futureTodo.id, completed: false, at: when.addingTimeInterval(0.28)).action
    // iCloud may create another copy of the same operation in a conflict file.
    try WatchSyncJSON.encoder().encode(first).write(to: bridge.todoActionsURL.appendingPathComponent("conflict.json"))
    assertOK(bridge.syncNow(app: app, memories: memories, forceExport: false) == 2, "Duplicate id in one batch")
    assertOK(app.desk.todos.first { $0.id == futureTodo.id }?.finished == nil, "Same-second undo lost")
    assertOK(b.refresh().pendingActions.isEmpty, "B missing ACKs")
    let restarted = OddotWatchSync(stateRoot: bridge.stateRoot, homeURL: home, fileManager: fm)
    let resumed = WatchTodoSyncEngine(documentsURL: watchDocs, localCacheDirectory: firstCache, deviceId: "watch-a")
    assertOK(resumed.refresh().pendingActions.first?.id == delayed.id, "Lost offline action across restart")
    assertOK(restarted.syncNow(app: app, memories: memories, forceExport: false) == 0, "Late stale action overwrote B")
    assertOK(resumed.refresh().pendingActions.isEmpty, "Skipped stale action was not acknowledged")
    assertOK(app.desk.todos.first { $0.id == futureTodo.id }?.finished == nil, "Late action changed Mac")
    try WatchSyncJSON.encoder().encode(undo).write(to: restarted.todoActionsURL.appendingPathComponent("retry.json"))
    assertOK(restarted.syncNow(app: app, memories: memories, forceExport: false) == 0, "Restart replay")
    print("PASS Two Watch clients, offline restart, duplicate UUID, same-second undo, delayed delivery, ACKs")

    // Keep the operation until durable receipt storage succeeds.
    let blocked = tmp.appendingPathComponent("blocked-ledger")
    try Data([0]).write(to: blocked)
    let broken = OddotWatchSync(stateRoot: blocked, homeURL: home)
    broken.config.customDocumentsPath = watchDocs.path
    let retry = resumed.toggleCompletion(todoId: futureTodo.id, completed: true).action
    assertOK(broken.syncNow(app: app, memories: memories) == 0 && broken.lastError != nil, "Unexpected durable ACK")
    let retryURL = restarted.todoActionsURL.appendingPathComponent("\(retry.id.uuidString).json")
    assertOK(fm.fileExists(atPath: retryURL.path), "Lost action during receipt failure")
    assertOK(!resumed.refresh().pendingActions.isEmpty, "Premature ACK")
    _ = restarted.syncNow(app: app, memories: memories)
    assertOK(resumed.refresh().pendingActions.isEmpty, "Retry after ledger failure did not recover")
    print("PASS Durable receipt failure, retained action and successful retry")

    if let path = ProcessInfo.processInfo.environment["WATCH_EXCHANGE_ROOT"] {
        let exchange = URL(fileURLWithPath: path, isDirectory: true)
        let test = JournalTodo(text: "测试待办 · 联调 72", due: now.addingTimeInterval(-45), created: now)
        assertOK(app.persist(test), "Simulator task save")
        restarted.syncNow(app: app, memories: memories)
        try fm.copyItem(at: restarted.todoSnapshotURL, to: exchange.appendingPathComponent("initial.json"))
        try Data(test.id.uuidString.utf8).write(to: exchange.appendingPathComponent("ready"), options: .atomic)
        let actionFile = exchange.appendingPathComponent("action.json")
        let limit = Date().addingTimeInterval(75)
        while !fm.fileExists(atPath: actionFile.path) && Date() < limit { Thread.sleep(forTimeInterval: 0.15) }
        let actual = try decoder.decode(WatchSyncedTodoAction.self, from: Data(contentsOf: actionFile))
        assertOK(actual.todoId == test.id && actual.completed && actual.actedAtMs != nil, "Watch action payload")
        try fm.copyItem(at: actionFile, to: restarted.todoActionsURL.appendingPathComponent("\(actual.id).json"))
        assertOK(restarted.syncNow(app: app, memories: memories) == 1, "Simulator action not applied")
        assertOK(app.desk.todos.first { $0.id == test.id }?.finished != nil, "Simulator mutation missing")
        let receipt = try Data(contentsOf: restarted.todoSnapshotURL)
        let refreshed = try decoder.decode(WatchSyncedTodoSnapshot.self, from: receipt)
        assertOK(refreshed.acknowledgedActionIds.contains(actual.id), "Simulator ACK missing")
        try receipt.write(to: exchange.appendingPathComponent("ack.json"), options: .atomic)
        print("PASS Mac exported, accepted Watch simulator mutation, persisted completion and emitted ACK")
    }
    #endif
}

@main
struct WatchMacSyncChecksMain {
    @MainActor static func main() {
        do {
            try runMacWatchSyncChecks()
        } catch {
            fputs("ERROR: \(error)\n", stderr)
            exit(1)
        }
    }
}
