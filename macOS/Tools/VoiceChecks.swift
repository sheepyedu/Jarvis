import AppKit
import Combine
import Foundation
import SwiftUI

/// Collect the actual titles mounted under the options panel, including after an engine switch.
struct VoiceOptionLabels: PreferenceKey {
    static let defaultValue = Set<String>()
    static func reduce(value: inout Set<String>, nextValue: () -> Set<String>) {
        value.formUnion(nextValue())
    }
}

@main @MainActor enum VoiceChecks {
    enum Failure: Error { case check(String) }
    static func require(_ ok: Bool, _ what: String) throws {
        if !ok { throw Failure.check(what) }
    }

    static func wait(_ what: String, _ condition: () -> Bool) async throws {
        for _ in 0..<400 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(25))
        }
        throw Failure.check("timeout: " + what)
    }

    static func main() {
        MemoryTools.runIfRequested()
        let application = NSApplication.shared
        application.setActivationPolicy(.prohibited)
        Task { @MainActor in
            let result: Int32
            do {
                let root = URL(fileURLWithPath: CommandLine.arguments[1]).resolvingSymlinksInPath()
                let home = FileManager.default.homeDirectoryForCurrentUser.resolvingSymlinksInPath()
                try require(home.path == root.path && home.path.contains("JarvisVoice."), "isolated HOME")
                try await run(root)
                let output = CommandLine.arguments.dropFirst(2).first.map { URL(fileURLWithPath: $0) }
                if let output {
                    try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
                }
                try await checkViews(home: root, output: output)
                if let output { try await VoicePreview.render(at: output, home: root) }
                result = 0
            } catch {
                print("FAIL voice", error)
                result = 1
            }
            UserDefaults.standard.removePersistentDomain(forName: VoiceSettings.checksSuite)
            exit(result)
        }
        application.run()
    }

    static func run(_ root: URL) async throws {
        let suite = "JarvisVoice.settings." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let fresh = VoiceSettings(defaults: defaults)
        try require(fresh.engine == .codex && fresh.codexBackingModel == "gpt-6.3-astra", "fresh Codex model")
        for saved in ["gpt-6.2-sol", "home", ""] {
            fresh.codexBackingModel = saved
            try require(VoiceSettings(defaults: defaults).codexBackingModel == saved, "preserve saved model \(saved)")
        }
        print("PASS default gpt-6.3-astra and saved model choices")
        let settings = VoiceSettings.shared
        settings.refreshDevices()
        for devices in [settings.inputDevices, settings.outputDevices] {
            try require(devices.first?.id == "" && devices.dropFirst().allSatisfy {
                !$0.id.isEmpty && !$0.name.isEmpty && $0.deviceID != 0
            }, "CoreAudio routes")
        }
        let audio = VoiceAudioEngine.selfCheck()
        try require(audio.ok, audio.details)
        print("PASS CoreAudio inputs=\(settings.inputDevices.count-1) outputs=\(settings.outputDevices.count-1)", audio.details)
        try require(VoiceEngineKind.codex.title(false) == "原生 Codex" && VoiceEngineKind.codex.recommended &&
                    VoiceEngineKind.local.title(false) == "本地极速流" && !VoiceEngineKind.local.recommended, "engine labels")
        for engine in VoiceEngineKind.allCases {
            for en in [true, false] {
                try require(!engine.stackDetail(en).isEmpty && !engine.advantages(en).isEmpty, "engine details")
            }
        }
        let scan = Task { await settings.refreshLocalStatus() }
        await Task.yield()
        await settings.refreshLocalStatus()
        try require(settings.localComponents.count == 4 && !settings.localReady, "second cold scan awaited first result")
        await scan.value
        let cold = JarvisStore(dataFolder: root.appendingPathComponent("cold/desktop"))
        let library = MemoryStore(folder: root.appendingPathComponent("cold/memory"))
        settings.engine = .local
        cold.voice.start(app: cold, memory: library)
        try await wait("missing local runtime") { !cold.voice.active }
        guard case .error = cold.voice.phase else { throw Failure.check("missing model error") }
        cold.voice.stop()
        try require(cold.voice.phase == .idle && cold.activeChat == nil, "dismiss before capture")
        settings.engine = .codex
        let old = Entry(user: true, text: "legacy")
        let legacy = try JSONDecoder().decode(Entry.self, from: JSONEncoder().encode(old))
        try require(legacy.voice == nil && legacy.interrupted == nil, "legacy rows")
        print("PASS bilingual settings, concurrent cold scan, backward-compatible Entry")
        for engine in VoiceEngineKind.allCases {
            for number in 1...3 {
                try await scenario(engine, number, root)
                print("PASS \(engine.title(true)) scenario \(number) — isolated Swift session + backing tool stream")
                fflush(stdout)
            }
        }
        try await localHandoff(root)
        try await continuation(root)
        if let path = ProcessInfo.processInfo.environment["JARVIS_VOICE_REPLAY"] {
            try await replayBarge(root, URL(fileURLWithPath: path))
        }
    }

    // Feed VoiceLive.py --barge back to the actual controller. Preserve event
    // ordering, relative times, and playback drains, without opening a device.
    static func replayBarge(_ root: URL, _ trace: URL) async throws {
        let area = root.appendingPathComponent("AssistantTests-VoiceReplay")
        let app = JarvisStore(dataFolder: area.appendingPathComponent("desktop"))
        let memory = MemoryStore(folder: area.appendingPathComponent("memory"))
        app.homeAccess = .selected
        app.account = WorkAccount(signedIn: true)
        let voice = app.voice
        try voice.openFixture(app: app, memory: memory, engine: .codex)
        guard let events = try JSONSerialization.jsonObject(with: Data(contentsOf: trace)) as? [[Any]],
              let offset = events.first?.first as? Double else { throw Failure.check("barge trace") }
        let clock = ContinuousClock()
        let start = clock.now
        var cuts = 0, heardNew = false
        for event in events {
            guard let when = event.first as? Double, let data = event.last as? WorkBridge.Dict,
                  let kind = data["type"] as? String else { throw Failure.check("trace shape") }
            try await clock.sleep(until: start + .seconds(when - offset))
            if kind == "barge" { try require(voice.phase == .speaking, "model was audibly speaking") }
            voice.receiveFixture(data)
            if kind == "barge" {
                cuts += 1
                try require(voice.phase == .listening, "live interruption")
            }
            if kind == "pcm" && cuts > 0 && voice.phase == .speaking { heardNew = true }
            if kind == "finished" { voice.finishFixturePlayback() }
        }
        voice.receiveFixture(["type":"finished"])
        voice.finishFixturePlayback()
        try await wait("native trace settled") { app.pending == nil }
        let rows = app.activeChat!.entries
        try require(cuts == 1 && heardNew && rows.map(\.user) == [true, false, true, false] &&
                    rows[2].text.contains("天气") && rows[3].text.contains("天气") &&
                    !rows[3].text.contains("行星"), "real event trace kept two turns separate")
        voice.stop()
        print("PASS real Codex v3 trace → Swift playback cut → new audio, two distinct user/assistant pairs")
    }

    static func scenario(_ engine: VoiceEngineKind, _ number: Int, _ root: URL) async throws {
        let folder = root.appendingPathComponent("\(engine.rawValue)-\(number)")
        let app = JarvisStore(dataFolder: folder.appendingPathComponent("desktop"))
        let memory = MemoryStore(folder: folder.appendingPathComponent("memory"))
        try require(memory.add(title: "本周进度", body: "SYNTHETIC_MEMORY LIME76"), "fixture memory")
        app.assistantLibrary = memory
        app.english = false
        app.account = WorkAccount(signedIn: true)
        app.homeAccess = .memory
        let voice = app.voice
        let textRows = [
            Entry(user: true, text: "项目代号 LIME76", scope: "selected"),
            Entry(user: false, text: "已确认项目。", scope: "memory"),
            Entry(user: true, text: "PRIVATE_SENTINEL", scope: "full"),
            Entry(user: false, text: "LEGACY_SENTINEL")
        ]
        let initial = number == 2 ? textRows : []
        if number == 2 {
            let log = ChatLog(entries: initial)
            app.desk.chats = [log]
            app.openChat(log.id)
            let read = HomeVoiceController.buildHistoryInjection(from: initial, access: .memory)
            let selected = HomeVoiceController.buildHistoryInjection(from: initial, access: .selected)
            try require(read.map(\.text) == textRows.prefix(2).map(\.text) &&
                        read.map(\.role) == ["user", "assistant"] && selected.map(\.text) == [textRows[0].text],
                        "read-only and selected injection")
        } else {
            try require(app.activeChat == nil && app.desk.chats.isEmpty, "empty start")
        }
        let id = app.chatID ?? app.chatInput.address
        var changes = 0
        let sub = app.objectWillChange.sink { _ in changes += 1 }
        defer { sub.cancel() }
        func open() throws {
            try voice.openFixture(app: app, memory: memory, engine: engine)
            try require(app.chatID == id && voice.activeChatID == id && app.desk.chats.count == 1, "same chat")
        }
        try open()
        try require(app.hasConversationContent == !initial.isEmpty, "reserved empty chat stays on landing")
        let prior = changes
        voice.toggleMute()
        try require(changes > prior && voice.muted, "forwarded voice change")
        voice.toggleMute()
        let turns = number == 3 ? 3 : 2
        for i in 0..<turns {
            let interrupt = number == 3 && i == 1
            let question = "帮我汇总一下本周的更新 VOICE_\(i)"
            let answer = "## 本周进度\n\nVOICE_ANSWER_\(i)"
            func rpc(_ method: String, _ params: WorkBridge.Dict) {
                voice.receiveFixture(["type": "rpc", "method": method, "params": params])
            }
            voice.receiveFixture(["type": "speech"])
            if engine == .codex {
                rpc("thread/realtime/transcript/delta", ["role": "user", "delta": "帮我"])
                try require(voice.liveUserTranscript == "帮我" && app.hasConversationContent, "native partial opens history")
                rpc("thread/realtime/transcript/done", ["role": "user", "text": question])
                let turn = UUID().uuidString
                rpc("turn/started", ["turn": ["id": turn]])
                rpc("item/reasoning/summaryTextDelta", ["itemId": "r", "delta": "核对进度"])
                let live = root.deletingLastPathComponent().appendingPathComponent("live-call.json")
                if i == 0 && number == 2 && FileManager.default.fileExists(atPath: live.path) {
                    let data = try Data(contentsOf: live)
                    guard let event = WorkBridge.dict(data), event["method"] as? String == "item/tool/call"
                    else { throw Failure.check("live tool RPC") }
                    voice.receiveFixture(event)
                    print("Replaying live v3 item/tool/call through HomeVoiceController → ChatHost → ChatStream")
                } else {
                    let params: WorkBridge.Dict = ["tool": "memory_search", "arguments": ["query": "LIME76"],
                                                   "turnId": turn, "callId": turn]
                    voice.receiveFixture(["type": "rpc", "method": "item/tool/call", "id": i, "params": params])
                }
                try await wait("native backing tool") { app.liveChat?.activity.completedTools == ["memory_search"] }
                rpc("item/agentMessage/delta", ["itemId": "a", "delta": answer])
                rpc("turn/completed", ["turn": ["id": turn, "status": "completed"]])
                rpc("thread/realtime/transcript/done", ["role": "assistant", "text": "已核对。"])
                // A short decoded packet clears the handoff latch. Emulate the playback callback below.
                voice.receiveFixture(["type": "pcm", "pcm": "AAA="])
            } else {
                voice.receiveFixture(["type": "partial", "text": "帮我"])
                try require(voice.liveUserTranscript == "帮我" && app.hasConversationContent, "local partial opens history")
                voice.receiveFixture(["type": "final", "text": question])
            }
            try await wait("live \(engine) tool + Markdown, \(voice.phase)") {
                guard let frame = app.liveChat else { return false }
                return frame.activity.completedTools.contains("memory_search") &&
                    frame.activity.steps.contains { $0.kind == .summary } && frame.text.contains("本周进度")
            }
            try require(app.pending == id && voice.liveUserTranscript.isEmpty && app.liveChat == voice.liveChat, "mirror")
            let token = voice.fixtureTurn
            if interrupt {
                if engine == .local {
                    // Raw VAD noise and filler sounds must NOT interrupt an active Local Pulse turn.
                    voice.receiveFixture(["type": "speech"])
                    voice.receiveFixture(["type": "final", "text": "嗯"])
                    try require(voice.turnChatID == id && voice.liveChat != nil, "local noise does not interrupt")
                    // Explicit user interrupt (hand button or vocal stop) interrupts cleanly.
                    voice.receiveFixture(["type": "pcm", "id": token, "pcm": "AAA="])
                    voice.receiveFixture(["type": "final", "text": "请停一下。"])
                    voice.receiveFixture(["type": "finished", "id": token])
                } else {
                    voice.receiveFixture(["type": "speech"])
                    try require(voice.turnChatID == id, "raw native energy is not an interrupt")
                    voice.bargeIn()
                    voice.receiveFixture(["type": "finished", "id": token])
                }
            } else {
                if engine == .local { try await wait("local answer") { voice.fixtureReplyReady } }
                voice.receiveFixture(["type": "finished", "id": token])
                voice.finishFixturePlayback()
            }
            try await wait("clean end of turn") { app.pending == nil && app.liveChat == nil && voice.liveChat == nil }
            let rows = app.activeChat!.entries
            try require(rows.count == initial.count + (i+1)*2 && rows[rows.count-2].user &&
                        rows[rows.count-2].text == question && !rows.last!.user &&
                        rows.suffix(2).allSatisfy { $0.voice == true } && rows.last!.text.contains("本周进度") &&
                        rows.last!.interrupted == (interrupt ? true : nil) &&
                        rows.last!.activity?.phase == (interrupt ? .stopped : .done) &&
                        rows.last!.activity?.completedTools.contains("memory_search") == true, "persist voice turn")
        }
        voice.stop()
        try require(!voice.active && voice.phase == .idle && app.pending == nil && app.liveChat == nil, "clean stop")
        try require(app.hasConversationContent, "finished turns stay in history")
        let reload = JarvisStore(dataFolder: app.home)
        let log = reload.desk.chats.first!
        try require(log.id == id && log.entries.prefix(initial.count).map(\.id) == initial.map(\.id) &&
                    log.entries.suffix(turns*2).allSatisfy { $0.voice == true } &&
                    log.entries.last?.activity?.completedTools == ["memory_search"], "disk history")
        if number == 3 {
            let prompt = try HomeChat(access: .memory, sources: [], directory: folder)
                .prompt(question: "继续用文字", history: log.entries, attachments: [], english: false)
            try require(prompt.contains("VOICE_0") && prompt.contains("VOICE_2") && prompt.contains("本周进度") &&
                        log.entries.filter { $0.interrupted == true }.count == 1, "voice → text history")
            app.draft = "帮我汇总一下本周的更新，用文字继续"
            app.send(records: memory.records)
            try await wait("typed reply") { app.pending == nil && app.activeChat?.entries.count == log.entries.count + 2 }
            try require(app.chatID == id && app.activeChat!.entries.suffix(2).allSatisfy {
                $0.voice == nil && $0.failure == nil
            }, "regular text in same chat")
            try open()
            if engine == .codex {
                voice.receiveFixture(["type": "rpc", "method": "thread/realtime/transcript/done",
                                      "params": ["role": "user", "text": "in progress"]])
            } else {
                voice.receiveFixture(["type": "final", "text": "帮我汇总一下本周的更新"])
            }
            try require(app.pending == id && app.liveChat != nil, "voice owns pending before scope change")
            app.homeAccess = .selected
            try require(!voice.active && app.pending == nil && app.liveChat == nil &&
                        app.activeChat?.entries.last?.interrupted == true, "narrowing access stops and clears active frame")
            try open()
            app.cancel()
            try require(!voice.active, "cancel")
            try open()
            app.openChat()
            try require(!voice.active, "openChat")
            app.openChat(id)
            try open()
            app.removeChat(id)
            try require(!voice.active && app.activeChat == nil, "removeChat")
            // Voice in a new chat must stay unlocked while another chat is running.
            let background = UUID()
            app.desk.chats.insert(ChatLog(id: background), at: 0)
            app.homeRuns[background] = .init()
            app.openChat()
            try voice.openFixture(app: app, memory: memory, engine: engine)
            guard let voiceChat = voice.activeChatID, voiceChat != background else {
                throw Failure.check("voice chat isolated from background pending")
            }
            if engine == .codex {
                voice.receiveFixture(["type": "rpc", "method": "thread/realtime/transcript/done",
                                      "params": ["role": "user", "text": "parallel voice"]])
            } else {
                voice.receiveFixture(["type": "final", "text": "帮我汇总一下本周的更新"])
                // Mid-turn follow-up on Local Pulse queues/steers without hard-interrupting.
                voice.receiveFixture(["type": "final", "text": "重点看一下多智能体"])
                try require(voice.turnChatID == voiceChat && app.activeChat?.entries.last?.interrupted == nil,
                            "local follow-up steers without hard interrupt")
            }
            try require(app.isChatPending(background) && voice.turnChatID == voiceChat && app.isChatPending(voiceChat),
                        "background pending preserved during voice turn")
            app.homeRuns.removeAll()
            await Task.yield()
            try require(voice.active && voice.turnChatID == voiceChat, "background completion keeps voice alive")
            voice.stop()
            try require(!voice.active && voice.finishingInChat, "hangup releases media and keeps pending turn")
            app.cancel()
            try require(voice.turnChatID == nil && !voice.finishingInChat, "explicit stop still cancels")
        }
    }

    static func localHandoff(_ root: URL) async throws {
        for command in ["停", "请停止", "停止。", "请停一下", "请暂停", "等等", "Please hold on!", "STOP"] {
            try require(HomeVoiceController.fixtureStopCommand(command), "missing stop command")
        }
        for other in ["听", "听一下", "请停止同步", "等等我再说", "stopwatch", "stop the server", "嗯"] {
            try require(!HomeVoiceController.fixtureStopCommand(other), "overbroad stop command")
        }
        let folder = root.appendingPathComponent("VoiceHandoff")
        let app = JarvisStore(dataFolder: folder.appendingPathComponent("desktop"))
        let memory = MemoryStore(folder: folder.appendingPathComponent("memory"))
        try require(memory.add(title: "本周进度", body: "SYNTHETIC_MEMORY LIME76"), "fixture memory")
        app.assistantLibrary = memory
        app.account = WorkAccount(signedIn: true)
        app.homeAccess = .memory
        let voice = app.voice
        try voice.openFixture(app: app, memory: memory, engine: .local)
        defer { voice.cancel() }
        for (index, result) in ["", "嗯", "请暂停", "mute"].enumerated() {
            let other = UUID()
            if index == 3 { app.homeRuns[other] = .init() }
            voice.receiveFixture(["type":"final", "text":"帮我汇总一下本周的更新 VOICE_0"])
            try await wait("completed answer before local barge-in") { voice.fixtureReplyReady }
            let token = voice.fixtureTurn
            let packet: WorkBridge.Dict = ["type":"pcm","id":token,"pcm":"AAA="]
            voice.receiveFixture(packet)
            voice.receiveFixture(["type":"finished","id":token])
            let earlier = UUID().uuidString
            voice.receiveFixture(["type":"partial","text":"请停止","playback_id":earlier])
            voice.receiveFixture(["type":"final","text":"请停止","playback_id":earlier,"interruption":true])
            try require(voice.phase == .speaking && voice.fixtureTurn == token &&
                        voice.liveUserTranscript.isEmpty, "late stop cancelled the next turn")
            for word in ["请", "听。", "uh"] {
                voice.receiveFixture(["type":"partial","text":word])
                try require(voice.phase == .speaking && voice.fixtureTurn == token, "single syllable stopped playback")
            }
            voice.receiveFixture(["type":"partial","text":"请暂"])
            try require(voice.liveUserTranscript == "请暂" && voice.phase == .listening &&
                        voice.turnChatID == nil && voice.fixtureTurn != token, "partial depends on missing drain")
            voice.receiveFixture(packet)
            voice.receiveFixture(["type":"finished","id":token])
            if result == "mute" {
                voice.toggleMute()
                voice.receiveFixture(["type":"final", "text":"muted final"])
                voice.toggleMute()
            } else {
                voice.receiveFixture(["type":result.isEmpty ? "partial":"final", "text":result])
            }
            voice.receiveFixture(["type":"final","text":"请停止。","playback_id":token,"interruption":true])
            try require(voice.active && voice.phase == .listening && voice.liveChat == nil &&
                        voice.liveUserTranscript.isEmpty && app.activeChat?.entries.count == (index + 1) * 2,
                        "late reply, recognition withdrawal or mute reopened a completed turn")
            try require(index == 3 ? app.isChatPending(other) : app.pending == nil, "wrong pending owner")
        }
        app.homeRuns.removeAll()
        voice.receiveFixture(["type":"final", "text":"帮我汇总一下本周的更新 VOICE_0"])
        try require(voice.phase == .thinking && app.pending == app.chatID, "thinking without audio")
        voice.receiveFixture(["type":"final", "text":"请停止。"])
        try require(app.pending == nil && voice.active && voice.turnChatID == nil &&
                    app.activeChat?.entries.last?.interrupted == true, "explicit stop before playback")
        let settings = VoiceSettings.shared
        let original = settings.inputDeviceUID
        let originalOutput = settings.outputDeviceUID
        defer {
            settings.inputDeviceUID = original
            settings.outputDeviceUID = originalOutput
            settings.refreshDevices()
        }
        voice.observeFixtureDevices()
        func fake(_ id: UInt32, _ isDefault: Bool) -> VoiceAudioDevice {
            VoiceAudioDevice(id: "test-\(id)", deviceID: id, name: "Test", isDefault: isDefault)
        }
        settings.inputDeviceUID = "test-101"
        settings.outputDeviceUID = "test-102"
        settings.applyDevices(inputs: [fake(101,true),fake(201,false)], outputs: [fake(102,true),fake(202,false)])
        try require(voice.fixtureRouteIDs == [101,102,101,102], "initial explicit default pair")
        settings.applyDevices(inputs: [fake(101,false),fake(201,true)], outputs: [fake(102,false),fake(202,true)])
        try require(voice.fixtureRouteIDs == [101,102,201,202], "explicit pair retained when default moves")
        settings.outputDeviceUID = ""
        settings.inputDeviceUID = "synthetic-missing-input"
        try await wait("missing explicit device suspended") { voice.fixtureWaitingForDevice }
        settings.inputDeviceUID = ""
        try await wait("transient recovery") { !voice.fixtureWaitingForDevice }
        try require(voice.active, "temporary device loss ended a call")
        settings.inputDeviceUID = "synthetic-missing-input"
        try await wait("persistent device loss") { !voice.active }
        guard case .error = voice.phase else { throw Failure.check("missing device did not fail closed") }
        voice.stop()
        print("PASS local playback handoff, recognition withdrawal, muted and stale packets, ownership and device loss")
    }

    static func continuation(_ root: URL) async throws {
        let area = root.appendingPathComponent("AssistantTests-VoiceContinuation")
        let app = JarvisStore(dataFolder: area.appendingPathComponent("desktop"))
        let memory = MemoryStore(folder: area.appendingPathComponent("memory"))
        app.assistantLibrary = memory
        app.account = WorkAccount(signedIn: true)
        app.homeAccess = .memory
        app.english = false
        let voice = app.voice
        func rpc(_ method: String, _ params: WorkBridge.Dict) {
            voice.receiveFixture(["type": "rpc", "method": method, "params": params])
        }
        func transcript(_ text: String) {
            rpc("thread/realtime/transcript/done", ["role": "user", "text": text])
        }
        func start(_ token: String) {
            rpc("turn/started", ["turn": ["id": token]])
        }
        func finish(_ token: String, _ text: String) {
            rpc("item/agentMessage/delta", ["turnId": token, "itemId": "reply", "delta": text])
            rpc("turn/completed", ["turn": ["id": token, "status": "completed"]])
        }
        try require(memory.add(title: "本周进度", body: "SYNTHETIC_MEMORY LIME76"), "fixture memory")
        let saved = WorkOptions.standard(.codex)
        let speedy = HomeVoiceController.localOptions(saved, model: WorkModel.defaults(.codex).first)
        let custom = WorkModel(id: saved.model, name: "custom", efforts: ["high"])
        try require(speedy.effort == "low" && saved.effort == "high" &&
                    HomeVoiceController.localOptions(saved, model: custom) == saved &&
                    HomeVoiceController.localOptions(saved, model: nil) == saved, "low only for supported local voice")
        let input = HomeVoiceController.localUtterance("请汇总", english: false)
        let expected = "实时语音模式。请尽快直接回答，简单指令无需展开思考，优先用一两句话给出结果，省略过程说明，不要使用表格等等富文本。"
        let englishInput = HomeVoiceController.localUtterance("hi", english: true)
        try require(input == "请汇总\n\n" + expected &&
                    englishInput.hasPrefix("hi\n\nLive voice:") && englishInput.contains("avoid tables or other rich text") &&
                    !HomeVoiceController.voicePolicy(.full).contains("无需展开思考"), "spoken-only suffix")
        try voice.openFixture(app: app, memory: memory, engine: .local)
        let local = app.chatID!
        voice.receiveFixture(["type": "partial", "text": "尚未提交的输入"])
        voice.toggleMute()
        voice.receiveFixture(["type": "final", "text": "忽略静音期间的旧包"])
        try require(voice.liveUserTranscript.isEmpty && app.activeChat?.entries.isEmpty == true,
                    "mute discards stale local transcription")
        voice.toggleMute()
        voice.receiveFixture(["type": "final", "text": "帮我汇总一下本周的更新 VOICE_0"])
        voice.stop(app: app)
        app.openChat()
        try await wait("local answer survives hangup and navigation") { !voice.finishingInChat }
        let old = app.desk.chats.first { $0.id == local }?.entries.last
        try require(old?.interrupted == nil && old?.text.contains("本周进度") == true && app.pending == nil,
                    "local saves answer to original thread")
        try voice.openFixture(app: app, memory: memory, engine: .codex)
        let audio: WorkBridge.Dict = ["type": "pcm", "pcm": "AAA="]
        transcript("数到三十")
        rpc("thread/realtime/transcript/delta", ["role": "assistant", "delta": "一，二"])
        voice.receiveFixture(audio)
        voice.toggleMute()
        voice.receiveFixture(["type":"barge"])
        try require(voice.phase == .speaking, "muted input cannot interrupt playback")
        voice.toggleMute()
        voice.receiveFixture(["type":"speech"])
        try require(voice.phase == .speaking, "energy spike alone cannot interrupt playback")
        voice.receiveFixture(["type":"barge"])
        voice.receiveFixture(audio)
        voice.receiveFixture(["type":"finished"])
        try require(voice.phase == .listening && voice.aiLevel == 0 && voice.liveChat != nil,
                    "confirmed speech flushes playback and fences late RTP")
        rpc("thread/realtime/transcript/delta", ["role":"user", "delta":"改说"])
        rpc("thread/realtime/transcript/done", ["role":"assistant", "text":"一，二，三"])
        voice.receiveFixture(["type":"resumed"])
        voice.receiveFixture(audio)
        rpc("thread/realtime/transcript/delta", ["role":"assistant", "delta":"今天"])
        transcript("改说今天天气不错")
        try require(voice.phase == .speaking, "late user final does not flush the new reply")
        rpc("thread/realtime/transcript/done", ["role":"assistant", "text":"今天天气不错"])
        voice.receiveFixture(["type":"finished"])
        voice.finishFixturePlayback()
        try await wait("follow-up answer settles") { app.pending == nil }
        let interrupted = app.activeChat!.entries
        try require(interrupted.map(\.text) == ["数到三十","一，二","改说今天天气不错","今天天气不错"] &&
                    interrupted[1].interrupted == true, "no old transcript bleed or duplicate interrupted turn")
        voice.stop()
        app.openChat()
        print("PASS native barge-in, muted/noisy input, RTP fencing, late transcripts and local rapid prompt")
        try voice.openFixture(app: app, memory: memory, engine: .codex)
        let native = app.chatID!
        rpc("thread/realtime/transcript/delta", ["role": "user", "delta": "尚未提交"])
        voice.toggleMute()
        transcript("忽略静音期间的转录")
        try require(voice.liveUserTranscript.isEmpty && app.activeChat?.entries.isEmpty == true,
                    "mute discards stale native transcription")
        voice.toggleMute()
        rpc("thread/realtime/transcript/delta", ["role": "user", "delta": "NATIVE_"])
        start("native")
        let early: WorkBridge.Dict = ["tool": "memory_search", "arguments": ["query": "LIME76"],
                                      "turnId": "native", "callId": "early"]
        voice.receiveFixture(["type": "rpc", "method": "item/tool/call", "id": 15, "params": early])
        try require(app.activeChat?.entries.isEmpty == true, "early native delegation does not persist a fragment")
        transcript("NATIVE_REQUEST")
        try require(app.activeChat?.entries.map(\.text) == ["NATIVE_REQUEST"], "one canonical user transcript")
        try await wait("early tool waits for confirmed request") {
            voice.liveChat?.activity.completedTools.contains("memory_search") == true
        }
        voice.receiveFixture(["type": "speech"])
        voice.receiveFixture(["type": "speech"])
        transcript("嗯")
        try require(voice.turnChatID == native, "noise does not cancel native backend")
        voice.receiveFixture(audio)
        voice.receiveFixture(["type":"barge"])
        transcript("停一下")
        try require(voice.phase == .listening && voice.turnChatID == native && app.pending == native,
                    "hush speaking without canceling active tool or backend")
        voice.stop(app: app)
        try require(!voice.active && voice.finishingInChat && app.pending == native, "native detach")
        app.openChat()
        transcript("AFTER_HANGUP")
        voice.receiveFixture(["type": "pcm", "pcm": "AAA="])
        finish("native", "NATIVE_COMPLETE")
        let entries = app.desk.chats.first { $0.id == native }!.entries
        try require(entries.map(\.text) == ["NATIVE_REQUEST","NATIVE_COMPLETE"] &&
                    entries.last?.interrupted == nil && voice.phase == .idle && app.pending == nil,
                    "native completes in chat, no audio or new request")
        try voice.openFixture(app: app, memory: memory, engine: .codex)
        transcript("NO_RTP")
        start("silent")
        finish("silent", "NO_RTP_COMPLETE")
        try await wait("missing RTP tail releases text answer") { app.pending == nil }
        try require(app.activeChat?.entries.last?.text == "NO_RTP_COMPLETE", "silent answer saved")
        voice.stop()
        app.openChat()
        print("PASS both paths survive hangup and navigation without input or output leakage")
        app.homeAccess = .full
        try require(HomeVoiceController.voicePolicy(.full).contains("agent_spawn") &&
                    HomeVoiceController.voicePolicy(.full).contains("agent_status") &&
                    !HomeVoiceController.voicePolicy(.full).contains("work_send"),
                    "voice full-access policy guides agent_spawn and agent_status without retired work_send")
        try voice.openFixture(app: app, memory: memory, engine: .codex)
        transcript("RETIRED_TOOL")
        start("retired")
        let params: WorkBridge.Dict = ["tool": "work_send", "callId": "old", "turnId": "retired",
                                       "arguments": ["task": "must never run"]]
        voice.receiveFixture(["type": "rpc", "id": 1, "method": "item/tool/call", "params": params])
        try await Task.sleep(for: .milliseconds(100))
        try require(app.agentHub.launches.isEmpty && app.desk.agentRuns?.isEmpty != false, "voice rejects retired tools")
        voice.stop()
        print("PASS voice cannot dispatch Work")

        let workspace = area.appendingPathComponent("Workspace", isDirectory: true)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        let question = Entry(user: true, text: "Run a background research agent", voice: true)
        let chat = ChatLog(entries: [question])
        app.desk.chats.insert(chat, at: 0)
        app.openChat(chat.id)
        app.homeRuns[chat.id] = .init()
        app.agentHub.executor = { _, _, _, _, _, _ in
            try await Task.sleep(for: .seconds(30))
            return ("SHOULD_BE_CANCELLED", nil)
        }
        defer { app.agentHub.executor = nil; app.homeRuns.removeAll() }
        let plan = AgentChain(chat: chat.id, question: question.id, app: app)
        let spawned = try AssistantChannel.execute(
            "agent_spawn",
            args: ["task": "Background check", "directory": workspace.path, "request_id": "voice-bg-1"],
            app: app, memories: memory, chain: plan)
        guard let runID = spawned["id"] as? String, let runUUID = UUID(uuidString: runID),
              spawned["status"] as? String == "running" else {
            throw Failure.check("voice agent_spawn failed: \(spawned)")
        }
        let status = try AssistantChannel.execute(
            "agent_status", args: ["id": runID], app: app, memories: memory, chain: plan)
        try require(status["id"] as? String == runID && status["status"] as? String == "running",
                    "voice agent_status tracks active background agent")
        app.homeRuns.removeAll()
        var callbackClient = HomeChat(access: .full, sources: [], directory: workspace)
        callbackClient.fixture = area
        voice.agentCallbacks.take(plan, client: callbackClient, app: app, library: memory)
        try require(voice.agentCallbacks.hasPending(for: chat.id) &&
                    voice.agentCallbacks.displayTicketIDs(for: chat.id) == [runUUID] &&
                    app.agentHub.activeRuns(for: chat.id).map(\.id) == [runUUID],
                    "voice agent callbacks retain active run and expose pending state")
        voice.agentCallbacks.cancel(chat: chat.id)
        try await wait("voice agent callback cancelled") {
            !voice.agentCallbacks.hasPending(for: chat.id) && !app.agentHub.busy &&
                app.agentHub.runs(ids: [runUUID]).first?.status == .cancelled
        }

        // Verify completion synthesis appends a voice entry with agentReceipts and clears pending state.
        let question2 = Entry(user: true, text: "FLOW_TEST VOICE_CALLBACK_TEST", voice: true)
        let chat2 = ChatLog(entries: [question2])
        app.desk.chats.insert(chat2, at: 0)
        app.openChat(chat2.id)
        app.homeRuns[chat2.id] = .init()
        app.agentHub.executor = { _, _, _, _, _, _ in
            try await Task.sleep(for: .milliseconds(80))
            return ("VOICE_AGENT_SYNTH_RESULT", nil)
        }
        let plan2 = AgentChain(chat: chat2.id, question: question2.id, app: app)
        let spawned2 = try AssistantChannel.execute(
            "agent_spawn",
            args: ["task": "Synthesize voice briefing", "directory": workspace.path, "request_id": "voice-bg-2"],
            app: app, memories: memory, chain: plan2)
        guard let run2ID = spawned2["id"] as? String, let run2UUID = UUID(uuidString: run2ID),
              spawned2["status"] as? String == "running" else {
            throw Failure.check("voice completion agent_spawn failed: \(spawned2)")
        }
        app.homeRuns.removeAll()
        voice.agentCallbacks.take(plan2, client: callbackClient, app: app, library: memory)
        try require(voice.agentCallbacks.hasPending(for: chat2.id) &&
                    voice.agentCallbacks.displayTicketIDs(for: chat2.id) == [run2UUID],
                    "voice completion callback pending while agent runs")
        try await wait("voice agent callback synthesis finished") {
            !voice.agentCallbacks.hasPending(for: chat2.id) && !voice.agentCallbacks.hasPending
        }
        let synthesized = app.desk.chats.first(where: { $0.id == chat2.id })?.entries.last
        try require(synthesized?.user == false && synthesized?.voice == true &&
                    synthesized?.agentReceipts == [run2UUID] &&
                    synthesized?.text == "VOICE_SYNTH_DONE",
                    "voice agent callback appended synthesized reply with receipt: \(String(describing: synthesized?.text))")
        print("PASS voice agent_spawn, agent_status and VoiceAgentCallbacks handoff, cancellation and synthesis")
    }

    // Exercise a mounted SwiftUI tree in a non-ordered window, including changes after first appearance.
    private static func host<V: View>(_ content: V, app: JarvisStore, memory: MemoryStore,
                                      dark: Bool, width: Int, height: Int) -> NSWindow {
        let rect = NSRect(x: 0, y: 0, width: width, height: height)
        let window = NSWindow(contentRect: rect, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.contentView = NSHostingView(rootView: content
            .frame(width: rect.width, height: rect.height, alignment: .top)
            .background(Color(white: dark ? 0.115 : 0.975))
            .environmentObject(app).environmentObject(memory)
            .environment(\.colorScheme, dark ? .dark : .light)
            .environment(\.locale, app.locale).tint(app.accent))
        return window
    }

    private static func snapshot(_ window: NSWindow, height: Int? = nil,
                                 output: URL, name: String) async throws {
        try await Task.sleep(for: .milliseconds(500))
        guard let view = window.contentView else { throw Failure.check("missing hosted view") }
        view.layoutSubtreeIfNeeded()
        var rect = view.bounds
        if let height {
            if !view.isFlipped { rect.origin.y = rect.height - CGFloat(height) }
            rect.size.height = CGFloat(height)
        }
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(rect.width) * 2,
            pixelsHigh: Int(rect.height) * 2, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
            isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
        else { throw Failure.check("bitmap allocation") }
        rep.size = rect.size
        window.effectiveAppearance.performAsCurrentDrawingAppearance { view.cacheDisplay(in: rect, to: rep) }
        guard let png = rep.representation(using: .png, properties: [:]), png.count > 10000 else {
            throw Failure.check("empty capture \(name)")
        }
        try png.write(to: output.appendingPathComponent(name + ".png"), options: .atomic)
        print("PASS", name + ".png", rep.pixelsWide, rep.pixelsHigh)
    }

    private static func checkViews(home: URL, output: URL?) async throws {
        let app = JarvisStore(dataFolder: home.appendingPathComponent("views/desktop"))
        let memory = MemoryStore(folder: home.appendingPathComponent("views/memory"))
        app.english = false
        app.name = "小林"
        app.account = WorkAccount(signedIn: true)
        app.homeAccess = .memory
        let settings = VoiceSettings.shared
        let components = settings.localComponents
        defer {
            settings.engine = .codex
            settings.localReady = false
            settings.localComponents = components
            settings.localTotalBytes = 0
        }
        settings.localComponents = zip(components, [221183262, 643854, 170512960, 201389250]).map { item, bytes in
            VoiceLocalComponentStatus(id: item.id, titleZh: item.titleZh, titleEn: item.titleEn,
                                      ready: true, sizeBytes: Int64(bytes), sourceURL: item.sourceURL)
        }
        settings.localTotalBytes = settings.localComponents.reduce(0) { $0 + $1.sizeBytes }
        settings.localReady = true
        for dark in output == nil ? [true] : [true, false] {
            let mode = dark ? "dark" : "light"
            settings.engine = .codex
            let labels = CurrentValueSubject<Set<String>, Never>([])
            let content = PreferencePane().onPreferenceChange(VoiceOptionLabels.self) { labels.send($0) }
            let pane = host(content, app: app, memory: memory, dark: dark, width: 590, height: 828)
            defer { pane.close() }
            let codex: Set<String> = ["Codex 语音设置", "Codex 音色", "后脑推理模型"]
            let local: Set<String> = ["本地语音设置", "Melo 语速"]
            for engine in [VoiceEngineKind.codex, .local, .codex] {
                var transaction = Transaction()
                transaction.disablesAnimations = true
                withTransaction(transaction) { settings.engine = engine }
                pane.contentView?.layoutSubtreeIfNeeded()
                let expected = engine == .codex ? codex : local
                try await wait("visible \(engine) voice settings") { labels.value == expected }
                try require(settings.localReady && labels.value.contains("Melo 语速") == (engine == .local),
                            "Melo speed visibility with installed models")
                if let output, engine == .local {
                    try await snapshot(pane, output: output, name: "settings-voice-local-ready-" + mode)
                }
            }
            if let output {
                try await snapshot(pane, height: 592, output: output, name: "settings-voice-codex-ready-" + mode)
            }
            print("PASS \(mode) ready settings • Native Codex and Local Pulse controls isolated")
        }

        settings.engine = .codex
        app.composing = true
        let voice = app.voice
        // A live session can receive interim speech before allocating its first log.
        voice.active = true
        voice.phase = .listening
        try require(app.activeChat == nil && !app.hasConversationContent, "new voice landing without a log")
        voice.liveUserTranscript = "帮我"
        try require(app.hasConversationContent, "interim speech before log creation opens history")
        voice.stop()
        try voice.openFixture(app: app, memory: memory, engine: .codex)
        defer { voice.stop() }
        try require(app.activeChat?.entries.isEmpty == true && !app.hasConversationContent, "empty voice landing")
        voice.liveAssistantText = "你好"
        try require(app.hasConversationContent, "assistant speech opens history")
        voice.liveAssistantText = ""
        voice.liveChat = ChatFrame()
        try require(app.hasConversationContent, "live reply opens history")
        voice.liveChat = nil
        guard let output else { return }
        for dark in [true, false] {
            let mode = dark ? "dark" : "light"
            let conversation = Conversation().padding(.horizontal, 28).padding(.top, 66).padding(.bottom, 20)
            voice.phase = .connecting
            voice.statusDetail = "正在打开麦克风…"
            let window = host(conversation, app: app, memory: memory, dark: dark, width: 950, height: dark ? 720 : 670)
            defer { window.close() }
            try await snapshot(window, output: output, name: "home-voice-connecting-" + mode)
            voice.phase = .listening
            voice.statusDetail = ""
            voice.micLevel = 0.08
            try require(!app.hasConversationContent, "listening without a transcript stays on landing")
            try await snapshot(window, output: output, name: "home-voice-empty-" + mode)
        }
    }
}
