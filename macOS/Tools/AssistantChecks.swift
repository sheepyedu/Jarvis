import Foundation

/// Synthetic fixtures only. The MCP child takes the same entry point as the application.
@main enum AssistantChecks {
    @MainActor static func main() async {
        do { try await run() }
        catch {
            // A protected draft or a busy client is a normal test failure.
            // Unwind the fixture directory and avoid a crash report containing tool data.
            print("FAIL assistant check", String(describing:type(of:error)),String(describing:error).prefix(110))
            exit(1)
        }
    }
    @MainActor static func run() async throws {
        DreamHarness.runIfRequested()
        MemoryTools.runIfRequested()
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("AssistantTests-" + UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: root) }
        #if JARVIS_ASSISTANT_FIXTURE
        if CommandLine.arguments.contains("--home-delivery") {
            try await homeDelivery(root.appendingPathComponent("delivery"))
            return
        }
        if CommandLine.arguments.contains("--home-routing") {
            try await DispatchChecks.run(root: root)
            try await ChannelChecks.run(root: root)
            try await NotificationChecks.run(root: root)
            try await QuestionChecks.run(root: root)
            try await agentDispatchFlow(root: root)
            return
        }
        try MultiAccountChecks.run(root: root)
        if CommandLine.arguments.contains("--accounts-only") { return }
        if CommandLine.arguments.count == 1 || CommandLine.arguments.contains("--recovery-only") || CommandLine.arguments.contains("--hooks-only") {
            try await ModelInputHookChecks.run(root)
            try await HookObservationChecks.run(root)
            if CommandLine.arguments.contains("--hooks-only") { return }
            try await sentAttachments(root.appendingPathComponent("attachments"))
            try await concurrentChats(root.appendingPathComponent("concurrent"))
        }
        if CommandLine.arguments.contains("--recovery-only") {
            try TransactionChecks.run(root: root)
            try await RecoveryBoundaryChecks.run(root: root)
            try await RuntimeChecks.run(root: root)
            try await CompletionChecks.run(root: root)
            return
        }
        if CommandLine.arguments.contains("--regional-inputs") {
            try DreamInputChecks.run(root:root)
            print("PASS regional inputs",TimeZone.current.identifier)
            return
        }
        if CommandLine.arguments.contains("--first-index-scale") {
            try FirstDreamChecks.index(count:184675)
            try await FirstDreamChecks.run(root,scale:true)
            return
        }
        if CommandLine.arguments.contains("--first-index-only") {
            try await FirstDreamChecks.run(root)
            return
        }
        if CommandLine.arguments.contains("--loopback-questions") {
            try await QuestionChecks.loopback(root)
            return
        }
        #endif
        let base = root.appendingPathComponent("manifest/desktop")
        let time = Date()
        let row = DreamEvidence(ref: "sample", source: "notes", date: time, title: "title", text: "body", mine: true)
        let pending = try DreamManifest.sync(home: base, at: time, rows: [row], seen: [:])
        precondition(pending.stored == 1 && pending.pending == 1 && pending.repaired == 0)
        let processed = try DreamManifest.sync(
            home: base, at: time, rows: [row],
            seen: [row.ref: DreamStamp(at: time, signature: DreamStamp.signature(row))])
        precondition(processed.stored == 1 && processed.pending == 0)
        let changed = DreamEvidence(
            ref: "sample", source: "notes", date: time, title: "title", text: "new", mine: true)
        let report = try DreamManifest.sync(home: base, at: time, rows: [changed], seen: [:])
        let inspected = try DreamManifest.totals(home: base)
        precondition(report.pending == 1 && report.repaired == 1 && inspected == report)
        print("PASS: manifest, pending, commit, revision, read-only reopen")
        let cliHome = root.appendingPathComponent("managed cli")
        func install(_ suffix:String) throws -> String {
            let file=cliHome.appendingPathComponent(suffix)
            try fm.createDirectory(at:file.deletingLastPathComponent(),withIntermediateDirectories:true)
            try Data("#!/bin/sh\nexit 0\n".utf8).write(to:file)
            try fm.setAttributes([.posixPermissions:0o700],ofItemAtPath:file.path)
            return file.path
        }
        for dir in [".nvm/versions/node/v9.0.0/bin",".nvm/versions/node/v20.0.0/bin",".local/share/mise/shims",".volta/bin"] {
            let path=try install(dir+"/codex")
            _ = try install(dir+"/node")
            precondition(WorkBridge.managedCLI("codex",home:cliHome,environment:[:]) == path)
            precondition(WorkBridge.childPath(for:path).hasPrefix(cliHome.appendingPathComponent(dir).path + ":"))
        }
        let custom=try install("npm-user/bin/codex")
        precondition(WorkBridge.managedCLI("codex",home:cliHome,environment:["NPM_CONFIG_PREFIX":cliHome.path+"/npm-user"])==custom)
        precondition(WorkBridge.managedCLI("codex",home:cliHome,environment:[:],selected:custom)==custom)
        precondition(WorkBridge.managedCLI("bad",home:cliHome,environment:[:]) == nil)
        precondition(!WorkBridge.executable(cliHome.path))
        precondition(WorkBridge.resolve("codex")?.hasSuffix("mock-assistant") == true)
        print("PASS managed CLI discovery, npm, nvm versions, mise, Volta, selected, node and mock isolation")
        try DreamInputChecks.run(root: root)
        try EditChecks.run(root: root)
        try SetupChecks.changes(root)
        try await ConsolidationChecks.run(root: root)
        try TransactionChecks.run(root: root)
        try await NotificationChecks.run(root: root)
        try await QuestionChecks.run(root: root)
        try await RuntimeChecks.run(root: root)
        try await RecoveryBoundaryChecks.run(root: root)
        try await SetupChecks.run(root: root)
        try await DispatchChecks.run(root: root)
        try await ChannelChecks.run(root: root)
        try await queueTest(root.appendingPathComponent("queued/desktop"))
        try await homeDelivery(root.appendingPathComponent("delivery"))
        try await firstRun(root: root.appendingPathComponent("first"))
        #if JARVIS_ASSISTANT_FIXTURE
            try await FirstDreamChecks.run(root)
            try await CompletionChecks.run(root: root)
            try await cliFlow(root: root.appendingPathComponent("cli"))
        #endif
        try await authorization(root: root.appendingPathComponent("revoke"))
        print("PASS: evidence windows, edits, dispatch, stdio, initial memories, resume, reviews and scope")
    }

    @MainActor static func sentAttachments(_ root: URL) async throws {
        let desktop = root.appendingPathComponent("desktop")
        let app = JarvisStore(dataFolder: desktop)
        app.homeAccess = .selected
        app.chatInput.agent = .codex
        app.chatInput.options = .standard(.codex)
        let a = root.appendingPathComponent("A/对照.csv")
        let b = root.appendingPathComponent("B/对照.csv")
        for (url, row) in [(a, "青禾,31"), (b, "冬桐,12")] {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(row.utf8).write(to: url)
        }
        for files in [[a], [b, a]] {
            app.chatInput.attach(files)
            app.draft = "WORKER_CODEX"
            app.send(records: [])
            for _ in 0..<300 where app.chatInput.pendingTransfers > 0 || app.pending != nil {
                try await Task.sleep(for: .milliseconds(30))
            }
            guard app.chatInput.pendingTransfers == 0, app.chatInput.files.isEmpty, app.pending == nil, app.failed == nil,
                  app.activeChat?.entries.last?.text == "HOME_FIXTURE" else { throw WorkIssue.noAnswer }
        }
        let saved = JarvisStore(dataFolder: desktop)
        saved.openChat(app.chatID)
        let entries = saved.activeChat?.entries ?? []
        // A bookmark may resolve /var as /private/var. Compare the files themselves.
        func sameFile(_ actual: URL?, _ expected: URL) -> Bool {
            var left = stat(), right = stat()
            guard let actual, stat(actual.path, &left) == 0, stat(expected.path, &right) == 0 else { return false }
            return left.st_dev == right.st_dev && left.st_ino == right.st_ino
        }
        guard entries.count == 4, entries[0].attachments == ["对照.csv"],
              entries[2].attachments == ["对照.csv", "对照.csv"],
              sameFile(entries[0].attachment(at: 0)?.url, a),
              sameFile(entries[2].attachment(at: 0)?.url, b),
              sameFile(entries[2].attachment(at: 1)?.url, a) else { throw WorkIssue.failed }
        var temporary = Entry(user: true, text: "")
        temporary.setAttachments([a, b], temporary: [a], pastedImage: "粘贴图片")
        precondition(temporary.attachment(at: 0) == nil && sameFile(temporary.attachment(at: 1)?.url, b))
        print("PASS J37 sent attachments survive replies and reload, including duplicate filenames and temporary slots")
    }

    @MainActor static func concurrentChats(_ root: URL) async throws {
        let desktop = root.appendingPathComponent("desktop")
        let app = JarvisStore(dataFolder: desktop)
        app.homeAccess = .selected
        app.chatInput.agent = .codex
        app.chatInput.options = .standard(.codex)
        defer { app.cancelAllChats() }

        func waitFor(_ label: String, _ ready: () -> Bool) async throws {
            for _ in 0..<400 {
                if ready() { return }
                try await Task.sleep(for: .milliseconds(25))
            }
            print("FAIL multi-chat", label)
            throw WorkIssue.timeout
        }
        func start(_ tag: String) throws -> UUID {
            app.startNewChat()
            precondition(app.pending == nil && app.liveChat == nil && app.guideDriver == nil)
            let file = root.appendingPathComponent(tag + "/same.csv")
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("FILE_TOKEN_\(tag)".utf8).write(to: file)
            app.chatInput.attach([file])
            app.draft = "MULTICHAT_" + tag
            app.send(records: [])
            let id = app.chatInput.address
            guard app.isChatPending(id), app.pending == id,
                  app.chatInput.pendingTransfers == 1, app.activeChat == nil else { throw WorkIssue.failed }
            return id
        }
        func finish(_ chat: UUID, tag: String) throws {
            app.openChat(chat)
            guard app.liveChat?.text == "LIVE_" + tag else { throw WorkIssue.noAnswer }
            app.draft = "FINISH_" + tag
            guard app.enqueueHome(), let item = app.upNext.first, app.canGuide(item) else { throw WorkIssue.failed }
            app.guide(item)
        }
        // Switch before the first bitmap job has even entered its decoder.
        let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jRZkAAAAASUVORK5CYII=")!
        app.chatInput.loadImage(png)
        let parked = app.chatInput.attachments
        precondition(parked.pendingTransfers == 1)
        let a = try start("A")
        let b = try start("B")
        precondition(app.unsentChats.contains { $0.id == a } && app.chatInput.pendingTransfers == 1)
        try await waitFor("parked image and overlapping file preparation") {
            parked.pendingTransfers == 0 && app.chatInput.pendingTransfers == 0 && app.unsentChats.count == 1
        }
        precondition(app.chatID == b && app.unsentChats[0].input.attachments === parked)
        precondition(parked.files.count == 1 && app.chatInput.files.isEmpty)
        precondition(a != b && app.isChatPending(a) && app.isChatPending(b))
        let request = app.homeRuns[b]
        app.draft = "keep this draft"
        app.send(records: [])
        precondition(app.homeRuns[b] === request && app.activeChat?.entries.count == 1 && app.draft == "keep this draft")
        try await waitFor("both streams") {
            app.liveFrame(for: a)?.text == "LIVE_A" && app.liveFrame(for: b)?.text == "LIVE_B"
                && app.homeRuns[a]?.driver?.canGuide == true && app.homeRuns[b]?.driver?.canGuide == true
        }
        let mobile = ChatLog()
        let accepted = await app.sendFromMobile(mobile, message: "WORKER_CODEX", memories: [], records: [], singleAction: true)
        precondition(accepted)
        precondition(app.isChatPending(mobile.id) && app.chatID == b && app.chatInput.address == b)
        try await waitFor("independent mobile reply") { !app.isChatPending(mobile.id) }
        precondition(app.desk.chats.first { $0.id == mobile.id }?.entries.last?.text == "HOME_FIXTURE")
        precondition(app.draft == "keep this draft" && app.liveChat?.text == "LIVE_B")
        // A notification can park a landing draft while both chats stream.
        // A reminder reply must start fresh even when that draft has files.
        app.startNewChat()
        let savedFile = root.appendingPathComponent("B/same.csv")
        let memory = UUID()
        app.draft = "parked"
        app.chosen = [memory]
        app.chatInput.attach([savedFile])
        precondition(ReplyDestination.home(b).reveal(in: app))
        guard let saved = app.unsentChats.first?.id else { throw WorkIssue.failed }
        app.ask("WORKER_CODEX")
        precondition(app.chatInput.files.isEmpty && app.chosen.isEmpty)
        app.send(records: [])
        guard let reminder = app.chatID else { throw WorkIssue.failed }
        try await waitFor("independent reminder") { !app.isChatPending(reminder) }
        precondition(app.activeChat?.entries.last?.text == "HOME_FIXTURE")
        app.resumeUnsentChat(saved)
        precondition(app.draft == "parked" && app.chosen == [memory] && app.chatInput.files == [savedFile])
        app.draft = ""
        app.chosen = []
        app.chatInput.removeFiles()
        try finish(a, tag: "A")
        app.openChat(b)
        try await waitFor("background reply") { !app.isChatPending(a) }
        precondition(app.pending == b && app.liveChat?.text == "LIVE_B" && app.draft == "keep this draft")
        try finish(b, tag: "B")
        try await waitFor("second reply") { !app.hasPendingChats }
        let reloaded = JarvisStore(dataFolder: desktop)
        for (id, tag) in [(a, "A"), (b, "B")] {
            reloaded.openChat(id)
            let entries = reloaded.activeChat?.entries ?? []
            guard entries.map(\.text) == ["MULTICHAT_" + tag, "FINISH_" + tag, "REPLY_" + tag],
                  let file = entries[0].attachment(at: 0)?.url,
                  try String(contentsOf: file, encoding: .utf8) == "FILE_TOKEN_" + tag else { throw WorkIssue.failed }
        }

        app.resumeUnsentChat(app.unsentChats[0].id)
        precondition(app.chatInput.attachments === parked && app.chatInput.files.count == 1)
        app.chatInput.removeFiles()
        app.openChat(a)
        app.chatInput.loadImage(png)
        app.openChat(b)
        try await waitFor("named draft") { app.inputDrafts[a]?.attachments.pendingTransfers == 0 }
        precondition(app.chatInput.files.isEmpty)
        app.openChat(a)
        precondition(app.chatInput.files.count == 1 && app.chatInput.error == nil)
        app.chatInput.removeFiles()

        let stopped = try start("A")
        let background = try start("B")
        try await waitFor("restart streams") {
            app.liveFrame(for: stopped)?.text == "LIVE_A" && app.liveFrame(for: background)?.text == "LIVE_B"
        }
        app.openChat(stopped)
        app.cancel()
        precondition(!app.isChatPending(stopped) && app.liveChat == nil && app.isChatPending(background))
        app.draft = "WORKER_CODEX"
        app.send(records: [])
        try await waitFor("same-chat replacement") { !app.isChatPending(stopped) }
        precondition(app.activeChat?.entries.map(\.text) == ["MULTICHAT_A", "WORKER_CODEX", "HOME_FIXTURE"])
        app.startNewChat()
        let broken = root.appendingPathComponent("invalid.csv")
        try Data([0]).write(to: broken)
        app.chatInput.attach([broken])
        app.send(records: [])
        try await waitFor("attachment failure") { app.pending == nil }
        precondition(app.chatID == nil && app.chatInput.files == [broken] && app.chatInput.error != nil)
        app.chatInput.removeFiles()
        app.draft = "QA_PROVIDER_FAILURE"
        app.send(records: [])
        try await waitFor("provider failure") { app.pending == nil }
        precondition(app.failed != nil && app.activeChat?.entries.last?.failure != nil)
        app.openChat(background)
        precondition(app.failed == nil && app.liveChat?.text == "LIVE_B")
        let foreground = try start("A")
        try await waitFor("foreground submitted") { app.activeChat?.id == foreground }
        app.removeChat(background)
        precondition(!app.isChatPending(background) && app.isChatPending(foreground) && app.activeChat?.id == foreground)
        app.cancel()

        app.homeAccess = .full
        for _ in 0..<2 {
            app.startNewChat()
            app.draft = "cancel on revoke"
            app.send(records: [])
        }
        precondition(app.homeRuns.count == 2)
        app.homeAccess = .selected
        precondition(!app.hasPendingChats)

        // Cancel before the file reader gets its first turn. A replacement
        // owns the same address and file, even if the old task resumes later.
        let folder = app.saveChatFolder(name: "Preflight")!
        app.startNewChat(in: folder)
        let placeholder = app.chatInput.address
        app.chatInput.attach([savedFile])
        app.draft = "DO_NOT_PUBLISH"
        app.send(records: [])
        let preparing = app.homeRuns[placeholder]
        precondition(preparing?.preparation != nil && app.chatInput.pendingTransfers == 1)
        app.send(records: [])
        precondition(app.homeRuns[placeholder] === preparing)
        app.cancel()
        precondition(app.pending == nil && app.chatInput.pendingTransfers == 0 && app.chatInput.files == [savedFile])
        app.draft = "WORKER_CODEX"
        app.send(records: [])
        precondition(app.homeRuns[placeholder] !== preparing)
        app.startNewChat()
        app.draft = "keep in front"
        try await waitFor("preparation replacement in background") { !app.isChatPending(placeholder) }
        let committed = JarvisStore(dataFolder: desktop)
        let sent = committed.desk.chats.first { $0.id == placeholder }
        precondition(sent?.entries.map(\.text) == ["WORKER_CODEX", "HOME_FIXTURE"])
        precondition(committed.desk.chatFolders?.first(where: { $0.id == folder })?.members == [.home(placeholder)])
        precondition(app.chatID == nil && app.draft == "keep in front" && !app.unsentChats.contains { $0.id == placeholder })

        // Model edits inherit materials from their originating channel, never
        // from whichever conversation happens to be visible.
        let library = MemoryStore(folder: root.appendingPathComponent("memory"))
        app.homeAccess = .full
        app.desk.chats[app.desk.chats.firstIndex { $0.id == a }!].materialRefs = ["materialA"]
        app.desk.chats[app.desk.chats.firstIndex { $0.id == b }!].materialRefs = ["materialB"]
        app.openChat(b)
        let origin = app.desk.chats.first { $0.id == a }!
        let chain = AgentChain(chat: a, question: origin.entries[0].id, app: app)
        _ = try AssistantChannel.execute("memory_create", args: ["category": "knowledge", "title": "From A", "body": "A"],
                                         app: app, memories: library, chain: chain)
        _ = try AssistantChannel.execute("todo_create", args: ["text": "Follow up A"],
                                         app: app, memories: library, chain: chain)
        precondition(library.records.first { $0.title == "From A" }?.exposedSources == ["materialA"])
        let proofs = app.desk.todos.first { $0.text == "Follow up A" }?.proofs ?? []
        precondition(proofs.contains { $0.appID == "jarvis" })
        precondition(proofs.filter { $0.appID == MaterialDream.source }.map(\.id) == ["materialA"])
        print("PASS concurrent file prompts, live streams, steering, reload, reentry, stop/restart, failure, deletion and access revocation")
    }

    @MainActor static func homeDelivery(_ root: URL) async throws {
        precondition(WorkBridge.resolve("codex")?.hasSuffix("mock-assistant") == true)
        let app = JarvisStore(dataFolder: root.appendingPathComponent("desktop"))
        let library = MemoryStore(folder: root.appendingPathComponent("memory"))
        app.assistantLibrary = library
        app.homeAccess = .selected
        app.chatInput.agent = .codex
        app.chatInput.options = .standard(.codex)
        let chat = ChatLog()
        app.desk.chats = [chat]
        app.openChat(chat.id)
        let start = Date().addingTimeInterval(-1)
        func userInputs() throws -> [String] {
            let batch = try DreamInputs.read(root: root, sources: ["jarvis"], start: start,
                                             end: Date().addingTimeInterval(1), project: root)
            precondition(batch.unavailable.isEmpty)
            return batch.rows.filter { $0.mine == true && $0.sessionRef != nil }.map(\.text)
        }
        func waitForDelivery() async throws {
            for _ in 0..<400 {
                if app.pending == nil && app.chatInput.pendingTransfers == 0 { return }
                try await Task.sleep(for: .milliseconds(25))
            }
            throw WorkIssue.timeout
        }

        // The raw draft fits. Escaping the backslashes in the JSON request doubles its size.
        let escaped = String(repeating: "\\", count: 260_000)
        app.draft = escaped
        app.send(records: [])
        precondition(app.pending == nil && app.draft == escaped && app.activeChat?.entries.isEmpty == true)

        // An input filter can exceed the byte budget even with a short draft.
        let hooks = JarvisHookRegistry.shared
        hooks.setTesting([.modelInput])
        await hooks.register(point: .modelInput, id: "home-oversize") { payload in
            var out = payload
            out.body = Data(repeating: 65, count: HomeChat.requestByteLimit + 1)
            return out
        }
        app.draft = "short"
        app.send(records: [])
        try await waitForDelivery()
        let mobile = ChatLog()
        let mobileAccepted = await app.sendFromMobile(mobile, message: "short", memories: [], records: [], singleAction: true)
        precondition(!mobileAccepted && !app.isChatPending(mobile.id) && !app.desk.chats.contains { $0.id == mobile.id })
        hooks.setTesting([])
        await hooks.unregister(point: .modelInput, id: "home-oversize")
        precondition(app.draft == "short" && app.activeChat?.entries.isEmpty == true && app.chatInput.error != nil)

        // Only expanding the text file pushes this request over the limit.
        let file = root.appendingPathComponent("notes.txt")
        try Data(repeating: 65, count: 90_000).write(to: file)
        let memory = MemoryRecord(title: "Delivery", body: "Reference", category: .knowledge)
        precondition(library.save(memory))
        app.chatInput.files = [file]
        app.send(records: [])
        app.draft = "edited during file preparation"
        try await waitForDelivery()
        precondition(app.draft == "edited during file preparation" && app.chatInput.files == [file])
        app.draft = String(repeating: "a", count: 440_000)
        app.quoteCode("let value = 1", language: "swift")
        app.chosen = [memory.id]
        app.chatInput.temporaryFiles.insert(file)
        let original = app.draft
        app.send(records: library.records)
        precondition(app.chatInput.pendingTransfers > 0 && app.activeChat?.entries.isEmpty == true)
        try await waitForDelivery()
        precondition(app.draft == original && app.composer.references.count == 1 &&
            app.chosen == [memory.id] && app.chatInput.files == [file] && app.chatInput.temporaryFiles.contains(file))

        // Drain the same rejected request without overwriting a new draft in the composer.
        app.homeRuns[chat.id] = .init()
        precondition(app.enqueueHome())
        app.homeRuns[chat.id] = nil
        app.draft = "new draft"
        app.drainHome(chat.id)
        precondition(app.chatInput.pendingTransfers > 0)
        try await waitForDelivery()
        guard let card = app.upNext.first else { throw WorkIssue.failed }
        precondition(app.upNext.count == 1 && card.text == original && card.files == [file] && card.memories == [memory.id])
        precondition(app.draft == "new draft" && app.chatInput.files.isEmpty && app.chosen.isEmpty)
        let rejected = try userInputs()
        precondition(rejected.isEmpty && app.activeChat?.entries.isEmpty == true)

        app.draft = ""
        app.dequeueHome(card, edit: true)
        precondition(app.draft == original && app.chosen == [memory.id] && app.chatInput.files == [file])
        app.draft = "WORKER_CODEX"
        app.send(records: library.records)
        try await waitForDelivery()
        let accepted = try userInputs()
        precondition(app.activeChat?.entries.map(\.text) == ["WORKER_CODEX", "HOME_FIXTURE"])
        precondition(accepted == ["WORKER_CODEX"] && app.upNext.isEmpty && app.draft.isEmpty)
        print("PASS Home delivery preserves oversized drafts and queue cards, only successful retry reaches Dreaming")

        // A file-capable client gets the complete code through one private file.
        // With tools disabled the same draft must not silently lose its code.
        app.openChat()
        let folder = root.appendingPathComponent("HomeRunFixture")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        app.chatInput.folder = folder
        app.draft = "QA_CODE_FILE"
        for i in 0..<15 {
            app.quoteCode("// FILENAME_BOUNDARY \(i)\n" + String(repeating: "let abc = 1\n", count: 2350),
                          language: "swift")
        }
        let quoted = app.draft
        precondition(quoted.utf8.count < HomeChat.requestByteLimit)
        app.send(records: library.records)
        try await waitForDelivery()
        precondition(app.draft == quoted && app.pending == nil && app.chatID == nil)
        app.homeAccess = .full
        app.send(records: library.records)
        try await waitForDelivery()
        precondition(app.activeChat?.entries.map(\.text) == [quoted, "FILE_OK"])
        let path = try String(contentsOf: folder.appendingPathComponent("observed-quote-path"), encoding: .utf8)
        precondition(!FileManager.default.fileExists(atPath: path))
        let inputs = try userInputs()
        precondition(inputs.count == 2 && inputs.contains("QA_CODE_FILE"))
        print("PASS Home long code references use a temporary file, preserve all cards and only import the user body")
    }

    @MainActor static func queueTest(_ home: URL) async throws {
        let app = JarvisStore(dataFolder:home)
        app.homeAccess = .selected
        app.chatInput.agent = .codex
        app.chatInput.options = .standard(.codex)
        app.draft = "QA_HOME_STEER"
        app.send(records:[])
        app.draft = "QA_GUIDE"
        precondition(app.enqueueHome())
        app.draft = "WORKER_CODEX"
        precondition(app.enqueueHome())
        app.draft = "unsent draft"
        for _ in 0..<240 where app.liveChat?.activity.retry == nil { try await Task.sleep(for:.milliseconds(30)) }
        guard let frame = app.liveChat,frame.activity.retry == .overload, let first = app.upNext.first,
            app.canGuide(first) else { throw WorkIssue.noAnswer }
        let encoded = try JSONEncoder().encode(frame.activity)
        precondition(!String(decoding:encoded,as:UTF8.self).contains("PRIVATE_ERROR"))
        app.guide(first)
        for _ in 0..<400 where app.pending != nil { try await Task.sleep(for:.milliseconds(30)) }
        guard app.upNext.isEmpty,app.failed == nil,app.draft == "unsent draft",
              app.activeChat?.entries.map(\.text) == ["QA_HOME_STEER","QA_GUIDE","GUIDED","WORKER_CODEX","HOME_FIXTURE"],
              app.activeChat?.entries[2].activity?.retries == 1,app.activeChat?.entries[2].activity?.retry == nil
        else {throw WorkIssue.failed}
        app.draft = "STREAM_ABORT"
        app.send(records:[])
        app.draft = "QA_NEVER_RUN"
        precondition(app.enqueueHome())
        let chat = app.chatID!
        app.cancel()
        app.openChat()
        app.drainHome(chat)
        precondition(app.upNext.isEmpty && app.pending == nil && app.followUps.count == 1)
        app.openChat(chat)
        app.homeAccess = .full
        app.drainHome(chat)
        precondition(app.pending == nil && app.upNext.count == 1)
        app.removeChat(chat)
        precondition(app.followUps.isEmpty)
        print("PASS Home overload, sanitized retry, acknowledged steer, ordered send, preserved draft, cancel, scope and chat isolation")
    }

    #if JARVIS_ASSISTANT_FIXTURE
        @MainActor static func cliFlow(root: URL) async throws {
            let home = root.appendingPathComponent("desktop")
            let app = JarvisStore(dataFolder: home)
            let library = MemoryStore(folder: root.appendingPathComponent("memory"))
            app.assistantLibrary = library
            app.desk.chats = [
                ChatLog(entries: [Entry(user: true, text: "CLI_SOURCE", time: Date().addingTimeInterval(-50))])
            ]
            let engine = DreamingEngine(sources: { [] }, initialDays: 7)
            _ = try engine.command("dream_first", args: [:], app: app, memories: library)
            await engine.job?.value
            let outcome = try engine.command("dream_status", args: [:], app: app, memories: library)
            precondition(
                library.records.first?.title == "CLI_SEED", "Mock CLI failed: " + String(describing: outcome))
            app.draft = "CLI_REQUEST"
            app.send(records: [])
            for _ in 0..<800 where app.pending != nil { try await Task.sleep(for: .milliseconds(25)) }
            precondition(app.pending == nil && app.failed == nil)
            precondition(app.activeChat?.entries.last?.text == "CLI_DONE")
            precondition(app.activeChat?.entries.last?.tools == ["dream_status", "memory_search", "todo_create"])
            precondition(app.desk.todos.first?.text == "CLI_TASK")
            let dirs = try FileManager.default.contentsOfDirectory(
                atPath: home.appendingPathComponent("assistant-turns").path)
            precondition(dirs.isEmpty)
            print("PASS: mock CLI -> Dreaming -> Home chat -> real MCP child -> active app -> stored task")
        }
    #endif

    @MainActor static func firstRun(root: URL) async throws {
        typealias Object = [String: Any]
        let home = root.appendingPathComponent("desktop")
        let app = JarvisStore(dataFolder: home)
        let library = MemoryStore(folder: root.appendingPathComponent("memory"))
        let end = Date(timeIntervalSince1970: 1_797_652_800)
        var now = end
        var calls = 0
        var reviews = 0
        let book = BriefingStore { prompt in
            precondition(prompt.contains("PAGE_TWO") && !prompt.contains("TOO_EARLY"))
            reviews += 1
            return "Daily review \(reviews)"
        }
        let reply: (String) async throws -> String = { prompt in
            precondition(!prompt.contains("TOO_EARLY") && !prompt.contains("TOO_LATE"))
            calls += 1
            if prompt.contains("首次追溯的全局收尾") {
                precondition(calls == 4 && prompt.contains("PAGE_TWO") && prompt.contains("PAGE_ONE"))
                return #"{"edits":[],"summary":"cross-checked"}"#
            }
            let lines = prompt.split(separator: "\n")
            let evidence = try JSONSerialization.jsonObject(with: Data(lines.last!.utf8)) as! Object
            let ref = evidence["ref"] as! String
            let value = evidence["text"] as! String
            if calls == 1 {
                precondition(value == "PAGE_ONE")
            } else {
                precondition(value == "PAGE_TWO" && prompt.contains("PAGE_ONE"))
            }
            let create: Object = [
                "tool": "memory_create", "arguments": ["category": "projects", "title": "Morning", "body": value],
                "evidence": [ref],
            ]
            var edits = [create]
            if calls == 2 {
                edits.append(["tool": "todo_create", "arguments": ["text": "Do not save"], "evidence": ["invented"]])
            }
            if calls == 3 {
                edits.append(["tool": "todo_create", "arguments": ["text": "Check details"], "evidence": [ref]])
            }
            return String(decoding: try JSONSerialization.data(withJSONObject: ["edits": edits]), as: UTF8.self)
        }
        func make() -> DreamingEngine {
            DreamingEngine(book: book, pageBytes: 1, clock: { now }, sources: { [] }, initialDays: 7, answer: reply)
        }
        var engine = make()
        func call(_ name: String, _ args: Object = [:]) throws -> Object {
            try engine.command(name, args: args, app: app, memories: library)
        }
        _ = try call("dream_first")
        await engine.job?.value
        let waiting = try call("dream_status")
        precondition(waiting["status"] as? String == "waiting" && calls == 0)
        app.desk.chats = [
            ChatLog(entries: [
                Entry(user: true, text: "TOO_EARLY", time: end.addingTimeInterval(-604801)),
                Entry(user: true, text: "PAGE_ONE", time: end.addingTimeInterval(-604800)),
                Entry(user: false, text: "IGNORED", time: end.addingTimeInterval(-500)),
                Entry(user: true, text: "PAGE_TWO", time: end.addingTimeInterval(-100)),
                Entry(user: true, text: "TOO_LATE", time: end),
            ])
        ]
        _ = try call("dream_first")
        _ = try call("dream_first")
        await engine.job?.value
        let failed = try call("dream_status")
        precondition(failed["status"] as? String == "failed" && failed["processed"] as? Int == 1)
        precondition(calls == 2 && library.records.count == 1 && app.desk.todos.isEmpty)
        precondition(!library.records[0].body.contains("PAGE_TWO"))
        now = end.addingTimeInterval(3600)
        engine = make()
        _ = try call("dream_first")
        await engine.job?.value
        let done = try call("dream_status")
        precondition(done["status"] as? String == "completed" && done["processed"] as? Int == 2)
        precondition(done["created_memories"] as? Int == 1 && done["created_todos"] as? Int == 1)
        precondition(done["end_exclusive"] as? String == end.formatted(.iso8601))
        precondition(calls == 4 && library.records.count == 1 && app.desk.todos.count == 1)
        let record = library.records[0]
        precondition(record.source.contains("jarvis#") && record.body.contains("PAGE_TWO"))
        precondition(record.occurred == end.addingTimeInterval(-604800))
        precondition(record.evidenceIDs.count == 2)
        let resolved = try await DreamingEngine.evidence(
            ["ref": record.evidenceIDs[0]], app: app, selection: [])
        let appended = try await DreamingEngine.evidence(
            ["ref": record.evidenceIDs[1]], app: app, selection: [])
        precondition((appended["items"] as? [Object])?.first?["text"] as? String == "PAGE_TWO")
        let rows = resolved["items"] as? [Object]
        precondition(rows?.count == 1 && rows?[0]["text"] as? String == "PAGE_ONE")
        engine = make()
        _ = try call("dream_first")
        precondition(engine.job == nil && calls == 4)
        let path = root.appendingPathComponent("dreaming/initial-v1.json")
        let bytes = try Data(contentsOf: path)
        precondition(!String(decoding: bytes, as: UTF8.self).contains("PAGE_ONE"))
        func awaitReview() async throws {
            for _ in 0..<200 {
                let result = try call("review_status")
                if result["status"] as? String == "saved" { return }
                try await Task.sleep(for: .milliseconds(10))
            }
            preconditionFailure("review did not finish")
        }
        _ = try call("review_generate")
        _ = try call("review_generate")
        try await awaitReview()
        _ = try call("review_generate")
        precondition(reviews == 1)
        _ = try call("review_generate", ["replace": true])
        try await awaitReview()
        precondition(reviews == 2 && book.pages.values.first?.body == "Daily review 2")
        do {
            _ = try call("review_generate", ["day": "2026-02-30"])
            preconditionFailure()
        } catch {}
        let arguments = WorkBridge.arguments(.codex, access: .restricted, assistant: true)
        precondition(JarvisModel.options.allSatisfy(arguments.contains))
        precondition(arguments.contains("features.shell_tool=false") && arguments.contains("read-only"))
        for scope in HomeAccess.allCases {
            var client = HomeChat(access: scope, sources: [], directory: home)
            client.fixture = root
            client.channelID = UUID()
            client.recentContext = AssistantChannel.context(library.records)
            let args = try client.arguments()
            let prompt = try client.prompt(question: "hello", history: [], attachments: [], english: false)
            precondition(prompt.contains("PAGE_ONE") == (scope == .full))
            precondition(!prompt.contains("work_send"))
            precondition(prompt.contains("agent_spawn") == (scope == .full))
            precondition(args.joined().contains("--assistant-channel") == (scope == .full))
            precondition(JarvisModel.options.allSatisfy(args.contains))
        }
        try Data("broken".utf8).write(to: path)
        do {
            _ = try call("dream_first")
            preconditionFailure()
        } catch {}
        precondition(engine.job == nil)
    }

    @MainActor static func authorization(root: URL) async throws {
        let app = JarvisStore(dataFolder: root.appendingPathComponent("desktop"))
        let library = MemoryStore(folder: root.appendingPathComponent("memory"))
        app.desk.chats = [ChatLog(entries: [Entry(user: true, text: "Test", time: Date().addingTimeInterval(-60))])]
        let engine = DreamingEngine(sources: { [] }, initialDays: 7) { _ in
            app.homeAccess = .memory
            return #"{"edits":[]}"#
        }
        _ = try engine.command("dream_first", args: [:], app: app, memories: library)
        await engine.job?.value
        do {
            _ = try engine.command("dream_first", args: [:], app: app, memories: library)
            preconditionFailure()
        } catch {}
        app.homeAccess = .full
        let result = try engine.command("dream_status", args: [:], app: app, memories: library)
        precondition(result["status"] as? String == "failed" && library.records.isEmpty)
    }

    #if JARVIS_ASSISTANT_FIXTURE
    @MainActor static func agentDispatchFlow(root: URL) async throws {
        let fm = FileManager.default
        let area = root.appendingPathComponent("flow-e2e", isDirectory: true)
        let desk = area.appendingPathComponent("desktop", isDirectory: true)
        let memDir = area.appendingPathComponent("memory", isDirectory: true)
        let workspace = area.appendingPathComponent("Workspace", isDirectory: true)
        for dir in [desk, memDir, workspace] {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        }
        let app = JarvisStore(dataFolder: desk)
        let memory = MemoryStore(folder: memDir)
        app.assistantLibrary = memory
        app.homeAccess = .full
        app.account = WorkAccount(signedIn: true)
        app.chatInput.folder = workspace
        app.chatInput.agent = .codex

        func waitIdle(_ label: String) async throws {
            for _ in 0..<600 {
                if !app.hasPendingChats && !app.agentHub.busy { return }
                try await Task.sleep(for: .milliseconds(50))
            }
            preconditionFailure("timeout: \(label)")
        }

        // 1. Multi-round JarvisStore.send -> Round 1 (Codex + Claude) -> Round 2 callback (Antigravity) -> Round 3 synthesis.
        app.draft = "FLOW_TEST"
        app.send(records: memory.records)
        guard let chatID = app.chatID else { preconditionFailure("missing chatID") }
        // The failing chain and the successful chain run at the same time.
        app.openChat()
        app.draft = "FLOW_TEST_AUTH"
        app.send(records: memory.records)
        guard let authChatID = app.chatID, authChatID != chatID,
              app.isChatPending(chatID), app.isChatPending(authChatID) else { preconditionFailure("missing concurrent chain") }
        try await waitIdle("two Home agent chains")
        guard let thread = app.desk.chats.first(where: { $0.id == chatID }) else { preconditionFailure("missing chat") }
        let replies = thread.entries.filter { !$0.user }
        precondition(replies.map(\.text) == ["FIRST_DISPATCH", "SECOND_DISPATCH", "CHAIN_DONE"], "unexpected replies: \(replies.map(\.text))")
        let attached = replies.flatMap { $0.agentReceipts ?? [] }
        let runs = app.agentHub.runs(for: chatID)
        precondition(runs.count == 3 && runs.allSatisfy { $0.status == .succeeded })
        precondition(attached.count == 3 && Set(attached) == Set(runs.map(\.id)), "each ticket ID attaches once without duplicates")
        precondition(app.activeDisplayAgentRuns(for: chatID).isEmpty && !app.isWaitingForAgentSynthesis(chat: chatID))
        precondition(Set((app.desk.agentRuns ?? []).filter { $0.chat == chatID }.map(\.id)) == Set(runs.map(\.id)))

        // 2. Authorization failure triggers denyContinuation and still attaches the failed receipt to the refusal Entry.
        guard let authThread = app.desk.chats.first(where: { $0.id == authChatID }) else { preconditionFailure("missing auth chat") }
        let authRuns = app.agentHub.runs(for: authChatID)
        precondition(authRuns.count == 1 && authRuns[0].status == .failed && authRuns[0].failure == "authorization")
        let authReplies = authThread.entries.filter { !$0.user }
        precondition(authReplies.count == 2 && authReplies.last?.agentReceipts == [authRuns[0].id],
                     "denyContinuation entry attaches failed agent receipt")
        print("PASS end-to-end concurrent JarvisStore.send multi-round AgentChain callbacks, zero duplicate receipts and denyContinuation receipts")
    }
    #endif
}
