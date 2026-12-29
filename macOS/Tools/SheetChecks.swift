import AppKit
import SwiftUI

/// Only render synthetic data in an offscreen window. Exercise production views, including native controls.
@main @MainActor enum SheetChecks {
    static func sidebarChecks(_ home: URL) throws {
        let state = OddotStore(dataFolder: home)
        let root = home.appendingPathComponent("work-history-v1")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let peer = WorkPeerGroup(name: "Pair")
        let session = WorkRecent(id: UUID(), title: "Work", agent: .codex, cli: false, time: .now,
                                 peerGroup: peer, groupIndexed: true)
        try JSONEncoder().encode([session]).write(to: root.appendingPathComponent("index.json"))
        let history = WorkHistory()
        history.load(home)
        let chat = ChatLog(entries: [Entry(user: true, text: "A")], peerGroup: peer)
        let other = ChatLog(entries: [Entry(user: true, text: "B")])
        state.desk.chats = [chat, other]
        func page(_ archived: Bool = false) -> SidebarConversationIndex.Page {
            state.sidebarConversations.page(chats: state.desk.chats, history: history, archived: archived)
        }
        precondition(page().branches.count == 2 && page(true).branches.isEmpty)
        state.togglePin(other.id)
        precondition(page().branches.first?.id == other.id)
        state.renameChat(other.id, to: "New")
        guard case let .home(first)? = page().branches.first?.items.first else { preconditionFailure() }
        precondition(first.title == "New")
        state.archiveChat(other.id, true)
        precondition(page().archivedCount == 1 && page(true).branches.count == 1)
        history.renameSession(session.id, to: "Work 2", in: state)
        guard case let .work(row)? = page().branches.first?.items.first(where: { $0.id == session.id }) else { preconditionFailure() }
        precondition(row.displayTitle == "Work 2")
        var updated = peer
        updated.name = "Renamed group"
        history.rename(updated, in: state)
        precondition(page().branches.first?.group?.name == updated.name)
        precondition(history.archive(session.id, true, in: state))
        precondition(page().archivedCount == 2 && page(true).branches.count == 2)
        state.desk.chats.removeAll()
        precondition(page().branches.isEmpty && page(true).branches.count == 1)
        history.flush()
        print("PASS sidebar invalidation: group, pin, rename, archive, Work title, group change, Work archive, deletion")

        var value = state.desk
        value.chats = (0..<2000).map { n in
            var item = ChatLog(entries: [Entry(user: true, text: "Chat", time: Date(timeIntervalSince1970: Double((n * 47) % 2000)))])
            if n.isMultiple(of: 5) { item.archivedAt = .now }
            else if n.isMultiple(of: 53) { item.pinnedAt = .now }
            return item
        }
        state.adoptDreamDesk(value)
        func baseline() -> [RecentConversation] {
            let all = state.recentChats.map(RecentConversation.home) +
                history.rows.filter { $0.archived != true }.map(RecentConversation.work)
            return all.sorted { left, right in
                if left.pin != right.pin { return (left.pin ?? .distantPast) > (right.pin ?? .distantPast) }
                return left.at == right.at ? left.id.uuidString < right.id.uuidString : left.at > right.at
            }
        }
        let expected = RecentConversation.branches(baseline())
        precondition(page().branches.map(\.id) == expected.map(\.id) && page().archivedCount == 401)
        precondition(page().limit == max(12, expected.filter { $0.items.first?.pin != nil }.count))
        let iterations = 20
        func sample(_ work: () -> Int) -> Double {
            let start = DispatchTime.now().uptimeNanoseconds
            var guardValue = 0
            for _ in 0..<iterations { guardValue += work() }
            let duration = DispatchTime.now().uptimeNanoseconds - start
            precondition(guardValue > 0)
            return Double(duration) / 1_000_000 / Double(iterations)
        }
        let original = sample {
            let recent = baseline()
            let list = RecentConversation.branches(recent)
            return list.count + max(12, list.filter { $0.items.first?.pin != nil }.count)
                + state.archivedChats.count + history.rows.filter { $0.archived == true }.count
        }
        let cold = sample {
            state.sidebarConversations.invalidate()
            let snapshot = page()
            return snapshot.branches.count + snapshot.limit + snapshot.archivedCount
        }
        let hot = sample {
            let snapshot = page()
            return snapshot.branches.count + snapshot.limit + snapshot.archivedCount
        }
        print("PASS sidebar projection 2000 chats, 20 iterations each, ms/call old", original, "cold", cold, "warm", hot)
    }

