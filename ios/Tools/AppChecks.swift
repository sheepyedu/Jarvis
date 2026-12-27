import Foundation
import Security
import JarvisMobileCore
import UserNotifications

@main struct AppChecks {
    @MainActor static func main() async throws {
        let store = MobileAppStore(arguments: ["JarvisMobile", "--demo", "--locale", "en"])
        await store.start()
        guard let link = store.transport as? LoopbackTransport else { fatalError("Missing loopback") }
        precondition(store.data.memories.allSatisfy { !$0.isPrivate })
        store.simulatePush()
        precondition(store.pushPreview?.kind == .workDone && store.pushPreview?.route == "work")

        // An unauthenticated outer payload must never become a route, badge or visible alert.
        let input = UNMutableNotificationContent()
        input.title = "Untrusted"
        input.body = "Untrusted"
        input.badge = 77
        input.userInfo = ["enc": "bad", "device_id": UUID().uuidString, "route": "untrusted"]
        let service = NotificationService()
        var callbacks = 0
        service.didReceive(UNNotificationRequest(identifier: "test", content: input, trigger: nil)) { alert in
            precondition(alert.title == "Jarvis" && alert.body != input.body)
            precondition(alert.userInfo["route"] == nil && alert.badge == nil)
            callbacks += 1
        }
        service.serviceExtensionTimeWillExpire()
        precondition(callbacks == 1)
        print("PASS • Push codec roundtrip, malformed push fallback and expiry callback")

        store.openRoute("weak-network-banner")
        precondition(store.degraded && store.queue.pending.count == 2)
        let initial = store.data.todos.count
        await store.synchronize()
        precondition(store.queue.pending.isEmpty && store.data.todos.count == initial)
        // Routes launch from independent fixtures. Offline creates are inserted ahead of the edited row.
        try store.queue.install(DemoDesk.snapshot(true))
        store.openRoute("sync-conflict")
        guard let row = store.conflicts.first else { fatalError("Missing conflict") }
        try store.queue.resolveConflict(id: row.id, choice: .keepMobile)
        await store.drain()
        precondition(store.conflicts.isEmpty)
        precondition(store.data.todos.contains { $0.id == row.entityID && $0.text == row.clientPatch["text"]?.string })
        let beforeWork = store.data.workSessions.count
        store.openRoute("outbox-held")
        await store.drain()
        precondition(store.held.count == 1 && store.data.workSessions.count == beforeWork)
        try store.queue.confirm(id: store.held[0].id)
        await store.drain()
        precondition(store.held.isEmpty && store.data.workSessions.count == beforeWork + 1)
        let previous = await link.executions.filter { $0.op == "work.launch" }
        precondition(previous.count == 1)
        await link.dropNextReplies(1)
        let opID = try store.queue.enqueue(op: "todo.create", body: ["text": "check idempotence"])
        await store.drain()
        precondition(store.queue.pending.first?.id == opID)
        await store.drain()
        let committed = await link.executions.filter { $0.opId == opID }
        precondition(committed.count == 1 && store.queue.pending.isEmpty)
        print("PASS • Reconnect, field conflict, held Work confirmation and lost receipt deduplication")

        let declined = MobileAppStore(arguments: ["JarvisMobile", "--demo", "--locale", "en"])
        await declined.start()
        let deniedTask = declined.data.workSessions.first { !$0.gates.isEmpty }!
        try declined.queue.enqueue(op: "work.answer_gate", body: [
            "session_id": .string(deniedTask.id), "gate_id": .string(deniedTask.gates[0].id), "choice": "deny",
        ])
        await declined.drain()
        let resolved = declined.data.workSessions.first { $0.id == deniedTask.id }!
        precondition(resolved.gates.isEmpty && resolved.status == "stopped" && !resolved.live)
        print("PASS • Denied demo Work does not report continued execution")

        let gateSession = store.data.workSessions.first { !$0.gates.isEmpty }!
        try store.queue.enqueue(
            op: "work.answer_gate",
            body: [
                "session_id": .string(gateSession.id), "gate_id": .string(gateSession.gates[0].id), "choice": "approve",
            ])
        await store.drain()
        precondition(store.data.workSessions.first { $0.id == gateSession.id }?.gates.isEmpty == true)
        let memory = store.data.memories.first { !$0.pinned }!
        try store.queue.enqueue(op: "memory.organize", body: ["ids": [.string(memory.id)], "action": "pin"])
        await store.drain()
        precondition(store.data.memories.first { $0.id == memory.id }?.pinned == true)
        let proposal = store.data.todos.first { $0.proposedCompletion != nil }!
        try store.queue.enqueue(op: "todo.resolve_proposal", body: ["todo_id": .string(proposal.id), "accept": true])
        await store.drain()
        precondition(store.data.todos.first { $0.id == proposal.id }?.isFinished == true)
        let chatID = try store.queue.enqueue(op: "chat.send", body: ["text": "Hello", "new_chat": true])
        await store.drain()
        for _ in 0..<80 {
            if store.data.chats.first(where: { $0.id == chatID })?.running == false { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        precondition(store.data.chats.first { $0.id == chatID }?.entries.last?.user == false)
        print("PASS • Work gate, memory pin, to-do proposal and streamed demo chat")

        store.panel = nil
        store.setHints(true)
        for area in TourArea.allCases {
            store.visit(area.tab, mode: area.mode)
            precondition(store.tour == area.steps.first)
            for step in area.steps {
                store.showTour(step)
                precondition(store.tour == step && store.tab == area.tab && (area.mode == nil || store.desk == area.mode))
            }
            store.finishLesson()
            store.visit(area.tab, mode: area.mode)
            precondition(store.tour == nil && store.learned.contains(area))
        }
        store.setHints(true)
        store.visit(.work)
        store.finishLesson(skipAll: true)
        store.visit(.memory)
        precondition(store.tour == nil && !store.autoHints)
        store.panel = .lessons
        store.showTour(6)
        precondition(store.tour == 6 && store.panel == nil && !store.autoHints)
        store.navigate("work/" + gateSession.id)
        precondition(store.tour == nil && store.panel == .work && store.selectedWork == gateSession.id)
        store.draft = "unsent"
        store.todoDraft = "remind"
        store.workDraft = "unfinished"
        store.navigate("chat/" + chatID)
        precondition(store.desk == .chat && store.panel == nil && store.draft.isEmpty)
        store.draft = "existing thread"
        store.visit(.jarvis, mode: .tasks)
        store.chooseChat(nil)
        precondition(store.draft == "unsent" && store.desk == .chat)
        store.chooseChat(chatID)
        precondition(store.draft == "existing thread" && store.todoDraft == "remind" && store.workDraft == "unfinished")
        precondition(["", "~", "~/Projects/Jarvis", "/Applications"].allSatisfy(MobileAppStore.validWorkFolder))
        precondition(!MobileAppStore.validWorkFolder("relative") && !MobileAppStore.validWorkFolder("/a\nb"))
        print("PASS • 7 contextual lessons, 10 targets, once-only, skip, replay, push navigation, isolated drafts and Work paths")

        let offline = MobileAppStore(arguments: ["JarvisMobile", "--demo"])
        await offline.start()
        offline.state = .reconnecting
        offline.draft = "first draft"
        offline.sendChat()
        let pendingID = offline.selectedChat!
        offline.draft = "second draft"
        offline.sendChat()
        precondition(offline.queue.dependentCount(id: pendingID) == 1)
        try await offline.queue.drain(now: Date().addingTimeInterval(302))
        precondition(offline.held.count == 2)
        offline.draft = "third draft"
        offline.sendChat()
        precondition(offline.panel == .held && offline.draft == "third draft" && offline.queue.pending.count == 2)
        try offline.discard(offline.held[0], includingDependents: true)
        precondition(offline.queue.pending.isEmpty && offline.selectedChat == nil && offline.draft == "third draft")
        offline.useDemo()
        precondition(offline.draft.isEmpty && offline.workDraft.isEmpty && offline.todoDraft.isEmpty)
        print("PASS • stale chat confirmation, dependent discard and clearing on session change")
        let routing = MobileAppStore(arguments: ["JarvisMobile", "--demo"])
        let fakeHost = MobileHost(relay: nil, lan: URL(string: "ws://127.0.0.1:47910"), ik: Data(repeating: 1, count: 32),
                                  pk: Data(repeating: 2, count: 32))
        let relayURL = URL(string: "https://relay.example.invalid/custom")!
        let dual = MobileHost(relay: relayURL, lan: fakeHost.lan, ik: fakeHost.ik, pk: fakeHost.pk)
        struct LegacyMac: Encodable { let id: String; let host: MobileHost; let preferLAN: Bool? }
        let legacyID = UUID().uuidString
        for pref in [true, false, nil] as [Bool?] {
            for host in [dual, fakeHost] {
                let bytes = try JSONEncoder().encode(LegacyMac(id: legacyID, host: host, preferLAN: pref))
                let old = try JSONDecoder().decode(SavedMac.self, from: bytes)
                precondition(old.id == legacyID && old.host == host && old.tokenAccount == legacyID)
                precondition(old.endpoint.relay == host.relay)
                precondition(old.endpoint.lan == (pref == false && host.relay != nil ? nil : fakeHost.lan))
                let restored = try JSONDecoder().decode(SavedMac.self, from: JSONEncoder().encode(old))
                precondition(restored == old)
            }
        }
        var changed = SavedMac(id: legacyID, host: dual)
        let original = changed.tokenAccount
        precondition(original != legacyID && changed.endpoint == dual)
        changed.host = MobileHost(relay: URL(string: "https://other.example.invalid"), lan: dual.lan, ik: dual.ik, pk: dual.pk)
        precondition(changed.tokenAccount != original && changed.tokenAccount != legacyID)
        let missing = RelaySecret.Failure(status: errSecMissingEntitlement)
        precondition(store.pairingMessage(missing, at: .identity).contains("-34018"))
        precondition(store.pairingMessage(missing, at: .identity) != store.pairingMessage(missing, at: .token))
        precondition(store.pairingMessage(MobileTransportError.hostOffline, at: .connection).contains("Mac"))
        precondition(!store.pairingMessage(MobileTransportError.rpc("SIMULATED_SECRET"), at: .connection).contains("SIMULATED_SECRET"))
        precondition(store.pairingMessage(MobileProtocolError.expired, at: .invitation).contains("expired"))
        precondition(store.pairingMessage(URLError(.notConnectedToInternet), at: .connection).contains("Network"))
        print("PASS • 6 legacy transport migrations, relay secret isolation, safe pairing errors")
        let expiry = Int64(Date().timeIntervalSince1970) + 60
        var tries = 0
        try await MobileAppStore.establishPairing(expires: expiry) {
            tries += 1
            if tries == 1 { throw MobileTransportError.closed }
        }
        precondition(tries == 2)
        tries = 0
        do {
            try await MobileAppStore.establishPairing(expires: expiry) {
                tries += 1
                throw URLError(.networkConnectionLost)
            }
            preconditionFailure("Unexpected success")
        } catch { precondition(tries == 2) }
        for cause: Error in [URLError(.cancelled), URLError(.badServerResponse), CancellationError(),
                             MobileProtocolError.invalidProof, MobileProtocolError.revoked,
                             MobileTransportError.rpc("rejected"), MobileProtocolError.expired] {
            tries = 0
            do {
                try await MobileAppStore.establishPairing(expires: expiry) {
                    tries += 1
                    throw cause
                }
                preconditionFailure("Unexpected retry")
            } catch { precondition(tries == 1) }
        }
        print("PASS • interrupted pairing retries once, cancellation/rejection never retry")
        let firstMac = SavedMac(id: UUID().uuidString, host: fakeHost)
        let otherMac = SavedMac(id: UUID().uuidString, host: fakeHost)
        precondition(firstMac.previewURL != otherMac.previewURL && firstMac.previewURL != firstMac.url)
        try await checkPreviewIsolation(host: firstMac)
        routing.demo = false
        routing.mac = firstMac
        routing.state = .connectedRelay
        let relayLabel = routing.channelLabel
        routing.state = .connectedLAN
        precondition(routing.online && !relayLabel.isEmpty && routing.channelLabel != relayLabel)
        routing.state = .reconnecting
        routing.routeNotification("chat/old", deviceID: firstMac.id)
        routing.mac = otherMac
        routing.state = .connectedLAN
        routing.deliverPendingRoute()
        precondition(routing.selectedChat == nil)
        routing.state = .reconnecting
        routing.routeNotification("chat/current", deviceID: otherMac.id)
        routing.deliverPendingRoute()
        precondition(routing.selectedChat == nil)
        routing.state = .connectedLAN
        routing.deliverPendingRoute()
        precondition(routing.selectedChat == "current")
        routing.routeNotification("chat/wrong", deviceID: firstMac.id)
        precondition(routing.selectedChat == "current")
        print("PASS • delayed notification routes stay with the authenticated device")
        for engine in [VoiceEngine.local, .codex] {
            let call = VoiceController(app: store, link: link, engine: engine)
            store.route = engine == .local ? "home-voice-listening" : "home-voice-high-latency"
            await call.start()
            try await Task.sleep(for: .milliseconds(350))
            let p = call.pipeline
            precondition(!call.failed && p.buffer.sampleRate == (engine == .local ? 16000 : 24000))
            precondition(!p.transcripts.isEmpty)
            if engine == .codex { precondition(p.rttMs >= 1000 && p.quality == .highLatency) }
            let sid = p.voiceSessionID
            let seq = await link.requests.filter {
                $0.op == "voice.audio_up" && $0.body["voice_session_id"]?.string == sid
            }
            precondition(!seq.isEmpty)
            let now = Int64(Date().timeIntervalSince1970 * 1000)
            let frame = VoiceAudioFrame(
                voiceSessionID: sid, turnID: p.turnID, seq: 1, tsMs: now,
                pcm: Data(repeating: 5, count: p.buffer.sampleRate / 25), rms: 0.08)
            let incoming = MobileEnvelope(kind: .voice, op: "voice.audio_down", body: frame.body)
            precondition(p.receive(incoming, nowMs: now))
            let first = p.tick(nowMs: now + 1000)
            precondition(first?.pcm == frame.pcm && call.aiLevel > 0)
            let prior = p.turnID
            var stopped = false
            let original = p.stopPlaybackImmediately
            p.stopPlaybackImmediately = {
                stopped = true
                original()
            }
            p.bargeIn(nowMs: Int64(Date().timeIntervalSince1970 * 1000))
            precondition(stopped && p.turnID == prior + 1)
            precondition(!p.receive(incoming, nowMs: now + 1010) && p.staleDrops > 0 && call.aiLevel == 0)
            call.stop()
            try await Task.sleep(for: .milliseconds(120))
            let ops = await link.requests.filter { $0.body["voice_session_id"]?.string == sid }.map(\.op)
            precondition(ops.suffix(2).elementsEqual(["voice.barge_in", "voice.hangup"]))
            print(
                "PASS • \(p.buffer.sampleRate) Hz synthetic uplink, first downlink PCM, transcript, RTT, local stop, stale drop and ordered hangup"
            )
        }
        print("PASS • App checks complete.")
    }

    @MainActor private static func checkPreviewIsolation(host: SavedMac) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let cache = MobilePreviewCache(url: root.appendingPathComponent("public.bin"), deviceID: host.id,
                                       macIK: host.host.ik, identity: MobileIdentity())
        let url = root.appendingPathComponent("outbox.json")
        let source = try SyncOutboxEngine(fileURL: url, preview: cache)
        try source.install(.init(syncCursor: 14, todos: [.init(text: "previous")],
                                 memories: [.init(title: "excluded", category: .life, isPrivate: true)]))
        try source.enqueue(op: "todo.create", body: ["text": "pending"])
        await source.flushPreview()
        source.detach()
        let restored = try SyncOutboxEngine(fileURL: url, preview: cache)
        precondition(restored.showingPreview && restored.needsSnapshot && restored.cursor == 0)
        precondition(restored.snapshot.todos.map(\.text) == ["pending", "previous"])
        precondition(restored.pending.count == 1 && restored.snapshot.memories.isEmpty)
        restored.detach()
        print("PASS • cold-start protected per-Mac preview, private exclusion and pending edit overlay")
    }
}
