import AppKit
import SwiftUI
import WebKit

// These transparent markers exist only in the window test build. They follow
// SwiftUI layout, so a click exercises the button even if its position changes.
private final class Target: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

private struct Position: NSViewRepresentable {
    let id: String
    func makeNSView(context: Context) -> Target {
        let view = Target()
        view.identifier = NSUserInterfaceItemIdentifier(id)
        return view
    }
    func updateNSView(_ view: Target, context: Context) {}
}

extension View {
    func windowTarget(_ id: String) -> some View {
        background { Position(id: id).allowsHitTesting(false) }
    }
}

@main @MainActor enum TodoWindowChecks {
    enum Failure: Error { case failed(String) }
    static let title = "Synthetic task · 42"
    static let attachments = [
        ("投资对照.csv", "项目,原值,现值\n青禾,23,31\n白帆,18,25"),
        ("第二份对照.csv", "项目,月份,现值\n冬桐,11,12"),
    ]

    static func attachmentFiles(_ app: JarvisStore) -> [URL] {
        let profile = app.home.deletingLastPathComponent()
        return [profile.appendingPathComponent(attachments[0].0),
                profile.appendingPathComponent("Documents").appendingPathComponent(attachments[1].0)]
    }

    // Create in the first process. The window test reopens the persisted desk in the third.
    static func seedAttachments(_ app: JarvisStore) throws {
        var chat = ChatLog()
        for (url, (name, csv)) in zip(attachmentFiles(app), attachments) {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(csv.utf8).write(to: url)
            var question = Entry(user: true, text: "请核对 \(name)")
            question.setAttachments([url], temporary: [], pastedImage: "粘贴图片")
            chat.entries += [question, Entry(user: false, text: "已核对。")]
        }
        let legacy = Entry(user: true, text: "旧消息", attachments: [attachments[0].0])
        app.desk.chats = [chat, ChatLog(entries: [legacy])]
    }

    /// Locate the real rendered attachment. Use a native mouse event so the
    /// reader's trusted-click and current-session checks remain in force.
    static func attachmentHit(_ entry: Entry, part: String, in window: NSWindow) async throws -> (WKWebView, CGPoint) {
        func reader(_ view: NSView?) -> WKWebView? {
            if let web = view as? ReaderSurface.View { return web }
            for child in view?.subviews ?? [] {
                if let web = reader(child) { return web }
            }
            return nil
        }
        let bounds = """
        const row = Array.from(document.querySelectorAll('article.user')).find(el => el.dataset.id === message);
        const button = row?.querySelector('button[data-action=attachment][data-value="0"]');
        const item = button?.querySelector(part === 'clip' ? 'svg' : 'span');
        if (!item) return [];
        item.scrollIntoView({block:'nearest',inline:'nearest'});
        const rect = item.getBoundingClientRect();
        const x = rect.x + rect.width/2, y = rect.y + rect.height/2;
        return rect.width && document.elementFromPoint(x,y)?.closest('button') === button ? [x,y] : [];
        """
        for _ in 0..<150 {
            if let web = reader(window.contentView), web.alphaValue > 0 {
                let point: [NSNumber] = await withCheckedContinuation { continuation in
                    web.callAsyncJavaScript(bounds, arguments: ["message": entry.id.uuidString, "part": part],
                                            in: nil, in: .defaultClient) { result in
                        continuation.resume(returning: (try? result.get() as? [NSNumber]) ?? [])
                    }
                }
                if point.count == 2 {
                    let y = CGFloat(truncating: point[1])
                    let location = web.convert(CGPoint(x: CGFloat(truncating: point[0]), y: web.isFlipped ? y : web.bounds.height - y), to: nil)
                    if window.contentView?.hitTest(location) === web { return (web, location) }
                }
            }
            try await Task.sleep(for: .milliseconds(50))
        }
        throw Failure.failed("missing reader attachment " + part)
    }