    static func routeChecks(_ home: URL) async throws {
        let state = OddotStore(dataFolder: home)
        let root = home.appendingPathComponent("work-history-v1")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        var rows: [WorkRecent] = []
        for name in ["first", "second", "corrupt"] {
            let session = WorkSession(defaults: .standard)
            session.lines = [WorkLine(mine: true, text: name)]
            let data = try JSONEncoder().encode(session.updateSnapshot(includeTabs: false))
            let url = root.appendingPathComponent(session.address.uuidString + ".json")
            try (name == "corrupt" ? Data([0]) : data).write(to: url)
            rows.append(WorkRecent(id: session.address, title: name, agent: session.agent, cli: false,
                                   time: .now, groupIndexed: true))
        }
        try JSONEncoder().encode(rows).write(to: root.appendingPathComponent("index.json"))
        let history = WorkHistory.shared
        history.load(home)
        let tabs = WorkTabs.shared
        let before = tabs.other.count
        var replies: [String] = []
        func wait() async throws {
            for _ in 0..<200 where history.opening != nil { try await Task.sleep(for: .milliseconds(10)) }
            precondition(history.opening == nil)
        }
        let stale = history.openFromUI(rows[0].id, in: state) { _ in replies.append("stale") }
        let latest = history.openFromUI(rows[1].id, in: state) { ok in replies.append(ok ? "second" : "failed") }
        precondition(stale != nil && latest != nil && stale != latest)
        history.cancelOpen(stale)
        try await wait()
        precondition(replies == ["second"] && tabs.current.address == rows[1].id && tabs.other.count == before + 1)
        precondition(tabs.current.lines.first?.text == "second")
        history.openFromUI(rows[0].id, in: state) { _ in replies.append("stale") }
        state.openChat()
        history.openFromUI(rows[2].id, in: state) { ok in replies.append(ok ? "wrong" : "corrupt") }
        try await wait()
        precondition(replies == ["second", "corrupt"] && state.section == .oddot && tabs.other.count == before + 1)
        history.openFromUI(rows[0].id, in: state) { _ in replies.append("stale") }
        state.showSettings = true
        try await wait()
        precondition(replies.count == 2 && state.section == .oddot && tabs.other.count == before + 1)
        state.showSettings = false
        tabs.other.removeLast()
        tabs.selected = nil
        print("PASS Work history: latest click wins, old cancel ignored, Home, corrupt JSON, competing settings")

        let inbox = ReplyInbox()
        inbox.restore(home)
        let target = rows[0].id
        let first = UUID(), latestTurn = UUID()
        precondition(inbox.complete(.home(target), first) && inbox.complete(.home(target), latestTurn))
        precondition(inbox.complete(.desktop(target, "window"), UUID()))
        precondition(!inbox.unread(home: nil, work: target) && inbox.unread(home: nil, work: nil))
        inbox.seen(.home(target), through: first)
        precondition(inbox.latest(.home(target)) == latestTurn && inbox.unread(home: target, work: nil))
        inbox.seen(.home(target), through: latestTurn)
        precondition(!inbox.unread(home: target, work: nil))
        precondition(inbox.complete(.init(kind: .cli, id: target), UUID()))
        let loaded = ReplyInbox()
        loaded.restore(home)
        precondition(loaded.unread(home: nil, work: target) && !loaded.unread(home: target, work: nil))
        print("PASS unread index: desktop isolation, CLI, home, stale read, reload")
    }

