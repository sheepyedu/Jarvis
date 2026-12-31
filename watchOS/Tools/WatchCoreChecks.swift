import AVFoundation
import Foundation

// MARK: - Deterministic Synthetic Signal Generators & Mock ML Classifier

private func makeSilence(seconds: Double, sampleRate: Double = 16_000) -> [Float] {
    [Float](repeating: 0, count: Int((seconds * sampleRate).rounded()))
}

/// Generates realistic syllabically-modulated harmonic voiced speech
/// (F0 = 155 Hz + formants at 620 Hz, 1480 Hz, 2450 Hz, 4.5 Hz syllabic envelope).
private func makeSyntheticSpeech(seconds: Double, sampleRate: Double = 16_000, amplitude: Float = 0.22) -> [Float] {
    let n = Int((seconds * sampleRate).rounded())
    var out = [Float](repeating: 0, count: n)
    for i in 0..<n {
        let t = Double(i) / sampleRate
        // 4.5 Hz syllabic amplitude modulation (mimics natural consonant-vowel bursts)
        let syllabic = 0.35 + 0.65 * pow(max(0.0, sin(2.0 * .pi * 4.5 * t)), 1.5)
        // Slight F0 intonation drift
        let f0 = 155.0 + 18.0 * sin(2.0 * .pi * 1.1 * t)
        let harmonic =
            0.40 * sin(2.0 * .pi * (f0 * 2.0) * t) +
            0.35 * sin(2.0 * .pi * (f0 * 4.0) * t) +
            0.22 * sin(2.0 * .pi * (f0 * 9.0) * t) +
            0.12 * sin(2.0 * .pi * (f0 * 15.0) * t)
        out[i] = amplitude * Float(syllabic * harmonic)
    }
    return out
}

/// Generates broadband white noise (high spectral flatness, non-harmonic).
private func makeWhiteNoise(seconds: Double, sampleRate: Double = 16_000, amplitude: Float = 0.14) -> [Float] {
    let n = Int((seconds * sampleRate).rounded())
    var out = [Float](repeating: 0, count: n)
    var seed: UInt64 = 0x9E3779B97F4A7C15
    for i in 0..<n {
        seed = seed &* 6364136223846793005 &+ 1442695040888963407
        let u = Float(Int32(bitPattern: UInt32(truncatingIfNeeded: seed >> 32))) / Float(Int32.max)
        out[i] = u * amplitude
    }
    return out
}

/// Generates sub-80Hz wrist-bump / wind rumble (rejected by 80Hz Butterworth HPF).
private func makeLowRumble(seconds: Double, sampleRate: Double = 16_000, amplitude: Float = 0.45) -> [Float] {
    let n = Int((seconds * sampleRate).rounded())
    var out = [Float](repeating: 0, count: n)
    for i in 0..<n {
        let t = Double(i) / sampleRate
        out[i] = amplitude * Float(sin(2.0 * .pi * 35.0 * t))
    }
    return out
}

/// Generates high-frequency keyboard click/hiss noise (5.5 kHz - 6.8 kHz, outside core speech band).
private func makeHighFreqClicks(seconds: Double, sampleRate: Double = 16_000, amplitude: Float = 0.18) -> [Float] {
    let n = Int((seconds * sampleRate).rounded())
    var out = [Float](repeating: 0, count: n)
    for i in 0..<n {
        let t = Double(i) / sampleRate
        let clickEnv = (Int(t * 1000) % 250) < 25 ? 1.0 : 0.05
        out[i] = amplitude * Float(clickEnv * (0.6 * sin(2.0 * .pi * 5600.0 * t) + 0.4 * sin(2.0 * .pi * 6700.0 * t)))
    }
    return out
}

private final class ScriptedSpeechClassifier: SpeechClassificationProvider {
    var isAvailable: Bool = true
    var latestScore: SpeechClassificationScore?
    var scoreProvider: ((Int64) -> SpeechClassificationScore)?

