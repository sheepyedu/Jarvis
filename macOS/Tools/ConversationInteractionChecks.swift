import AppKit
import MetalKit
import SwiftUI

/// Run only with check-conversation-interactions.sh. Nothing targets the installed profile.
@main @MainActor enum ConversationInteractionChecks {
    static func main() async throws {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser
        guard home.path.contains("JarvisInteractions"),
            ProcessInfo.processInfo.environment["JARVIS_WORK_FIXTURE"] != nil
        else { throw CocoaError(.fileWriteNoPermission) }
        NSApplication.shared.setActivationPolicy(.accessory)
        let root = home.appendingPathComponent("Library/Application Support/Jarvis")
        let workspace = root.appendingPathComponent("Workspace")
        let desktop = root.appendingPathComponent("desktop")
        for dir in [workspace, desktop] { try fm.createDirectory(at: dir, withIntermediateDirectories: true) }
        let out = URL(fileURLWithPath: CommandLine.arguments[1])
        try fm.createDirectory(at: out, withIntermediateDirectories: true)
        let app = JarvisStore(dataFolder: desktop)
        app.english = false
        app.homeAccess = .full
        app.chatInput.toolsEnabled = true
        let memory = MemoryStore(folder: root.appendingPathComponent("memory"))
        let editor = WorkTextView(frame: NSRect(x: 0, y: 0, width: 420, height: 54))
        editor.hint = "Message"
        precondition(editor.showsHint)
        let unset = NSRange(location: NSNotFound, length: 0)
        editor.setMarkedText("da'dai", selectedRange: NSRange(location: 6, length: 0), replacementRange: unset)
        precondition(editor.hasMarkedText() && !editor.showsHint)
        editor.insertText("大大", replacementRange: unset)
        precondition(!editor.hasMarkedText() && !editor.showsHint)
        editor.string = ""
        precondition(editor.showsHint)
        editor.setMarkedText("da", selectedRange: NSRange(location: 2, length: 0), replacementRange: unset)
        editor.setMarkedText("", selectedRange: NSRange(location: 0, length: 0), replacementRange: unset)
        editor.unmarkText()
        precondition(editor.showsHint)
        print("PASS AppKit marked text, commit, clear and cancel")
        let qs = [
            AgentQuestion(id: "A", title: "First", choices: []), AgentQuestion(id: "B", title: "Next", choices: []),
        ]
        var request = AgentQuestions.Request(
            id: UUID(), destination: .home(UUID()), questions: qs, respond: { _ in true })
        request.drafts["A"] = "ready"
        precondition(request.nextUnanswered(after: "A") == "B")
        request.drafts["B"] = "ready"
        precondition(request.nextUnanswered(after: "B") == nil)
        let todo = JournalTodo(text: "核对展览清单")
        app.desk.todos = [todo]
        app.draft = "请检查"
        app.sendToJarvis(todo)
        app.sendToJarvis(todo)
        precondition(app.pending == nil && app.draft == "请检查" && app.chosen == [todo.id])
        precondition(app.chatAttachments(in: []).first?.id == todo.id && app.desk.chats.isEmpty)
        let note = DreamAttention(at: Date(), created: [todo.id], due: [], notes: [])
        let other = DreamAttention(at: Date(), created: [], due: [todo.id], notes: [])
        var history = DreamHistory()
        history.attention = [note, other]
        try history.save(app.home)
        let runtime = DreamRuntime(engine: .shared)
        precondition(runtime.markRead(note.id, app: app))
        precondition(runtime.history.attention?.first?.visible == true)
        precondition(runtime.markRead(note.id, app: app, dismiss: true))
        let loaded = try DreamHistory.read(app.home)
        precondition(loaded.attention?.filter(\.visible).map(\.id) == [other.id] && app.desk.todos[0].finished == nil)
        print("PASS next question, to-do attachment, reminder completion and reload")
        let sample = workspace.appendingPathComponent("Exhibit")
        try fm.createDirectory(at: sample, withIntermediateDirectories: true)
        try Data("demo".utf8).write(to: sample.appendingPathComponent("exhibit.md"))
        try fm.createSymbolicLink(at: workspace.appendingPathComponent("Exhibit-link"), withDestinationURL: desktop)
        let matches = try AssistantFiles.search(["directory": workspace.path, "query": "exhibit"])
        precondition((matches["items"] as? [[String: String]])?.count == 2)
        for dir in [desktop, root, workspace.appendingPathComponent("Exhibit-link")] {
            do {
                _ = try AssistantFiles.search(["directory": dir.path, "query": "exhibit"])
                preconditionFailure()
            } catch MemoryTools.Issue.unavailable {}
        }
        let stream = ChatStream()
        let call: [String: Any] = [
            "id": "x", "tool": "memory_get", "type": "dynamicToolCall",
            "arguments": ["id": "12345678-1234", "ignored": "PRIVATE"],
        ]
        stream.codex("item/started", ["item": call])
        let result = #"{"text":"PRIVATE","links":["ID"],"category":"tasks"}"#
        stream.codex(
            "item/completed",
            ["item": call.merging(["result": result, "status": "completed", "durationMs": 3]) { $1 }])
        let detail = stream.snapshot.activity.steps.first!.detail!
        precondition(
            detail.contains("tasks") && detail.contains("12345678") && detail.contains("links = 1")
                && !detail.contains("PRIVATE"))
        let failed: [String: Any] = [
            "id": "y", "tool": "file_search", "type": "mcpToolCall", "status": "completed",
            "arguments": ["directory": workspace.path, "query": "exhibit"],
            "result": ["content": [["text": #"{"error":"source_unavailable"}"#]]],
        ]
        stream.codex("item/completed", ["item": failed])
        let step = stream.snapshot.activity.steps.last!
        precondition(
            step.state == .failed && step.detail!.contains("source_unavailable") && step.detail!.contains("Workspace")
        )
        print("PASS scoped filename and folder search, symlink isolation, MCP metadata, body redaction and errors")
        let chat = ChatLog(entries: [Entry(user: true, text: "复核展览材料")])
        app.desk.chats = [chat]
        app.openChat(chat.id)
        var log = WorkJournal("main", task: "PRIVATE")
        log.members.append(.init(id: "child-one", parent: log.root, name: "Research"))
        precondition(log.homeActivity?.children.count == 1 && log.homeActivity?.primary?.task.isEmpty == true)
        var client = HomeChat(access: .full, sources: [], directory: workspace)
        client.fixture = root
        let host = try ChatHost(client)
        let tools =
            host.thread(.standard(.codex), directory: workspace, inherited: [:])["dynamicTools"] as! [[String: Any]]
        precondition(!tools.contains { ($0["name"] as? String)?.hasPrefix("work_") == true })
        precondition(ChatReturn.accepts([],marked:false,repeating:false))
        precondition(!ChatReturn.accepts([],marked:true,repeating:false))
        precondition(!ChatReturn.accepts([],marked:false,repeating:true))
        for modifier:NSEvent.ModifierFlags in [.command,.shift,.option,.control] {
            precondition(!ChatReturn.accepts(modifier,marked:false,repeating:false))
        }
        var submits=0,alternates=0
        editor.send={submits+=1};editor.alternate={alternates+=1}
        func enter(_ flags:NSEvent.ModifierFlags=[],code:UInt16=36,repeated:Bool=false){
            let key=NSEvent.keyEvent(with:.keyDown,location:.zero,modifierFlags:flags,timestamp:ProcessInfo.processInfo.systemUptime,windowNumber:0,context:nil,characters:"\r",charactersIgnoringModifiers:"\r",isARepeat:repeated,keyCode:code)!
            editor.keyDown(with:key)
        }
        editor.string=""
        enter(.shift)
        precondition(editor.string=="\n" && submits==0)
        enter();enter(code:76);enter(.command);enter(repeated:true)
        precondition(submits==2 && alternates==1)
        editor.picker={_ in true};enter()
        precondition(submits==2)
        print("PASS IME, modifiers, Shift+Return newline, Return / keypad submit once, held key and suggestion precedence")
        let window = NSWindow(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        func render<V: View>(_ body: V, _ size: NSSize, _ file: String) async throws {
            let frame = NSRect(origin: .zero, size: size)
            let view = NSHostingView(
                rootView: body.frame(width: size.width, height: size.height)
                    .background(Color(nsColor: .windowBackgroundColor))
                    .environmentObject(app).environmentObject(memory).environment(\.colorScheme, .dark))
            window.appearance = NSAppearance(named: .darkAqua)
            window.contentView = nil
            window.setContentSize(size)
            view.frame = frame
            window.contentView = view
            try await Task.sleep(for: .milliseconds(260))
            view.layoutSubtreeIfNeeded()
            precondition(!window.isVisible)
            let rep = view.bitmapImageRepForCachingDisplay(in: frame)!
            window.effectiveAppearance.performAsCurrentDrawingAppearance { view.cacheDisplay(in: frame, to: rep) }
            try rep.representation(using: .png, properties: [:])!.write(to: out.appendingPathComponent(file + ".png"))
        }
        try await render(
            DreamAttentionCard(value: note, complete: { true }, open: {}).padding(), CGSize(width: 660, height: 110),
            "reminder")
        try await render(
            AgentQuestionCard(inbox: AgentQuestions.shared, row: request), CGSize(width: 610, height: 420),
            "questions")
        try await render(AutoArchiveSheet(), CGSize(width: 590, height: 520), "archive")
        try await render(
            ChatLibraryView(delete: .constant(nil)).padding(8), CGSize(width: 240, height: 260), "sidebar")
        try await render(Conversation().padding(), CGSize(width: 850, height: 540), "conversation")
        checkQuotedCommands(app, in: window.contentView!, chat: chat.id)
        app.openChat(restoring: false)
        app.assistantLibrary = memory
        app.account = WorkAccount(signedIn: true)
        app.chatInput.folder = workspace.appendingPathComponent("HomeTeamFixture")
        app.chatInput.agent = .codex
        app.draft = "TEAM_HOST_FIXTURE"
        app.send(records: [])
        for _ in 0..<350 where app.pending != nil { try await Task.sleep(for: .milliseconds(40)) }
        let answer = app.activeChat?.entries.last
        precondition(answer?.text == "TEAM_HOST_PASS", "no Home team response")
        precondition(answer?.team?.children.map(\.id) == ["reviewer"])
        precondition(answer?.activity?.steps.contains(where: { $0.detail?.contains("count = ") == true }) == true)
        precondition(app.recentChats.contains { $0.id == app.chatID })
        // Present a readable example in the offscreen preview only.
        if let index = app.desk.chats.firstIndex(where: { $0.id == app.chatID }) {
            app.desk.chats[index].entries[0].text = "帮我核对展览清单里的链接。"
            app.desk.chats[index].entries[1].text = "已核对清单中的链接。"
            app.desk.chats[index].entries[1].team?.members[1].result = "已完成链接检查。"
        }
        if let id = answer?.activity?.id { ChatDisclosure.shared.toggle(id) }
        try await render(Conversation().padding(), CGSize(width: 850, height: 700), "home-team")
        print("PASS full Home app-server protocol, memory result, child activity, no extra sidebar entry")
        try renderDream(out)
        print("PASS offscreen UI and Metal motion")
    }

    static func checkQuotedCommands(_ app: JarvisStore, in view: NSView, chat: UUID) {
        func findEditor(_ view: NSView) -> WorkTextView? {
            if let editor = view as? WorkTextView { return editor }
            for child in view.subviews {
                if let editor = findEditor(child) { return editor }
            }
            return nil
        }
        guard let editor = findEditor(view) else { preconditionFailure("Missing conversation editor") }
        func submit(_ text: String) {
            editor.string = text
            editor.send()
        }
        for count in 0...2 {
            app.draft = ""
            for _ in 0..<count { app.quoteCode("let value = 1", language: "swift") }
            let references = app.composer.references.map(\.id)
            for pending in [false, true] {
                app.homeRuns[chat] = pending ? .init() : nil
                submit("/search")
                precondition(app.showSearch && app.upNext.isEmpty && app.pending == (pending ? chat : nil))
                app.showSearch = false
                submit("/terminal test")
                precondition(app.chatInput.error != nil && app.commandText == "/terminal test")
                precondition(app.composer.references.map(\.id) == references && app.upNext.isEmpty)
                app.chatInput.error = nil
            }
            submit("  /STOP  ")
            precondition(app.pending == nil && app.upNext.isEmpty && app.composer.text.isEmpty)
        }

        app.homeRuns[chat] = .init()
        app.draft = ""
        app.quoteCode("/stop\n/search\n/terminal test", language: "text")
        submit("解释这些命令")
        precondition(app.pending == chat && !app.showSearch && app.upNext.count == 1)
        let queued = app.upNext[0]
        let message = TranscriptQuote.Draft(queued.text)
        precondition(message.text == "解释这些命令" && message.references.first?.markdown.contains("/stop") == true)
        app.dequeueHome(queued)
        app.cancel()
        print("PASS quoted commands, busy and idle routing, retained drafts and inert quoted commands")
    }

    static func renderDream(_ out: URL) throws {
        guard let gpu = AuroraGPU.shared else { throw CocoaError(.featureUnsupported) }
        let size = CGSize(width: 840, height: 560)
        let canvas = OrbitSurface(frame: .init(origin: .zero, size: size))
        let items = ["gmail", "codex", "claude", "antigravity", "calendar", "x", "orca", "chrome"].map {
            ConnectorUpdate(ConnectorInfo($0, "Example", "Example", "", ""), at: nil, "", "")
        }
        let stream = AuroraStream()
        canvas.configure(
            OrbitCanvas(
                stream: stream, items: items, seat: .zero, editing: false, reduced: false, dark: true,
                english: false, dreaming: true, inspect: { _ in }, highlight: { _ in }))
        for i in 0..<96 {
            try autoreleasepool {
                let time = Double(i) / 24
                let background = try gpu.snapshot(size, .init(size: size, time: time, dark: true, dreaming: true))
                let context = CGContext(
                    data: nil, width: 840, height: 560, bitsPerComponent: 8, bytesPerRow: 0,
                    space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
                context.draw(background, in: CGRect(origin: .zero, size: size))
                stream.renderOrbit?(AuroraMotion(clock: time), time)
                // OrbitSurface uses AppKit's flipped, top-left coordinate system.
                context.translateBy(x: 0, y: size.height)
                context.scaleBy(x: 1, y: -1)
                canvas.layer?.render(in: context)
                let rep = NSBitmapImageRep(cgImage: context.makeImage()!)
                try rep.representation(using: .png, properties: [:])!.write(
                    to: out.appendingPathComponent(String(format: "orbit-%03d.png", i)))
            }
        }
    }
}