    static func checkAttachmentButtons(in window: NSWindow, app: JarvisStore, memory: MemoryStore) async throws {
        guard app.desk.chats.count == 2 else { throw Failure.failed("missing saved chats") }
        let chat = app.desk.chats[0], other = app.desk.chats[1]
        let questions = chat.entries.filter(\.user)
        guard questions.map(\.attachments) == attachments.map({ [$0.0] }),
              let legacy = other.entries.first else { throw Failure.failed("attachment history") }
        let files = attachmentFiles(app)
        let home = FileManager.default.homeDirectoryForCurrentUser
        guard let bookmark = questions[0].attachment(at: 0),
              TranscriptFile(path: attachments[0].0, location: "").resolve(in: home) == nil,
              TranscriptFile(path: "ids.json", location: "", attachment: bookmark).resolve(in: home) == nil,
              TranscriptFile(path: attachments[0].0, location: "", attachment: bookmark)
                .resolve(in: files[1].deletingLastPathComponent()) == nil
        else { throw Failure.failed("a single attachment granted directory access") }
        func readerClick(_ entry: Entry, _ part: String) async throws {
            let (web, point) = try await attachmentHit(entry, part: part, in: window)
            try press(point, in: window, reader: web)
        }
        func expectError(_ entry: Entry, _ part: String) async throws {
            let previous = app.notify?.id
            try await readerClick(entry, part)
            try await wait("missing attachment error " + part) {
                app.notify?.id != previous && app.notify?.title.isEmpty == false
            }
            guard window.presentedDeskPanel == nil else { throw Failure.failed("opened unrelated file") }
        }
        app.openChat(chat.id)
        _ = try await attachmentHit(questions[0], part: "name", in: window)
        app.openChat(other.id)
        try await expectError(legacy, "name")
        app.mode = .tasks
        try await wait("switch page") { target("completed", window.contentView) != nil }
        app.openChat(chat.id)
        func checkPreviews(in window: NSWindow, native: Bool) async throws {
            for (question, sample) in zip(questions, attachments) {
                for part in ["name", "clip"] {
                    if native { try await click("\(part)-\(question.id)-0", in: window) }
                    else { try await readerClick(question, part) }
                    try await wait("wrong CSV for \(part) \(sample.0)") {
                        target("preview-content-" + sample.1, window.presentedDeskPanel?.contentView) != nil
                    }
                    guard let panel = window.presentedDeskPanel else { throw Failure.failed("missing preview panel") }
                    try await click("panel-close", in: panel)
                    try await wait("preview dismissal") { window.presentedDeskPanel == nil }
                }
            }
        }
        try await checkPreviews(in: window, native: false)
        let fallback = NSWindow(contentRect: window.frame, styleMask: [.titled], backing: .buffered, defer: false)
        fallback.alphaValue = 0
        fallback.ignoresMouseEvents = true
        fallback.contentView = NSHostingView(rootView: VStack {
            ForEach(questions) { entry in ChatEntryView(item: entry) }
        }.environmentObject(app).environmentObject(memory))
        fallback.orderFrontRegardless()
        defer { fallback.orderOut(nil) }
        try await checkPreviews(in: fallback, native: true)
        let original = files[0]
        try FileManager.default.removeItem(at: original)
        try await expectError(questions[0], "name")
        try Data("同名替代文件".utf8).write(to: original)
        try await expectError(questions[0], "clip")
        // Keep the same file identity but make its contents undecodable by the text preview.
        let handle = try FileHandle(forWritingTo: files[1])
        try handle.write(contentsOf: Data([0xff]))
        try handle.close()
        try await readerClick(questions[1], "name")
        try await wait("missing preview failure") { target("preview-failed", window.presentedDeskPanel?.contentView) != nil }
        guard let sheet = window.presentedDeskPanel else { throw Failure.failed("missing error panel") }
        try await click("panel-close", in: sheet)
        try await wait("error dismissal") { window.presentedDeskPanel == nil }
        print("PASS J37 home and Documents CSVs, single-file scope, relaunch, chat/page switch, four preview hits per renderer, legacy/missing/replaced/invalid errors")
    }