    func feed(samples: [Float], samplePosition: AVAudioFramePosition, wallClockMs: Int64) {
        if let scoreProvider {
            latestScore = scoreProvider(wallClockMs)
        }
    }

    func reset() {
        latestScore = nil
    }
}

private func assertCheck(_ condition: @autoclosure () -> Bool, _ message: String) {
    if !condition() {
        fputs("FAIL: \(message)\n", stderr)
        exit(1)
    }
}

// MARK: - Test 1: Pre-Roll Ring Buffer

private func testPreRollBuffer() {
    let ring = PreRollRingBuffer(seconds: 1.0, sampleRate: 100) // capacity = 100 samples
    let part1 = (0..<60).map { Float($0) }
    let part2 = (60..<130).map { Float($0) } // wraps around, should keep 30..<130
    ring.append(part1, endWallMs: 10_600)
    ring.append(part2, endWallMs: 11_300)
    let drained = ring.drain()
    assertCheck(drained.samples.count == 100, "PreRoll count should be 100, got \(drained.samples.count)")
    assertCheck(drained.samples.first == 30.0 && drained.samples.last == 129.0, "PreRoll wrap order mismatch")
    assertCheck(drained.startWallMs == 10_300, "PreRoll startWallMs expected 10300, got \(drained.startWallMs)")
    assertCheck(ring.count == 0, "PreRoll must be empty after drain")
    print("PASS testPreRollBuffer")
}

// MARK: - Test 2: Speech vs Silence/Noise/Media Gating & Exact Timeline Sidecar