    static func editorChecks() {
        let rect = NSRect(x: 0, y: 0, width: 540, height: 140)
        let window = NSWindow(contentRect: rect, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let editor = WorkTextView(frame: rect)
        editor.isEditable = true
        editor.isRichText = false
        editor.font = .systemFont(ofSize: 15)
        editor.textContainer?.widthTracksTextView = true
        editor.textContainer?.lineFragmentPadding = 0
        window.contentView = editor
        precondition(window.makeFirstResponder(editor) && window.firstResponder === editor)
        let board = NSPasteboard.withUniqueName()
        editor.fixturePasteboard = board
        defer { board.releaseGlobally(); window.contentView = nil; window.close() }
        let paste = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.command],
                                    timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                    characters: "v", charactersIgnoringModifiers: "v", isARepeat: false, keyCode: 9)!
        board.clearContents()
        let message = "测试粘贴 · Café 👋\nSecond line"
        precondition(board.setString(message, forType: .string))
        precondition(editor.performKeyEquivalent(with: paste))
        precondition(editor.string == message)
        let all = NSEvent.keyEvent(with:.keyDown, location:.zero,modifierFlags:[.command],
                timestamp:0,windowNumber:window.windowNumber,context:nil,characters:"a",
                charactersIgnoringModifiers:"a",isARepeat:false,keyCode:0)!
        precondition(editor.performKeyEquivalent(with:all))
        precondition(editor.selectedRange()==NSRange(location:0,length:message.utf16.count))
        editor.selectAll(nil)
        editor.keyDown(with: paste)
        precondition(editor.string == message)
        var received: [URL] = []
        editor.accept = { received = $0 }
        board.clearContents()
        let url = URL(fileURLWithPath: "/tmp/Oddot-preview.txt")
        precondition(board.writeObjects([url as NSURL]))
        precondition(editor.performKeyEquivalent(with: paste) && received == [url] && editor.string == message)
        var imageCount = 0
        editor.bitmap = { _ in imageCount += 1 }
        board.clearContents()
        precondition(board.setData(Data([1, 2, 3]), forType: .png))
        precondition(editor.performKeyEquivalent(with: paste) && imageCount == 1 && editor.string == message)
        print("PASS menu-free Command-V: named pasteboard, Unicode text, selection, file and bitmap routes")
        editor.textContainer?.widthTracksTextView = false
        func height(_ width: CGFloat) -> CGFloat {
            editor.textContainer?.containerSize = NSSize(width: width, height: .greatestFiniteMagnitude)
            return editor.fittingDraftHeight()!
        }
        editor.insertText(String(repeating: "Hello ", count: 18), replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
        let short = height(500)
        let narrow = height(126)
        precondition(short < narrow)
        let measured = editor.layoutPasses
        for _ in 0..<20 { precondition(height(500) == short && height(126) == narrow) }
        precondition(measured == editor.layoutPasses)
        editor.insertText("a", replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
        precondition(height(126) == 54 && editor.layoutPasses > measured)
        editor.setMarkedText("ni", selectedRange: NSRange(location: 2, length: 0), replacementRange: NSRange(location: 0, length: 1))
        precondition(editor.hasMarkedText() && editor.fittingDraftHeight() == nil)
        editor.unmarkText()
        precondition(height(126) == 54)
        print("PASS draft measurement: width hit, edit invalidation, IME composition")
    }

    static func composerChecks() async throws {
        let work = WorkSession(defaults: .standard)
        var calls: [String] = []
        func editor(_ session: WorkSession, _ marker: String) -> WorkEditor {
            let bind = Binding(get: { session.draft }, set: { session.draft = $0 })
            return WorkEditor(work: session, text: bind, focused: .constant(false), en: false,
                              submit: { calls.append(marker + session.draft) },
                              alternate: { calls.append(marker + " alternate") })
        }
        func firstEditor(_ view: NSView) -> WorkTextView? {
            if let node = view as? WorkTextView { return node }
            for child in view.subviews {
                if let node = firstEditor(child) { return node }
            }
            return nil
        }
        let box = NSRect(x: 0, y: 0, width: 500, height: 260)
        let win = NSWindow(contentRect: box, styleMask: .borderless, backing: .buffered, defer: false)
        let host = NSHostingView(rootView: editor(work, "A"))
        win.isReleasedWhenClosed = false
        win.contentView = host
        defer { win.contentView = nil; win.close() }
        try await Task.sleep(for: .milliseconds(180))
        host.layoutSubtreeIfNeeded()
        guard let v = firstEditor(host) else { preconditionFailure("No composer") }
        precondition(win.makeFirstResponder(v))
        var expected = ""
        for i in 0..<30 {
            let part = i % 2 == 0 ? "行" : "🧩"
            v.insertText(part, replacementRange: NSRange(location: expected.utf16.count, length: 0))
            expected += part
            work.objectWillChange.send()
            if i.isMultiple(of: 4) { try await Task.sleep(for: .milliseconds(5)) }
        }
        try await Task.sleep(for: .milliseconds(140))
        precondition(v.string == expected && work.draft == expected)
        v.send()
        let updated = WorkSession(defaults: .standard)
        updated.draft = "next"
        host.rootView = editor(updated, "B")
        try await Task.sleep(for: .milliseconds(180))
        host.layoutSubtreeIfNeeded()
        guard let current = firstEditor(host) else { preconditionFailure("No composer after rebind") }
        current.send()
        current.alternate()
        precondition(calls == ["A" + expected, "Bnext", "B alternate"] && work.draft == expected)
        print("PASS production SwiftUI composer: 30 rapid CJK/emoji edits during invalidations, latest actions after rebind")
    }

    static func main() async throws {
        let system = NSApplication.shared
        system.setActivationPolicy(.prohibited)
        let out = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let home = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
        let folder = home.appendingPathComponent("Library/Application Support/Oddot")
        precondition(FileManager.default.homeDirectoryForCurrentUser.resolvingSymlinksInPath() == home.resolvingSymlinksInPath())
        SystemPermissionStatus.shared = SystemPermissionStatus(probe: {
            .init(notifications: false, disk: .denied, calendar: false, accessibility: false)
        })
        editorChecks()
        try await composerChecks()
        try sidebarChecks(home.appendingPathComponent("sidebar"))
        try await routeChecks(home.appendingPathComponent("routes"))
        let state = OddotStore(dataFolder: folder.appendingPathComponent("desktop"))
        let memory = MemoryStore(folder: folder.appendingPathComponent("memory"))
        state.assistantLibrary = memory
        state.account = WorkAccount(signedIn: true)
        let planner = TodoPlanner(home: state.home)
        for port in ["", "0", "65536", "22a", " 22", "+22", "-1", "2.2"] {
            precondition(RemoteProfileEditor.parsedPort(port) == nil)
        }
        for port in [1, 22, 65535] { precondition(RemoteProfileEditor.parsedPort(String(port)) == port) }
        print("PASS invalid and boundary ports")
        precondition(!state.persist(JournalTodo(text: "Stale", privateTaskID: UUID())))
        let todo = JournalTodo(text: "Check")
        precondition(state.persist(todo))
        let disk = OddotStore(dataFolder: state.home)
        precondition(disk.desk.todos.first?.text == todo.text)
        state.searchDestination = .todo(todo.id)
        var newer = todo
        newer.text = "Updated"
        precondition(state.persist(newer))
        state.finishSearch()
        precondition(state.desk.todos.first(where: { $0.id == state.todoInspectionID })?.text == newer.text &&
                     state.searchDestination == nil && state.editTodo == nil && state.mode == .tasks)
        state.todoInspectionID = nil
        state.searchDestination = .sidebar
        state.finishSearch()
        precondition(state.editSidebar && state.searchDestination == nil)
        state.editSidebar = false
        state.searchDestination = .sidebar
        state.showSettings = true
        state.finishSearch()
        precondition(!state.editSidebar && state.searchDestination == nil)
        state.showSettings = false
        print("PASS search sheet queue, latest to-do, collision guard")
        let blocked = home.appendingPathComponent("blocked")
        try Data([0]).write(to: blocked)
        let broken = OddotStore(dataFolder: blocked)
        precondition(!broken.persist(todo) && broken.storageProblem && broken.desk.todos.isEmpty)
        print("PASS private task removed, disk round trip and failed to-do write rollback")
        let plan = TodoSchedule(prompt: "Review", date: .now.addingTimeInterval(-30), frequency: .once, web: true, todos: true)
        precondition(planner.save(plan))
        planner.executor = { prompt, web in
            precondition(!web && !prompt.contains("Use public web search"))
            return "  \n\t "
        }
        await planner.tick(state, notify: false)
        precondition(planner.jobs.first?.failed == true && planner.jobs.first?.result == nil)
        precondition(planner.jobs.first?.web == false)
        print("PASS blank schedule fallback, to-do scope prevents public web search")
        for en in [false, true] {
            state.english = en
            state.name = en ? "Lina Chen" : "林澈"
            for dark in [false, true] {
                let suffix = (en ? "-en" : "-zh") + (dark ? "-dark" : "-light")
                let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                system.appearance = appearance
                func render<V: View>(_ id: String, _ content: V) async throws {
                    let view = NSHostingView(rootView: content.environmentObject(state).environmentObject(memory)
                        .environment(\.locale, Locale(identifier: en ? "en_US" : "zh_CN"))
                        .environment(\.colorScheme, dark ? .dark : .light))
                    let size = view.fittingSize
                    precondition(size.width > 300 && size.height > 250 && size.width < 900 && size.height < 820)
                    let win = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: .borderless, backing: .buffered, defer: false)
                    win.appearance = appearance
                    win.contentView = view
                    win.isReleasedWhenClosed = false
                    defer { win.contentView = nil; win.close() }
                    try await Task.sleep(for: .milliseconds(230))
                    view.layoutSubtreeIfNeeded()
                    let box = view.bounds
                    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(box.width), pixelsHigh: Int(box.height),
                        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
                    rep.size = box.size
                    win.effectiveAppearance.performAsCurrentDrawingAppearance { view.cacheDisplay(in: box, to: rep) }
                    try rep.representation(using: .png, properties: [:])!.write(to: out.appendingPathComponent(id + suffix + ".png"))
                    print("PASS", id + suffix, Int(box.width), Int(box.height))
                    fflush(stdout)
                }
                let next = Date().addingTimeInterval(7200)
                let text = en ? "Review the usability study and share three recommendations." : "复查可用性测试记录，整理三条建议。"
                try await render("todo", TodoEditor(item: .init(text: text, due: next, priority: true, taskDomain: "life")))
                try await render("schedule", ScheduleEditor(planner: planner, job: .init(prompt: text, date: next, frequency: .weekdays)))
                try await render("invalid-date", ScheduleEditor(planner: planner, job: .init(prompt: text, date: .now.addingTimeInterval(-90))))
                let record = MemoryRecord(title: en ? "Product experience" : "产品体验", body: text, category: .tasks)
                try await render("memory", MemoryEditor(initial: record, fixedTopic: true) { _ in })
                try await render("remote", RemoteProfileEditor(host: .init(id: UUID().uuidString)))
                try await render("settings", PreferencePane())
                // Offscreen pairing from a disposable profile. No listener or relay connection.
                let gateway = MobileGateway(root: home.appendingPathComponent("mobile" + suffix), loopback: true)
                gateway.store.onConfigurationChanged = nil
                gateway.store.onInvitationChanged = nil
                func mobilePanel() -> some View {
                    MobileSettingsView(gateway: gateway)
                        .frame(width: en ? 604 : 538, height: 568).padding(12).sheetTint(state.accent)
                }
                try await render("mobile", mobilePanel())
                try gateway.store.configure(relayURL: "https://relay.example.invalid", accessToken: "")
                try gateway.store.setEnabled(true)
                let invitation = try gateway.store.pairing(lan: "", name: "Demo Mac")
                try await render("pairing", mobilePanel())
                precondition(gateway.store.qrImage != nil && gateway.store.invitation?.rid == invitation.rid)
                precondition(gateway.port == nil && !gateway.relayConnected)
                try gateway.store.setEnabled(false)
                try await render("sidebar", SidebarEditor(layout: state.sidebar))
                try await render("work", WorkTeamPanel(work: state.chatInput, draft: .constant("")))
                try await render("sources", ReviewSourcesSheet(items: ConnectorInfo.catalog, initial: .init(ReviewActivitySelection.standard)) { _ in })
                try await render("wecom", ExtraSourcePanel(source: ExtraSource.native.first { $0.id == "wecom" }!))
                try await render("archive", AutoArchiveSheet())
                try await render("search", QuickSearch())
            }
        }
    }
}