    // Mount the real desk and editor without starting account discovery, sync
    // or notification services. Supply a fixture title in place of typing.
    struct Fixture: View {
        @ObservedObject var app: JarvisStore
        var body: some View {
            DeskSurface().deskSheet(item: $app.editTodo) { draft in
                TodoEditor(item: filled(draft))
            }
        }
        private func filled(_ draft: JournalTodo) -> JournalTodo {
            var item = draft
            item.text = title
            return item
        }
    }

    struct ApprovalFixture: View {
        let request: MaterialApproval
        let confirmed: () -> Void
        var removing = false
        @State private var showing = false
        var body: some View {
            Button("Analyze") { showing = true }.windowTarget("material-open")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .deskSheet(isPresented: $showing, fitsOwner: true) {
                    if removing {
                        MaterialRemovalSheet(record: request.files[0], confirm: confirmed)
                    } else {
                        MaterialApprovalSheet(request: request, confirm: confirmed)
                    }
                }
        }
    }

    static func checkMaterialButtons(in window: NSWindow, app: JarvisStore) async throws {
        let item = MaterialRecord(id: UUID(), name: "Quarterly statement.md", kind: "local",
                                  updatedAt: Date(), size: 1024, fileURL: app.home.appendingPathComponent("test.md"))
        var history = DreamHistory()
        history.enqueueRepair([MaterialDream.reference(item)])
        var count = 0
        for action in ["material-defer", "material-once"] {
            let request = MaterialApproval([item], history: history, app: app)
            guard request.repairs.count == 1 else { throw Failure.failed("missing affected revision") }
            let fixture = ApprovalFixture(request: request) { count += 1 }
            window.contentView = NSHostingView(rootView: fixture.environmentObject(app))
            try await click("material-open", in: window)
            try await wait("approval sheet") { window.presentedDeskPanel != nil }
            guard let sheet = window.presentedDeskPanel, count == 0 else { throw Failure.failed("premature approval") }
            try await click(action, in: sheet)
            try await wait(action + " sheet dismissal") { window.presentedDeskPanel == nil }
            guard count == (action == "material-once" ? 1 : 0) else { throw Failure.failed("approval action count") }
        }
        var removals = 0
        for action in ["removal-cancel", "removal-confirm"] {
            let request = MaterialApproval([item], history: history, app: app)
            let fixture = ApprovalFixture(request: request, confirmed: { removals += 1 }, removing: true)
            window.contentView = NSHostingView(rootView: fixture.environmentObject(app))
            try await click("material-open", in: window)
            try await wait("removal sheet") { window.presentedDeskPanel != nil }
            guard let sheet = window.presentedDeskPanel, removals == 0 else { throw Failure.failed("premature removal") }
            try await click(action, in: sheet)
            try await wait(action + " sheet dismissal") { window.presentedDeskPanel == nil }
            guard removals == (action == "removal-confirm" ? 1 : 0) else { throw Failure.failed("removal action count") }
        }
        print("PASS real removal sheet cancels without deleting and confirms once")
        print("PASS real material approval sheet defers without sending and confirms once")
    }