private func testSpeechVsNoiseAndTimeline() throws {
    let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("jarvis-watch-test-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: tmp) }

    let t0Ms: Int64 = 1_766_830_000_000 // Fixed reference wall clock
    let mockML = ScriptedSpeechClassifier()
    mockML.scoreProvider = { wallMs in
        let sec = Double(wallMs - t0Ms) / 1000.0
        // Speech active in [15..21], [24..28], and [46..52]
        if (sec >= 15.0 && sec <= 21.2) || (sec >= 24.0 && sec <= 28.2) || (sec >= 46.0 && sec <= 52.2) {
            return SpeechClassificationScore(speechScore: 0.91, noiseScore: 0.04, topLabel: "speech", timestampMs: wallMs)
        }
        // TV/Music plays loudly in [29..42] -> must be vetoed!
        if sec >= 29.0 && sec <= 42.0 {
            return SpeechClassificationScore(speechScore: 0.06, noiseScore: 0.92, topLabel: "music", timestampMs: wallMs)
        }
        return SpeechClassificationScore(speechScore: 0.02, noiseScore: 0.85, topLabel: "silence", timestampMs: wallMs)
    }

    var cfg = WatchRecorderConfig()
    cfg.preRollSeconds = 2.0
    cfg.hangoverSeconds = 3.5
    cfg.clipCloseSilenceSeconds = 10.0
    cfg.minConfirmedSpeechSeconds = 0.8

    let engine = SpeechGateEngine(config: cfg, stagingDirectory: tmp, classifier: mockML)
    var finalizedClips: [FinalizedWatchClip] = []
    engine.onClipFinalized = { finalizedClips.append($0) }
    engine.startSession(sessionId: "test-session-1")

    // Build 60-second realistic audio stream fed in 0.2s chunks
    var cursorSec = 0.0
    func feed(_ pcm: [Float]) {
        let chunk = 3200 // 0.2s @ 16kHz
        var pos = 0
        while pos < pcm.count {
            let end = min(pcm.count, pos + chunk)
            let slice = Array(pcm[pos..<end])
            cursorSec += Double(slice.count) / 16_000.0
            let wallEnd = t0Ms + Int64((cursorSec * 1000.0).rounded())
            engine.process(samples: slice, endWallMs: wallEnd)
            pos = end
        }
    }

    feed(makeSilence(seconds: 6.0))          // 0..6s: quiet
    feed(makeLowRumble(seconds: 3.0))        // 6..9s: wrist bump / wind rumble (<80Hz)
    feed(makeWhiteNoise(seconds: 3.0))       // 9..12s: broadband noise
    feed(makeHighFreqClicks(seconds: 3.0))   // 12..15s: keyboard typing clicks
    feed(makeSyntheticSpeech(seconds: 6.0))  // 15..21s: Conversation part A
    feed(makeSilence(seconds: 3.0))          // 21..24s: natural pause (< 3.5s hangover -> merged!)
    feed(makeSyntheticSpeech(seconds: 4.0))  // 24..28s: Conversation part B
    feed(makeSilence(seconds: 1.0))          // 28..29s: tail
    feed(makeSyntheticSpeech(seconds: 13.0)) // 29..42s: harmonic audio BUT ML classifies as music/TV -> VETOED!
    feed(makeSilence(seconds: 2.0))          // 42..44s: silence
    feed(makeHighFreqClicks(seconds: 0.2))   // 44..44.2s: short knock -> rejected
    feed(makeSilence(seconds: 1.8))          // 44.2..46s: silence
    feed(makeSyntheticSpeech(seconds: 6.0))  // 46..52s: Solo voice memo
    feed(makeSilence(seconds: 8.0))          // 52..60s: silence

    engine.stopSession(at: t0Ms + 60_000)

    let snap = engine.snapshot()
    assertCheck(finalizedClips.count == 2, "Expected exactly 2 speech clips, got \(finalizedClips.count)")
    assertCheck(snap.savedRatio >= 0.45, "Expected >= 45% audio savings, got \(snap.savedRatio)")

    for (idx, clip) in finalizedClips.enumerated() {
        assertCheck(AACClipWriter.isValidM4AContainer(at: clip.audioURL), "Clip \(idx) must be valid M4A")
        assertCheck(FileManager.default.fileExists(atPath: clip.manifestURL.path), "Clip \(idx) sidecar missing")
        let decoded = try WatchSyncJSON.decoder().decode(
            WatchAudioManifest.self,
            from: Data(contentsOf: clip.manifestURL)
        )
        assertCheck(decoded.audioDurationSec > 4.0, "Clip \(idx) duration unexpectedly short: \(decoded.audioDurationSec)")
        assertCheck(!decoded.segments.isEmpty, "Clip \(idx) segments must not be empty")
    }

    // Verify pre-roll captured start of speech #1 (speech began at t0 + 15s, pre-roll = 2s -> ~t0 + 13s)
    let clip1 = finalizedClips[0].manifest
    assertCheck(
        clip1.startedAtMs <= t0Ms + 14_000 && clip1.startedAtMs >= t0Ms + 12_500,
        "Pre-roll start mismatch: offset = \(Double(clip1.startedAtMs - t0Ms) / 1000.0)s"
    )
    // Verify clip #2 captured the solo voice memo around t0 + 44..46s
    let clip2 = finalizedClips[1].manifest
    assertCheck(
        clip2.startedAtMs >= t0Ms + 43_000 && clip2.startedAtMs <= t0Ms + 46_500,
        "Clip 2 start mismatch: offset = \(Double(clip2.startedAtMs - t0Ms) / 1000.0)s"
    )
    // Verify piecewise wall-clock timeline mapping
    let mappedMs = clip2.wallClockMs(forAudioOffset: 2.0)
    assertCheck(
        abs(mappedMs - (clip2.startedAtMs + 2_000)) < 1_000,
        "Timeline offset mapping out of bounds: \(mappedMs)"
    )

    print("PASS testSpeechVsNoiseAndTimeline (clips=\(finalizedClips.count), saved=\(Int((snap.savedRatio * 100).rounded()))%)")
}

// MARK: - Test 3: Interruption & Route Change Resilience

private func testInterruptionAndRouteResilience() throws {
    let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("jarvis-watch-int-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: tmp) }

    let t0Ms: Int64 = 1_766_840_000_000
    let engine = SpeechGateEngine(stagingDirectory: tmp, classifier: nil) // DSP-only fallback mode
    var finalizedClips: [FinalizedWatchClip] = []
    engine.onClipFinalized = { finalizedClips.append($0) }
    engine.startSession(sessionId: "test-resilience")

    // Feed 3s of speech -> mid-speech phone call interruption!
    engine.process(samples: makeSyntheticSpeech(seconds: 3.0), endWallMs: t0Ms + 3_000)
    engine.markInterruptionBegan(at: t0Ms + 3_000)
    assertCheck(engine.snapshot().activity == .interruptedRecovering, "Must enter interruptedRecovering state")
    assertCheck(finalizedClips.count == 1, "In-progress speech must be atomically sealed on interruption")
    assertCheck(AACClipWriter.isValidM4AContainer(at: finalizedClips[0].audioURL), "Clip sealed on interruption must be valid M4A")

    // Samples arriving while interrupted are ignored safely
    engine.process(samples: makeSyntheticSpeech(seconds: 2.0), endWallMs: t0Ms + 5_000)

    // Interruption ends -> auto-resumes!
    engine.markInterruptionEndedAndResumed()
    assertCheck(engine.snapshot().activity == .monitoringSilence, "Must return to monitoring after resume")
    engine.process(samples: makeSyntheticSpeech(seconds: 3.0), endWallMs: t0Ms + 8_000)

    // Bluetooth route change mid-recording -> seals safely & continues!
    engine.markRouteChanged(at: t0Ms + 8_000)
    assertCheck(finalizedClips.count == 2, "Speech before route change must be sealed cleanly")

    engine.process(samples: makeSyntheticSpeech(seconds: 3.0), endWallMs: t0Ms + 11_000)
    engine.stopSession(at: t0Ms + 11_000)

    assertCheck(finalizedClips.count == 3, "Expected all 3 clips preserved across interruption + route change, got \(finalizedClips.count)")
    assertCheck(engine.snapshot().interruptionCount == 1, "Interruption count mismatch")
    assertCheck(engine.snapshot().routeChangeCount == 1, "Route change count mismatch")
    assertCheck(finalizedClips.reduce(0) { $0 + $1.manifest.filter.interruptionCount + $1.manifest.filter.routeChangeCount } == 2,
                "Cumulative interruption statistics double-counted")
    for clip in finalizedClips {
        assertCheck(AACClipWriter.isValidM4AContainer(at: clip.audioURL), "Every clip must have intact MP4 atoms")
    }
    print("PASS testInterruptionAndRouteResilience (clips=3, int=1, route=1)")
}

// MARK: - Test 4: Conflict-Free Bidirectional Todo Sync

private func testTodoSyncRoundTrip() throws {
    let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("jarvis-watch-todo-\(UUID().uuidString)", isDirectory: true)
    let docs = tmp.appendingPathComponent("Documents", isDirectory: true)
    let cache = tmp.appendingPathComponent("Cache", isDirectory: true)
    try FileManager.default.createDirectory(at: WatchSyncContract.todosURL(in: docs), withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: tmp) }

    let now = Calendar.current.startOfDay(for: Date()).addingTimeInterval(12 * 3600)
    let id1 = UUID()
    let id2 = UUID()
    let id3 = UUID()
    let snapshot1 = WatchTodoSnapshot(
        updatedAt: now,
        sourceHost: "Test-Mac",
        includesPrivate: false,
        completedTodayCount: 1,
        openCount: 3,
        todayOrOverdueCount: 2,
        items: [
            WatchTodoItem(id: id1, title: "提交周报", dueAt: now.addingTimeInterval(-3600), priority: true, createdAt: now.addingTimeInterval(-7200), sourceLabel: "飞书"),
            WatchTodoItem(id: id2, title: "评审 Watch 录音方案", dueAt: now.addingTimeInterval(1800), priority: false, createdAt: now.addingTimeInterval(-3600)),
            WatchTodoItem(id: id3, title: "下周技术分享", dueAt: now.addingTimeInterval(86400 * 3), priority: false, createdAt: now),
        ]
    )
    // A snapshot written before task categories were retired must still load.
    let oldItem = Data("""
        {"id":"\(id1.uuidString)","title":"提交周报","priority":true,"createdAt":"2026-01-01T10:00:00Z",
         "sourceLabel":"飞书","domain":"work","hasCompletionProposal":false}
        """.utf8)
    let restored = try WatchSyncJSON.decoder().decode(WatchTodoItem.self, from: oldItem)
    assertCheck(restored.id == id1 && restored.priority && restored.sourceLabel == "飞书", "Legacy task metadata retained")
    let encoded = try WatchSyncJSON.encoder().encode(restored)
    let fields = try JSONSerialization.jsonObject(with: encoded) as? [String: Any]
    assertCheck(fields?["domain"] == nil, "Retired task domain must not be written")
    try WatchSyncJSON.encoder().encode(snapshot1).write(to: WatchSyncContract.todoSnapshotURL(in: docs), options: .atomic)

    let watchSync = WatchTodoSyncEngine(documentsURL: docs, localCacheDirectory: cache, deviceId: "watch-test-1")
    let s1 = watchSync.refresh(now: now)
    assertCheck(s1.openItems.count == 3, "Expected 3 open items, got \(s1.openItems.count)")
    assertCheck(s1.todayOrOverdueItems.count == 2, "Expected 2 today/overdue items, got \(s1.todayOrOverdueItems.count)")
    assertCheck(s1.completedTodayCount == 1, "Expected 1 completed today")

    // Watch marks id1 complete -> immediate optimistic update + append-only action file
    let (action, s2) = watchSync.toggleCompletion(todoId: id1, completed: true, at: now.addingTimeInterval(10))
    assertCheck(s2.openItems.count == 2, "Optimistic open count should drop to 2")
    assertCheck(s2.todayOrOverdueItems.count == 1, "Optimistic today count should drop to 1")
    assertCheck(s2.completedTodayCount == 2, "Optimistic completedToday should increase to 2")
    assertCheck(s2.pendingActions.count == 1, "Should have 1 pending action")

    let actionFile = WatchSyncContract.todoActionsURL(in: docs).appendingPathComponent("\(action.id.uuidString).json")
    assertCheck(FileManager.default.fileExists(atPath: actionFile.path), "Append-only action file must exist in iCloud container")

    // Simulate Mac acknowledging action & writing refreshed snapshot
    let snapshot2 = WatchTodoSnapshot(
        updatedAt: now.addingTimeInterval(20),
        sourceHost: "Test-Mac",
        includesPrivate: false,
        completedTodayCount: 2,
        openCount: 2,
        todayOrOverdueCount: 1,
        items: [
            WatchTodoItem(id: id2, title: "评审 Watch 录音方案", dueAt: now.addingTimeInterval(1800), priority: false, createdAt: now.addingTimeInterval(-3600)),
            WatchTodoItem(id: id3, title: "下周技术分享", dueAt: now.addingTimeInterval(86400 * 3), priority: false, createdAt: now),
        ],
        acknowledgedActionIds: [action.id]
    )
    try WatchSyncJSON.encoder().encode(snapshot2).write(to: WatchSyncContract.todoSnapshotURL(in: docs), options: .atomic)

    let s3 = watchSync.refresh(now: now.addingTimeInterval(25))
    assertCheck(s3.pendingActions.isEmpty, "Acknowledged Watch action must be reconciled & cleared")
    assertCheck(s3.openItems.count == 2 && s3.completedTodayCount == 2, "Post-ack state mismatch")
    print("PASS testTodoSyncRoundTrip")
}

private func testColdCacheAndRefresh() throws {
    let fm = FileManager.default
    let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let docs = dir.appendingPathComponent("cloud")
    let cache = dir.appendingPathComponent("cache")
    try fm.createDirectory(at: WatchSyncContract.todosURL(in: docs), withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: dir) }
    let file = WatchSyncContract.todoSnapshotURL(in: docs)
    let t = Date(timeIntervalSince1970: 1_700_006_400)
    let task = WatchTodoItem(id: UUID(), title: "Synthetic", dueAt: t)
    let snapshot = WatchTodoSnapshot(updatedAt: t, completedTodayCount: 0, openCount: 1,
                                     todayOrOverdueCount: 1, items: [task])
    try WatchSyncJSON.encoder().encode(snapshot).write(to: file, options: .atomic)
    func make() -> WatchTodoSyncEngine {
        WatchTodoSyncEngine(documentsURL: docs, localCacheDirectory: cache, deviceId: "synthetic")
    }
    let first = make()
    _ = first.refresh(now: t)
    let cached = cache.appendingPathComponent("cached-snapshot-v1.json")
    let marker = Date(timeIntervalSince1970: 1_699_999_999)
    try fm.setAttributes([.modificationDate: marker], ofItemAtPath: cached.path)
    _ = first.refresh(now: t)
    let mtime = try fm.attributesOfItem(atPath: cached.path)[.modificationDate] as? Date
    assertCheck(mtime == marker, "Unchanged cloud snapshot rewrote the local cache")
    let done = first.toggleCompletion(todoId: task.id, completed: true, at: t)
    try fm.removeItem(at: file)
    let offline = make().currentState(now: t)
    assertCheck(offline.snapshot != nil && offline.openItems.isEmpty && offline.pendingActions.map(\.id) == [done.action.id],
                "Cold launch failed to restore optimistic completion before the first cloud read")
    let acked = WatchTodoSnapshot(updatedAt: t.addingTimeInterval(1), completedTodayCount: 0, openCount: 1,
                                   todayOrOverdueCount: 1, items: [task], acknowledgedActionIds: [done.action.id])
    // Simulate interruption between persisting the new snapshot and the shorter queue.
    try WatchSyncJSON.encoder().encode(acked).write(to: cached, options: .atomic)
    let afterCrash = make().currentState(now: t)
    assertCheck(afterCrash.pendingActions.isEmpty && afterCrash.openItems.count == 1, "Cold start ignored a stored ACK")
    try Data(repeating: 32, count: 2_000_001).write(to: file)
    assertCheck(WatchTodoSyncEngine.readSnapshot(at: file) == nil, "Widget accepted oversized data")
    let duplicate = WatchTodoSnapshot(updatedAt: t, completedTodayCount: 0, openCount: 2,
                                      todayOrOverdueCount: 2, items: [task, task])
    try WatchSyncJSON.encoder().encode(duplicate).write(to: file, options: .atomic)
    assertCheck(WatchTodoSyncEngine.readSnapshot(at: file) == nil, "Widget accepted duplicate identifiers")
    var gate = WatchRefreshGate()
    assertCheck(gate.request(), "First refresh should proceed")
    for _ in 0..<100 { assertCheck(!gate.request(), "Started overlapping reads") }
    assertCheck(gate.finish(), "Lost refresh event while reading")
    assertCheck(!gate.request(), "Started another read during catch-up")
    assertCheck(gate.finish(), "Lost refresh event during catch-up")
    assertCheck(!gate.finish() && !gate.busy, "More than one follow-up per burst")
    print("PASS Cold cache, pending overlay, ACK crash recovery, no-op refresh, widget checks and coalesced bursts")
}

private func testRoutesAndOfflineRecovery() throws {
    let routes: [(String, WatchRoute)] = [
        ("record", .record), ("record/start", .start), ("record/stop", .stop), ("record/toggle", .toggle),
        ("todos", .todos), ("settings", .settings), ("guide", .guide)
    ]
    for scheme in ["jarvispulse", "jarviswatch"] {
        for (path, expected) in routes {
            assertCheck(WatchRoute(URL(string: "\(scheme)://\(path)")!) == expected, "Route mismatch: \(path)")
        }
    }
    for invalid in ["https://record/start", "jarvispulse://record/restart", "jarviswatch://record/start/foo",
                    "jarviswatch://record/start?unexpected=1", "jarvispulse://record/no-stop"] {
        assertCheck(WatchRoute(URL(string: invalid)!) == nil, "Unexpected microphone route: \(invalid)")
    }
    let fm = FileManager.default
    let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let docs = dir.appendingPathComponent("cloud")
    let cache = dir.appendingPathComponent("cache")
    let offline = dir.appendingPathComponent("offline")
    try fm.createDirectory(at: WatchSyncContract.todosURL(in: docs), withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: dir) }
    let day = Date(timeIntervalSince1970: 1_700_006_400)
    var utc = Calendar(identifier: .gregorian)
    utc.timeZone = TimeZone(secondsFromGMT: 0)!
    let task = WatchTodoItem(id: UUID(), title: "Synthetic", dueAt: day.addingTimeInterval(100))
    func write(_ date: Date, ids: [UUID] = [], version: Int = 1) throws {
        let snapshot = WatchTodoSnapshot(version: version, updatedAt: date, completedTodayCount: 2, openCount: 1,
                                         todayOrOverdueCount: 1, items: [task], acknowledgedActionIds: ids)
        try WatchSyncJSON.encoder().encode(snapshot).write(to: WatchSyncContract.todoSnapshotURL(in: docs), options: .atomic)
    }
    try write(day)
    let a = WatchTodoSyncEngine(documentsURL: docs, localCacheDirectory: cache, deviceId: "synthetic")
    assertCheck(a.refresh(now: day, calendar: utc).todayOrOverdueItems.count == 1, "Injected calendar not honored")
    a.useDocuments(at: offline)
    let complete = a.toggleCompletion(todoId: task.id, completed: true, at: day)
    let tomorrow = day.addingTimeInterval(86400)
    assertCheck(a.currentState(now: tomorrow, calendar: utc).completedTodayCount == 0, "Midnight count not reset")
    let undo = a.toggleCompletion(todoId: task.id, completed: false, at: day)
    assertCheck(undo.action.timestamp > complete.action.timestamp, "Same-instant order lost")
    let b = WatchTodoSyncEngine(documentsURL: docs, localCacheDirectory: cache, deviceId: "synthetic")
    try write(day.addingTimeInterval(3*86400))
    assertCheck(b.refresh().pendingActions.count == 2, "Dropped actions after >48h offline")
    try write(day.addingTimeInterval(4*86400), ids: [undo.action.id])
    assertCheck(b.refresh().pendingActions.isEmpty, "Superseded intent reappeared")
    try write(day)
    assertCheck(b.refresh().lastSyncedAt == day.addingTimeInterval(4*86400), "Stale snapshot overwrote the cache")
    try write(day.addingTimeInterval(5*86400), version: 99)
    assertCheck(b.refresh().lastSyncedAt == day.addingTimeInterval(4*86400), "Unsupported schema accepted")
    try Data("bad json".utf8).write(to: WatchSyncContract.todoSnapshotURL(in: docs))
    assertCheck(b.refresh().openItems.map(\.id) == [task.id], "Corrupt snapshot erased local data")
    print("PASS Routes (14 valid, 5 rejected), 72h offline recovery, midnight, late/partial ACK, malformed/stale snapshots")
}