    static func main() {
        let fm = FileManager.default
        let home = URL(fileURLWithPath: fm.currentDirectoryPath, isDirectory: true)
        // Foundation can spell /private/tmp as /tmp. Compare the directories,
        // not their display paths, before initializing any application store.
        var cwd = stat()
        var user = stat()
        let guardFile = home.deletingLastPathComponent().appendingPathComponent("outside")
        guard CommandLine.arguments.count == 2, stat(".", &cwd) == 0,
            stat(fm.homeDirectoryForCurrentUser.path, &user) == 0,
            cwd.st_dev == user.st_dev, cwd.st_ino == user.st_ino,
            home.path == ProcessInfo.processInfo.environment["HOME"],
            home.path == ProcessInfo.processInfo.environment["CFFIXED_USER_HOME"],
            home.lastPathComponent == "profile",
            open(guardFile.path, O_RDONLY) == -1, errno == EPERM || errno == EACCES
        else { print("FAIL missing window test isolation"); exit(1) }

        let application = NSApplication.shared
        application.setActivationPolicy(.prohibited)
        _ = NotificationCenter.default.addObserver(
            forName: NSWindow.didUpdateNotification, object: nil, queue: .main
        ) { event in
            if let window = event.object as? NSWindow, window.alphaValue != 0 {
                window.alphaValue = 0
                window.ignoresMouseEvents = true
            }
        }
        Task { @MainActor in
            do {
                try await run(CommandLine.arguments[1], fm.homeDirectoryForCurrentUser)
                exit(0)
            } catch {
                print("FAIL window check", error)
                exit(1)
            }
        }
        application.run()
        exit(1)
    }

    static func wait(_ label: String, until ready: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(8)
        while !ready() {
            guard ContinuousClock.now < deadline else { throw Failure.failed(label) }
            try await Task.sleep(for: .milliseconds(50))
        }
    }

    private static func target(_ id: String, _ view: NSView?) -> NSView? {
        guard let view else { return nil }
        if view is Target, view.identifier?.rawValue == id, !view.bounds.isEmpty { return view }
        for child in view.subviews {
            if let found = target(id, child) { return found }
        }
        return nil
    }

    static func click(_ id: String, in window: NSWindow, beforeClick: () throws -> Void = {}) async throws {
        // A newly attached hosting view can report nonempty bounds before
        // SwiftUI has moved the button to its final hit-testing location.
        var previous = NSRect.zero
        var stableSince = ContinuousClock.now
        try await wait("unavailable control " + id) {
            guard window.isVisible, let view = target(id, window.contentView) else {
                stableSince = .now
                return false
            }
            let rect = view.convert(view.bounds, to: nil)
            if rect != previous {
                previous = rect
                stableSince = .now
            }
            return stableSince.duration(to: .now) >= .milliseconds(350)
        }
        try beforeClick()
        guard !NSApp.isActive, window.windowNumber > 0, let content = window.contentView,
            let button = target(id, content), button.window === window else { throw Failure.failed(id) }
        let point = button.convert(CGPoint(x: button.bounds.midX, y: button.bounds.midY), to: nil)
        guard content.bounds.contains(content.convert(point, from: nil)) else { throw Failure.failed(id) }
        if id == "removal-confirm" {
            // Inactive sheets reject destructive mouse events. Keep that role
            // intact and press the real enabled button through local AppKit
            // accessibility. Query only this process to mount SwiftUI's AX tree.
            var role: CFTypeRef?
            let ownApp = AXUIElementCreateApplication(getpid())
            guard AXUIElementCopyAttributeValue(ownApp, kAXRoleAttribute as CFString, &role) == .success,
                  // DeskSheetSurface wraps the actual accessibility host.
                  let host = content.subviews.first(where: { button.isDescendant(of: $0) }),
                  let hit = host.accessibilityHitTest(window.convertPoint(toScreen: point)) as AnyObject?,
                  hit.accessibilityIdentifier?() == "materials.confirmRemoval",
                  hit.accessibilityRole?() == .button, hit.isAccessibilityEnabled?() == true,
                  hit.accessibilityPerformPress?() == true
            else { throw Failure.failed("removal button accessibility press") }
            return
        }
        try press(point, in: window)
    }

    static func press(_ point: CGPoint, in window: NSWindow, reader: WKWebView? = nil) throws {
        // The inactive application queue can discard synthetic events while
        // locked. Dispatch both halves locally to the real window for hit testing.
        for kind in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            guard let event = NSEvent.mouseEvent(
                with: kind, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1
            ), event.window === window else { throw Failure.failed("window event") }
            // An inactive window discards clicks for WebKit. Deliver to the
            // hit-tested view, leaving its native gesture handling intact.
            if let reader {
                if kind == .leftMouseDown { reader.mouseDown(with: event) }
                else { reader.mouseUp(with: event) }
            } else {
                window.sendEvent(event)
            }
        }
    }

    static func run(_ phase: String, _ home: URL) async throws {
        let desktop = home.appendingPathComponent("desktop")
        let folder = home.appendingPathComponent("memory")
        let receipt = home.appendingPathComponent("ids.json")
        let app = JarvisStore(dataFolder: desktop)
        let memory = MemoryStore(folder: folder)
        app.mode = .tasks
        app.assistantLibrary = memory

        // Reopen both files before binding observers, so a repair on startup
        // cannot hide an incomplete write in the preceding process.
        func verify(_ done: Bool, first: Bool = false) throws {
            let saved = JarvisStore(dataFolder: desktop)
            let library = MemoryStore(folder: folder)
            let desk = saved.desk
            guard !saved.storageProblem, !library.error, desk.todos.count == 1,
                let todo = desk.todos.first, todo.text == title, (todo.finished != nil) == done,
                todo.proofs?.first?.appID == "manual", desk.taskPairs?.count == 1,
                let pair = desk.taskPairs?.first, pair.todo == todo.id, pair.done == done,
                library.allRecords.count == 1, let row = library.records.first, row.id == pair.task,
                row.category == .tasks, row.title == title, (row.state >= 4) == done,
                TaskSync.visible(library.records, desk, at: Date(), finished: done).map(\.id) == [todo.id],
                TaskSync.visible(library.records, desk, at: Date(), finished: !done).isEmpty
            else { throw Failure.failed("persisted to-do, mirror or filter") }
            let ids = [todo.id, row.id]
            if first { try JSONEncoder().encode(ids).write(to: receipt, options: .withoutOverwriting) }
            guard try JSONDecoder().decode([UUID].self, from: Data(contentsOf: receipt)) == ids else {
                throw Failure.failed("identity changed after restart")
            }
        }

        if phase == "create" {
            guard app.desk.todos.isEmpty, memory.allRecords.isEmpty else { throw Failure.failed("dirty profile") }
        } else {
            try verify(phase == "reload")
        }
        app.bindTaskSync(memory)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1210, height: 780),
            styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        window.contentView = NSHostingView(rootView: Fixture(app: app)
            .environmentObject(app).environmentObject(memory))
        window.orderFrontRegardless()
        switch phase {
        case "create":
            try await click("add", in: window)
            try await wait("editor") { window.presentedDeskPanel != nil && app.editTodo?.text == "" }
            guard let sheet = window.presentedDeskPanel else { throw Failure.failed("panel") }
            try await click("save", in: sheet)
            try await wait("saved row") {
                window.presentedDeskPanel == nil && target("toggle", window.contentView) != nil
                    && app.desk.taskPairs?.count == 1
            }
            try verify(false, first: true)
            try seedAttachments(app)
        case "complete":
            try await click("toggle", in: window)
            try await wait("row still open") {
                app.desk.todos.first?.finished != nil && target("toggle", window.contentView) == nil
            }
            try verify(true)
        case "reload":
            try await click("completed", in: window) {
                // Check the default list after layout, immediately before changing filters.
                guard target("toggle", window.contentView) == nil else { throw Failure.failed("leaked into open") }
            }
            try await wait("missing completed row") { target("toggle", window.contentView) != nil }
            try verify(true)
            try await checkAttachmentButtons(in: window, app: app, memory: memory)
            try await checkMaterialButtons(in: window, app: app)
        default: throw Failure.failed("phase")
        }
        guard !NSApp.isActive, !app.storageProblem, !memory.error else { throw Failure.failed(phase) }
        print("PASS window", phase, "pid", getpid())
    }
}