private func testAudioFaults() throws {
    let fm = FileManager.default
    let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try fm.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: dir) }
    let staging = dir.appendingPathComponent("Staging")
    let pending = dir.appendingPathComponent("Pending")
    let cloud = dir.appendingPathComponent("Cloud")
    let failed = SpeechGateEngine(stagingDirectory: staging, writerFactory: { _ in throw CocoaError(.fileWriteOutOfSpace) })
    var problems = 0
    failed.onWriteFailure = { problems += 1 }
    let pcm = makeSyntheticSpeech(seconds: 3)
    let instant: Int64 = 1_766_840_000_000
    failed.startSession()
    failed.process(samples: pcm, endWallMs: instant)
    failed.stopSession()
    assertCheck(problems == 1 && failed.snapshot().clipsFinalized == 0, "Storage failure notification or false success")
    let engine = SpeechGateEngine(stagingDirectory: staging)
    var clips = [FinalizedWatchClip]()
    engine.onClipFinalized = { clips.append($0) }
    for i in 1...2 {
        engine.startSession(sessionId: "watch-\(i)")
        engine.process(samples: pcm, endWallMs: instant)
        engine.stopSession()
    }
    assertCheck(clips.count == 2 && clips[0].audioURL != clips[1].audioURL, "Colliding simultaneous recordings")
    try Data([1]).write(to: cloud)
    var paths = Set<URL>()
    for (index, clip) in clips.enumerated() {
        let parked = try WatchClipTransfer.publish(clip.audioURL, into: pending, preferredStem: "offline-\(index)")
        assertCheck((try? WatchClipTransfer.upload(parked, to: cloud)) == nil, "Unexpected offline success")
        assertCheck(AACClipWriter.isValidM4AContainer(at: parked) &&
                    fm.fileExists(atPath: WatchSyncContract.sidecarURL(forAudioURL: parked).path), "Source pair lost during upload failure")
    }
    try fm.removeItem(at: cloud)
    for index in 0...1 {
        let parked = pending.appendingPathComponent("offline-\(index).m4a")
        let dest = try WatchClipTransfer.upload(parked, to: cloud)
        let sidecar = try Data(contentsOf: WatchSyncContract.sidecarURL(forAudioURL: dest))
        let manifest = try WatchSyncJSON.decoder().decode(WatchAudioManifest.self, from: sidecar)
        assertCheck(manifest.audioFile == dest.lastPathComponent && manifest.segments == clips[index].manifest.segments,
                    "Rewritten manifest lost timeline")
        assertCheck(AACClipWriter.isValidM4AContainer(at: dest) && !fm.fileExists(atPath: parked.path), "Transfer failed")
        paths.insert(dest)
    }
    assertCheck(paths.count == 2, "Overwrote recording made in the same second")
    if let destination = ProcessInfo.processInfo.environment["WATCH_AUDIO_FIXTURE_DIR"] {
        try fm.copyItem(at: WatchSyncContract.recordingsURL(in: cloud), to: URL(fileURLWithPath: destination))
    }
    let bad = dir.appendingPathComponent("bad.m4a")
    var malformed = Data([0,0,0,8]) + Data("ftyp".utf8) + Data([0,0,0,1]) + Data("mdat".utf8)
    malformed.append(contentsOf: [UInt8](repeating: 255, count: 8))
    try malformed.write(to: bad)
    assertCheck(!AACClipWriter.isValidM4AContainer(at: bad), "Malformed MP4 extended size accepted")
    assertCheck((try? WatchClipTransfer.upload(bad, to: cloud)) == nil && fm.fileExists(atPath: bad.path), "Uploaded or destroyed bad AAC")
    print("PASS Audio writer failure, two simultaneous real AACs, offline retry, sidecar fidelity, corrupt MP4 rejection")
}

@main
struct WatchCoreChecksMain {
    static func main() {
        do {
            testPreRollBuffer()
            try testSpeechVsNoiseAndTimeline()
            try testInterruptionAndRouteResilience()
            try testTodoSyncRoundTrip()
            try testColdCacheAndRefresh()
            try testRoutesAndOfflineRecovery()
            try testAudioFaults()
            print("ALL WATCH CORE CHECKS PASSED")
        } catch {
            fputs("ERROR: \(error)\n", stderr)
            exit(1)
        }
    }
}
