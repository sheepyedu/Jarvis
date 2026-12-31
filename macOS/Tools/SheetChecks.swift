import AppKit
import SwiftUI
import WebKit

/// Only render synthetic data in an offscreen window. Exercise production views, including native controls.
@main @MainActor enum SheetChecks {
    static func searchChecks(_ home: URL) {
        precondition(QuickSearch.shortcut == KeyboardShortcut("k", modifiers: .command))
        precondition(QuickSearch.keyLabel == "K")
        let state = JarvisStore(dataFolder: home)
        let chats = (0..<7).map { index in
            ChatLog(entries: [Entry(user: true, text: "Title \(index)"),
                              Entry(user: false, text: "Message \(index)", time: Date(timeIntervalSince1970: Double(index)))],
                    archivedAt: index == 6 ? .now : nil)
        }
        let todo = JournalTodo(text: "Message 3")
        state.adoptDreamDesk(PersonalDesk(chats: chats, todos: [todo]))
        let visible = MemoryRecord(title: "Message 3", body: "", category: .projects)
        let records = [visible, MemoryRecord(title: "Message 3", body: "", category: .knowledge, isPrivate: true),
                       MemoryRecord(title: "Message 3", body: "", category: .knowledge, frozenAt: .now)]
        func results(_ text: String, _ scope: QuickSearchQuery.Scope = .all) -> [QuickSearchQuery.Row] {
            QuickSearchQuery(text: text, scope: scope).rows(in: state, memories: records)
        }
        let initial = results("  ").map(\.id)
        precondition(initial == [.link(.page(.jarvis)), .importMaterials] + chats[1...5].reversed().map { .chat($0.id) })
        precondition(results("message  3").map(\.id) == [.todo(todo.id), .memory(visible.id), .chat(chats[3].id)])
        precondition(results("Message 6", .chats).first?.detail == "Message 6")
        precondition(results("", .memories).map(\.id) == [.memory(visible.id)])
        precondition(results("Messages", .todos).isEmpty)
        precondition(results("Materials", .pages).map(\.id) == [.materials])
        // Exercise the handoff without presenting a file chooser or reading a real file.
        let windows = ChatPreviewWindows.shared
        let canPresent = windows.canPresent
        defer { windows.canPresent = canPresent }
        windows.canPresent = { false }
        state.showSettings = true
        state.searchDestination = .importMaterials
        state.finishSearch()
        precondition(!state.showingMaterials && state.searchDestination == nil)
        state.showSettings = false
        state.searchDestination = .importMaterials
        state.finishSearch()
        precondition(state.showingMaterials && state.searchDestination == nil)
        state.searchDestination = .link(.page(.jarvis))
        state.finishSearch()
        precondition(state.section == .jarvis && state.mode == .chat && state.chatID == nil)
        print("PASS global search shortcuts, filters, archive, privacy and guarded local import")
    }

    static func sidebarChecks(_ home: URL) throws {
        let state = JarvisStore(dataFolder: home)
        let chat = ChatLog(entries: [Entry(user: true, text: "A")])
        let other = ChatLog(entries: [Entry(user: true, text: "B")])
        state.desk.chats = [chat, other]
        func page(_ archived: Bool = false) -> SidebarConversationIndex.Page {
            state.sidebarConversations.page(chats: state.desk.chats, archived: archived)
        }
        precondition(page().chats.count == 2 && page(true).chats.isEmpty)
        state.togglePin(other.id)
        precondition(page().chats.first?.id == other.id)
        let pinned = QuickSearchQuery(scope: .chats).rows(in: state, memories: []).first { $0.id == .chat(other.id) }
        precondition(pinned?.icon == "pin.fill" && DeskSymbols.kubai["pin.fill"] == "pin-tilt-filled")
        precondition(DeskSymbols.kubai["pin"] == "pin-tilt" && DeskSymbols.kubai["pin.slash"] == "pin-off")
        state.renameChat(other.id, to: "New")
        precondition(page().chats.first?.title == "New")
        state.archiveChat(other.id, true)
        precondition(page().archivedCount == 1 && page(true).chats.count == 1)
        state.desk.chats.removeAll()
        precondition(page().chats.isEmpty && page(true).chats.isEmpty)
        print("PASS home sidebar: pin, rename, archive, deletion")

        var value = state.desk
        value.chats = (0..<2000).map { n in
            var item = ChatLog(entries: [Entry(user: true, text: "Chat", time: Date(timeIntervalSince1970: Double((n * 47) % 2000)))])
            if n.isMultiple(of: 5) { item.archivedAt = .now }
            else if n.isMultiple(of: 53) { item.pinnedAt = .now }
            return item
        }
        state.adoptDreamDesk(value)
        func baseline() -> [ChatLog] {
            state.recentChats.sorted { left, right in
                if left.pinnedAt != right.pinnedAt { return (left.pinnedAt ?? .distantPast) > (right.pinnedAt ?? .distantPast) }
                let leftAt = left.archivedAt ?? left.lastActive
                let rightAt = right.archivedAt ?? right.lastActive
                return leftAt == rightAt ? left.id.uuidString < right.id.uuidString : leftAt > rightAt
            }
        }
        let expected = baseline()
        precondition(page().chats.map(\.id) == expected.map(\.id) && page().archivedCount == 400)
        precondition(page().limit == max(12, expected.filter { $0.pinnedAt != nil }.count))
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
            let list = baseline()
            return list.count + max(12, list.filter { $0.pinnedAt != nil }.count) + state.archivedChats.count
        }
        let cold = sample {
            state.sidebarConversations.invalidate()
            let snapshot = page()
            return snapshot.chats.count + snapshot.limit + snapshot.archivedCount
        }
        let hot = sample {
            let snapshot = page()
            return snapshot.chats.count + snapshot.limit + snapshot.archivedCount
        }
        print("PASS sidebar projection 2000 chats, 20 iterations each, ms/call old", original, "cold", cold, "warm", hot)
    }

    static func routeChecks(_ home: URL) async throws {
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        let inbox = ReplyInbox()
        inbox.restore(home)
        let target = UUID()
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

    static func measureWindowChecks() async throws {
        // A borderless preview has no title-bar safe area and cannot catch this regression.
        let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 650),
                           styleMask: [.titled, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        win.titlebarAppearsTransparent = true
        win.titleVisibility = .hidden
        win.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: Color.clear.ignoresSafeArea(.container, edges: .top).deskPanelHost())
        host.sizingOptions = []
        win.contentView = host
        let measurement = DeskMeasurement.shared
        defer { measurement.enabled = false; win.contentView = nil; win.close() }
        measurement.enabled = true
        for size in [NSSize(width: 900, height: 650), NSSize(width: 1160, height: 720)] {
            win.setContentSize(size)
            try await Task.sleep(for: .milliseconds(120))
            host.layoutSubtreeIfNeeded()
            precondition(host.safeAreaInsets.top > 0 && measurement.visibleGrid(in: win) == host.bounds)
        }
        measurement.enabled = false
        try await Task.sleep(for: .milliseconds(120))
        precondition(measurement.visibleGrid(in: win) == nil)
        print("PASS measurement covers title bar and content after resize, and detaches when disabled")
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
        let url = URL(fileURLWithPath: "/tmp/Jarvis-preview.txt")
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
        precondition(height(126) == WorkTextView.minimumDraftHeight && editor.layoutPasses > measured)
        editor.setMarkedText("ni", selectedRange: NSRange(location: 2, length: 0), replacementRange: NSRange(location: 0, length: 1))
        precondition(editor.hasMarkedText() && editor.fittingDraftHeight() == nil)
        editor.unmarkText()
        precondition(height(126) == WorkTextView.minimumDraftHeight)
        print("PASS draft measurement: width hit, edit invalidation, IME composition")
    }

    static func composerChecks() async throws {
        final class DraftBox {
            var text: String
            init(_ text: String = "") { self.text = text }
        }
        let work = HomeComposer(defaults: .standard)
        let boxA = DraftBox()
        var calls: [String] = []
        func editor(_ session: HomeComposer, _ box: DraftBox, _ marker: String) -> WorkEditor {
            let bind = Binding(get: { box.text }, set: { box.text = $0 })
            return WorkEditor(work: session, text: bind, focused: .constant(false), en: false,
                              submit: { calls.append(marker + box.text) },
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
        let host = NSHostingView(rootView: editor(work, boxA, "A"))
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
        precondition(v.string == expected && boxA.text == expected)
        v.send()
        let updated = HomeComposer(defaults: .standard)
        let boxB = DraftBox("next")
        host.rootView = editor(updated, boxB, "B")
        try await Task.sleep(for: .milliseconds(180))
        host.layoutSubtreeIfNeeded()
        guard let current = firstEditor(host) else { preconditionFailure("No composer after rebind") }
        current.send()
        current.alternate()
        precondition(calls == ["A" + expected, "Bnext", "B alternate"] && boxA.text == expected)
        print("PASS production SwiftUI composer: 30 rapid CJK/emoji edits during invalidations, latest actions after rebind")

        // Changing chats creates a new editor. Check the first layout before
        // the run loop can deliver a deferred measurement.
        boxB.text = String(repeating: "多行草稿\n", count: 12)
        let restored = NSHostingView(rootView: editor(updated, boxB, "B").environment(\.chatFontSize, 16))
        restored.sizingOptions = []
        restored.frame = box
        win.contentView = restored
        restored.layoutSubtreeIfNeeded()
        guard let field = firstEditor(restored) else { preconditionFailure("Missing restored composer") }
        precondition(field.string == boxB.text && field.font?.pointSize == 16)
        precondition(field.enclosingScrollView?.contentSize.height == 142)
        boxB.text = ""
        restored.rootView = editor(updated, boxB, "B").environment(\.chatFontSize, 16)
        restored.layoutSubtreeIfNeeded()
        precondition(field.showsHint && field.enclosingScrollView?.contentSize.height == WorkTextView.minimumDraftHeight)
        print("PASS restored draft: first layout, chat font, empty state")
    }

    static func chatScrollChecks(_ home: URL) async throws {
        let app = JarvisStore(dataFolder: home.appendingPathComponent("desk"))
        let memory = MemoryStore(folder: home.appendingPathComponent("memory"))
        app.assistantLibrary = memory
        app.firstDream = DreamSetup(stage: .deferred)
        let chat = ChatLog(entries: (0..<14).map { Entry(user: true, text: "示例段落 \($0)") })
        app.desk.chats = [chat]
        app.openChat(chat.id)
        app.draft = String(repeating: "多行草稿\n", count: 24)
        let box = NSRect(x: 0, y: 0, width: 1024, height: 680)
        let window = NSWindow(contentRect: box, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: Conversation().padding(.horizontal, DeskInsets.side)
            .environment(\.homeTranscripts, HomeTranscriptPool()).environmentObject(app).environmentObject(memory))
        host.sizingOptions = []
        host.frame = box
        window.contentView = host
        defer { window.contentView = nil; window.close() }
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(200))
        host.layoutSubtreeIfNeeded()
        func nodes(_ v: NSView) -> [NSView] { [v] + v.subviews.flatMap(nodes) }
        let visible = nodes(host).filter { !$0.isHiddenOrHasHiddenAncestor }
        let thumbs = visible.filter { $0.identifier?.rawValue == "desk.scroll.vertical" }
        // The draft owns one native thumb. The transcript owns its own DOM rail.
        let readers = visible.compactMap { $0 as? ReaderSurface.View }
        precondition(thumbs.count == 1 && readers.count == 1 && !window.isVisible)
        let web = readers[0]
        func thumbY() async throws -> CGFloat? {
            try await withCheckedThrowingContinuation { continuation in
                web.callAsyncJavaScript("""
                    const thumb = document.querySelector('#thumb');
                    if (!thumb?.offsetHeight) return null;
                    const r = thumb.getBoundingClientRect();
                    return r.y + r.height / 2;
                    """, arguments: [:], in: nil, in: .defaultClient) { result in
                    continuation.resume(with: result.map { value in
                        (value as? NSNumber).map { CGFloat($0.doubleValue) }
                    })
                }
            }
        }
        var y = try await thumbY()
        for _ in 0..<80 where y == nil {
            try await Task.sleep(for: .milliseconds(50))
            y = try await thumbY()
        }
        guard let start = y, start > web.bounds.midY else { preconditionFailure("Reader not pinned to bottom") }
        func send(_ type: NSEvent.EventType, y: CGFloat) {
            let point = web.convert(NSPoint(x: web.bounds.maxX - 5, y: y), to: nil)
            guard let target = host.hitTest(host.superview!.convert(point, from: nil)),
                  target === web || target.isDescendant(of: web) else { preconditionFailure("Reader rail unreachable") }
            let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                                           timestamp: ProcessInfo.processInfo.systemUptime,
                                           windowNumber: window.windowNumber, context: nil, eventNumber: 1,
                                           clickCount: 1, pressure: 1)!
            switch type {
            case .leftMouseDown: target.mouseDown(with: event)
            case .leftMouseDragged: target.mouseDragged(with: event)
            case .leftMouseUp: target.mouseUp(with: event)
            default: preconditionFailure()
            }
        }
        send(.leftMouseDown, y: start)
        try await Task.sleep(for: .milliseconds(120))
        send(.leftMouseDragged, y: web.bounds.midY)
        try await Task.sleep(for: .milliseconds(120))
        send(.leftMouseUp, y: web.bounds.midY)
        try await Task.sleep(for: .milliseconds(160))
        let moved = try await thumbY()
        precondition(abs((moved ?? 0) - web.bounds.midY) < 3)
        for thumb in thumbs {
            // Start from the panel's hit test. Calling the thumb directly would
            // mask a clipped hit region in the parent conversation.
            let edge = thumb.convert(thumb.bounds, to: nil)
            let down = NSPoint(x: edge.maxX - 6, y: edge.minY + 12)
            guard let target = host.hitTest(host.superview!.convert(down, from: nil)), target === thumb,
                  let scroll = visible.compactMap({ $0 as? NSScrollView }).first(where: {
                      $0.convert($0.bounds, to: nil).contains(down)
                  }) else { preconditionFailure("Scrollbar unreachable from panel edge") }
            let clip = scroll.contentView
            precondition(!scroll.hasVerticalScroller && clip.bounds.width == scroll.bounds.width)
            let start = clip.bounds.minY
            func mouse(_ type: NSEvent.EventType, at point: NSPoint) -> NSEvent {
                NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: 0,
                                   windowNumber: window.windowNumber, context: nil, eventNumber: 1,
                                   clickCount: 1, pressure: 1)!
            }
            let destination = NSPoint(x: down.x - 30, y: edge.midY)
            target.mouseDown(with: mouse(.leftMouseDown, at: down))
            target.mouseDragged(with: mouse(.leftMouseDragged, at: destination))
            target.mouseUp(with: mouse(.leftMouseUp, at: destination))
            try await Task.sleep(for: .milliseconds(80))
            precondition(abs(clip.bounds.minY - start) > 1)
        }
        print("PASS conversation and draft edge hit testing, overlay width and drag")
    }

    private static func scrollViews(_ view: NSView) -> [NSScrollView] {
        if let viewport = view as? NSScrollView { return [viewport] }
        return view.subviews.flatMap(scrollViews)
    }

    static func typefaceChecks() {
        let suite = "JarvisTypefaceChecks." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let sample = "苹方 MiSans vivo Sans Ágypj 记忆"
        let families = DeskFontFamily.allCases.filter(\.isInstalled)
        precondition(DeskTypeface().lineHeightMultiple == nil)
        for chinese in families {
            for english in families {
                let faces = DeskTypeface(chinese: chinese, english: english)
                guard faces != DeskTypeface() else { continue }
                defaults.set(chinese.rawValue, forKey: DeskTypeface.chineseKey)
                defaults.set(english.rawValue, forKey: DeskTypeface.englishKey)
                for size: CGFloat in [11, 13, 14, 18] {
                    let font = faces.font(for: .systemFont(ofSize: size, weight: .medium))
                    let line = CTLineCreateWithAttributedString(NSAttributedString(string: sample, attributes: [.font: font]))
                    var ascent: CGFloat = 0, descent: CGFloat = 0, leading: CGFloat = 0
                    _ = CTLineGetTypographicBounds(line, &ascent, &descent, &leading)
                    let label = Text(verbatim: sample + "\n" + sample)
                        .deskFont(.system(size: size, weight: .medium)).fixedSize()
                        .deskTypography().defaultAppStorage(defaults)
                    let height = NSHostingView(rootView: label).fittingSize.height
                    precondition(height >= 2 * (ascent + descent + leading),
                                 "Clipped mixed-script text with \(faces) at \(size) pt")
                }
            }
        }
        print("PASS mixed-script line heights for \(families.count) installed font choices")
    }

    /// Expanding optional fields can make a short form scroll without reopening its panel.
    static func scrollBoundaryChecks() async throws {
        let box = NSRect(x: 0, y: 0, width: 320, height: 160)
        let win = NSWindow(contentRect: box, styleMask: .borderless, backing: .buffered, defer: false)
        win.isReleasedWhenClosed = false
        func form(_ height: CGFloat, _ edges: Edge.Set) -> some View {
            DeskScrollView { Color.white.frame(height: height) }
                .deskSheetScroll(edges)
                .padding(.horizontal, DeskSurfaceStyle.contentInset)
                .padding(.vertical, 20)
                .background(Color.white)
                .environment(\.colorScheme, .light)
        }
        let host = NSHostingView(rootView: form(20, .vertical))
        host.sizingOptions = []
        host.frame = box
        win.contentView = host
        defer { win.contentView = nil; win.close() }
        for (height, edges) in [(20.0, Edge.Set.vertical), (400, .vertical), (400, .top), (20, .vertical)] {
            host.rootView = form(height, edges)
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(120))
            let image = host.bitmapImageRepForCachingDisplay(in: box)!
            host.cacheDisplay(in: box, to: image)
            let scale = CGFloat(image.pixelsWide) / box.width
            for (edge, y) in [(Edge.Set.top, 20), (.bottom, 140)] {
                let start = Int(CGFloat(y - 2) * scale)
                let end = Int(CGFloat(y + 2) * scale)
                for x in [4, 160, 316] {
                    let visible = (start..<end).contains { row in
                        image.colorAt(x: Int(CGFloat(x) * scale), y: row)!.usingColorSpace(.sRGB)!.redComponent < 0.97
                    }
                    precondition(visible == (height > 120 && edges.contains(edge)), "Sheet boundary at \(x), \(y)")
                }
            }
        }
        print("PASS scrolling sheets separate fixed bars edge to edge only while content overflows")
    }

    /// Check the presented panel, since rendering the gallery in isolation
    /// cannot reveal a second scroll view enclosing both columns.
    static func galleryChecks(_ state: JarvisStore, _ memory: MemoryStore) async throws {
        let box = NSRect(x: 0, y: 0, width: 1024, height: 680)
        let win = NSWindow(contentRect: box, styleMask: .borderless, backing: .buffered, defer: false)
        win.isReleasedWhenClosed = false
        win.alphaValue = 0
        let host = NSHostingView(rootView: Color.clear
            .deskSheet(isPresented: .constant(true), fitsOwner: true) { DeskKitGallery() }
            .deskPanelHost().environmentObject(state).environmentObject(memory))
        host.sizingOptions = []
        host.frame = box
        win.contentView = host
        defer { win.contentView = nil; win.close() }
        for size in [box.size, NSSize(width: 560, height: 480), box.size] {
            win.setContentSize(size)
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(250))
            guard let panel = win.presentedDeskPanel?.contentView else { preconditionFailure("Missing gallery") }
            panel.layoutSubtreeIfNeeded()
            let list = scrollViews(panel)
            precondition(list.count == 1 && !list[0].hasHorizontalScroller)
            let clip = list[0].contentView
            precondition(abs(clip.bounds.minX) < 0.5 && clip.documentRect.width <= clip.bounds.width + 0.5)
            precondition(clip.bounds.width < size.width)
        }
        print("PASS gallery keeps a single vertical detail viewport at regular and compact sizes")
    }

    static func disclosureChecks() async throws {
        var title = CGRect.zero, bottom = CGFloat.zero
        let view = VStack(alignment: .leading, spacing: 0) {
            DisclosureGroup {
                Color.clear.frame(height: 80)
            } label: {
                Text("如何导入本地文件")
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { title = $0 }
            }
            Color.clear.frame(height: 1)
                .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).minY } action: { bottom = $0 }
            Spacer(minLength: 0)
        }.deskPanelHost()
        let box = NSRect(x: 0, y: 0, width: 340, height: 180)
        let win = NSWindow(contentRect: box, styleMask: .borderless, backing: .buffered, defer: false)
        win.isReleasedWhenClosed = false
        win.alphaValue = 0
        win.ignoresMouseEvents = true
        let host = NSHostingView(rootView: view)
        host.sizingOptions = []
        win.contentView = host
        win.orderFront(nil)
        defer { win.contentView = nil; win.close() }
        func click(_ x: CGFloat) async throws {
            let location = host.convert(NSPoint(x: x, y: title.midY), to: nil)
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                win.sendEvent(NSEvent.mouseEvent(with: type, location: location, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: win.windowNumber,
                    context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!)
            }
            try await Task.sleep(for: .milliseconds(500))
        }
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(120))
        let collapsed = bottom, initial = title
        precondition(initial.width > 0 && collapsed > 0)
        try await click(title.maxX - 3)
        precondition(title == initial && bottom >= collapsed + 80)
        try await click(5)
        precondition(title == initial && bottom == collapsed)
        print("PASS disclosure label tail opens, arrow closes and title stays anchored")
    }

    static func fieldChecks() async throws {
        var form = CGRect.zero, search = CGRect.zero
        let view = VStack(spacing: 12) {
            TextField("Title", text: .constant("项目名称")).textFieldStyle(.desk)
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { form = $0 }
            MemorySearch(text: .constant("needle"), hint: "Search")
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { search = $0 }
        }.padding(12)
        let host = NSHostingView(rootView: view)
        let box = NSRect(x: 0, y: 0, width: 320, height: 140)
        let win = NSWindow(contentRect: box, styleMask: .borderless, backing: .buffered, defer: false)
        win.isReleasedWhenClosed = false
        win.ignoresMouseEvents = true
        win.alphaValue = 0
        host.sizingOptions = []
        win.contentView = host
        win.orderFront(nil)
        defer { win.contentView = nil; win.close() }
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(120))
        let initial = [form, search]
        precondition(initial.allSatisfy { $0.height >= 36 && $0.width > 100 })
        for (rect, value) in [(search, "needle"), (form, "项目名称")] {
            let point = host.convert(NSPoint(x: rect.minX + 4, y: rect.midY), to: nil)
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                win.sendEvent(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: win.windowNumber,
                    context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!)
            }
            try await Task.sleep(for: .milliseconds(100))
            precondition((win.firstResponder as? NSTextView)?.string == value)
            precondition(initial == [form, search])
        }
        print("PASS form and local search accept clicks in the inset without resizing")
        let source = NSHostingView(rootView: Color.clear.frame(width: 30, height: 30)
            .deskPopover(isPresented: .constant(true)) {
                MemorySearch(text: .constant("example.csv"), hint: "Search file names", focusOnAppear: true)
                    .frame(width: 240).padding(10)
            }.frame(maxWidth: .infinity, maxHeight: .infinity).deskPanelHost())
        source.sizingOptions = []
        source.frame = box
        win.contentView = source
        source.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(350))
        let editor = win.presentedDeskPanel?.firstResponder as? NSTextView
        precondition(editor?.string == "example.csv")
        print("PASS detached filename search focuses its own editor")
    }

    static func progressChecks() {
        func size(_ content: some View) -> CGSize {
            NSHostingView(rootView: content.deskPanelHost()).fittingSize
        }
        let small = size(ProgressView().controlSize(.small))
        precondition(small == CGSize(width: RailGlyph.standardSize, height: RailGlyph.standardSize))
        precondition(size(ProgressView().controlSize(.mini)).width < small.width)
        precondition(size(ProgressView("正在载入附件…").controlSize(.small)).width > small.width)
        let bar = ProgressView(value: 0.4).frame(width: 160)
        precondition(size(bar) == NSHostingView(rootView: bar).fittingSize)
        print("PASS compact Kubai loaders, progress labels and unchanged determinate bar size")
    }

    static func panelChromeChecks() {
        func height(_ button: some View) -> CGFloat {
            NSHostingView(rootView: button.deskActionGroup()).fittingSize.height
        }
        let primary = height(Button("问 MemoraX Work") {}.buttonStyle(.deskPrimary))
        precondition(primary == 30)
        precondition(height(Button("移入归档库", role: .destructive) {}) == primary)
        precondition(height(Button("新建关联") {}.buttonStyle(DeskDropdownStyle())) == primary)
        let cornerInset = DeskSurfaceStyle.radius - DeskActionStyle.iconRadius
        precondition(DeskSurfaceStyle.closeInset == cornerInset)
        for height in [ToolGlyph.side, PageTabStyle.height] {
            let insets = DeskSurfaceStyle.titledInsets(rowHeight: height)
            precondition(insets.top + (height - 18) / 2 == insets.leading)
            precondition(insets.leading == DeskSurfaceStyle.contentInset && insets.bottom == insets.leading)
        }
        let header = DeskSurfaceStyle.headerInsets(leading: 22)
        precondition(header.top + (ToolGlyph.side - 18) / 2 == header.leading)
        precondition(header.trailing == cornerInset)
        let inset = DeskSurfaceStyle.footerInset
        precondition(inset + DeskActionStyle.iconRadius == DeskSurfaceStyle.radius)
        let footer = HStack { Button("保存") {} }.deskSheetFooter(outerInset: 20)
            .padding([.horizontal, .bottom], 20)
        precondition(NSHostingView(rootView: footer).fittingSize.height == primary + inset)
        print("PASS balanced title margins, independent close inset, footer actions and concentric corners")
    }

    // Use an actual project board. A screenshot of the detail card alone
    // cannot catch the old page-sized scrim or a second scrolling container.
    static func projectPanelChecks(_ root: URL) async throws {
        let depth = DeskDimming()
        let nested = DeskDimming(parent: depth)
        precondition(!depth.isBlocking && depth.opacity(in: .dark) == 0)
        depth.adjust(by: 1)
        let shade = depth.opacity(in: .dark)
        precondition(depth.isBlocking && shade > depth.opacity(in: .light) && depth.opacity(in: .light) > 0.14)
        nested.adjust(by: 1)
        precondition(nested.isBlocking && depth.opacity(in: .dark) > shade)
        nested.adjust(by: -1)
        precondition(!nested.isBlocking && depth.isBlocking && depth.opacity(in: .dark) == shade)
        depth.adjust(by: -1)
        precondition(!depth.isBlocking)
        let app = JarvisStore(dataFolder: root.appendingPathComponent("desktop"))
        let memory = MemoryStore(folder: root.appendingPathComponent("memory"))
        let first = MemoryRecord(title: "展览", body: String(repeating: "说明文字\n", count: 60), category: .projects)
        let second = MemoryRecord(title: "海报", body: "样稿", category: .projects, links: [first.id])
        precondition(memory.save(first) && memory.save(second))
        app.assistantLibrary = memory
        app.navigate(.topic(.projects))
        let box = NSRect(x: 0, y: 0, width: 1512, height: 948)
        let owner = NSWindow(contentRect: box, styleMask: .borderless, backing: .buffered, defer: false)
        owner.isReleasedWhenClosed = false
        owner.alphaValue = 0
        let host = NSHostingView(rootView: HStack(spacing: 0) {
            Color.white.frame(width: 200)
            MemoryView().padding(.top, 42).background(Color.white)
        }.deskPanelHost().environmentObject(app).environmentObject(memory))
        host.sizingOptions = []
        host.frame = box
        owner.contentView = host
        defer { owner.contentView = nil; owner.close() }

        func settle() async throws {
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(350))
            owner.presentedDeskPanel?.contentView?.layoutSubtreeIfNeeded()
        }
        func verifyLayout(_ panel: DeskPanelWindow) {
            precondition(panel.frame == owner.convertToScreen(host.convert(host.bounds, to: nil)))
            guard let surface = panel.contentView else { preconditionFailure("Missing detail surface") }
            let scrolls = scrollViews(surface)
            precondition(scrolls.count == 1 && !scrolls[0].hasHorizontalScroller)
            let rect = scrolls[0].convert(scrolls[0].bounds, to: surface)
            precondition(abs(rect.midX - surface.bounds.midX) < 1 && surface.bounds.contains(rect))
            // The sole viewport spans the card, with fixed header and actions on either side.
            let target = MemoryDetail.panelSize
            let margin = max(10, (surface.bounds.height - target.height) / 2)
            precondition(abs(rect.width - min(target.width, surface.bounds.width - 20)) < 1)
            precondition((36...80).contains(rect.minY - margin))
            precondition((36...80).contains(surface.bounds.maxY - rect.maxY - margin))
        }
        func brightness(x: CGFloat) -> CGFloat {
            let rect = CGRect(x: x, y: 10, width: 4, height: 4)
            let image = host.bitmapImageRepForCachingDisplay(in: rect)!
            host.cacheDisplay(in: rect, to: image)
            return image.colorAt(x: 1, y: 1)!.usingColorSpace(.sRGB)!.redComponent
        }
        try await settle()
        let original = brightness(x: 42)
        app.searchMemoryID = first.id
        try await settle()
        guard let panel = owner.presentedDeskPanel else { preconditionFailure("Missing project panel") }
        verifyLayout(panel)
        let sidebar = brightness(x: 42)
        precondition(sidebar < original - 0.05 && abs(sidebar - brightness(x: 550)) < 0.02)
        app.searchMemoryID = second.id
        try await settle()
        precondition(owner.presentedDeskPanel === panel)
        precondition(memory.usageStats.viewCountsByRecord[second.id.uuidString] == 1)
        owner.setContentSize(NSSize(width: 680, height: 490))
        try await settle()
        verifyLayout(panel)
        app.openMaterials()
        try await settle()
        precondition(owner.presentedDeskPanel == nil && abs(original - brightness(x: 42)) < 0.02)
        let knowledge = MemoryRecord(title: "资料", body: first.body, category: .knowledge)
        precondition(memory.save(knowledge))
        app.navigate(.topic(.knowledge))
        app.searchMemoryID = knowledge.id
        try await settle()
        guard let ordinary = owner.presentedDeskPanel else { preconditionFailure("Missing memory panel") }
        verifyLayout(ordinary)
        owner.setContentSize(box.size)
        try await settle()
        verifyLayout(ordinary)
        print("PASS adaptive project and memory details, owner dimming, in-place switching and backdrop release")
    }

    static func main() async throws {
        let system = NSApplication.shared
        system.setActivationPolicy(.prohibited)
        let out = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let home = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
        let folder = home.appendingPathComponent("Library/Application Support/Jarvis")
        precondition(FileManager.default.homeDirectoryForCurrentUser.resolvingSymlinksInPath() == home.resolvingSymlinksInPath())
        SystemPermissionStatus.shared = SystemPermissionStatus(probe: {
            .init(notifications: false, disk: .denied, calendar: false, accessibility: false)
        })
        try await projectPanelChecks(home.appendingPathComponent("project-panel"))
        panelChromeChecks()
        progressChecks()
        try await fieldChecks()
        try await disclosureChecks()
        typefaceChecks()
        try await scrollBoundaryChecks()
        editorChecks()
        try await measureWindowChecks()
        try await composerChecks()
        try await chatScrollChecks(home.appendingPathComponent("chat-scroll"))
        try sidebarChecks(home.appendingPathComponent("sidebar"))
        searchChecks(home.appendingPathComponent("search"))
        try await routeChecks(home.appendingPathComponent("routes"))
        let state = JarvisStore(dataFolder: folder.appendingPathComponent("desktop"))
        let memory = MemoryStore(folder: folder.appendingPathComponent("memory"))
        state.assistantLibrary = memory
        state.account = WorkAccount(signedIn: true)
        try await galleryChecks(state, memory)
        let planner = TodoPlanner(home: state.home)
        for port in ["", "0", "65536", "22a", " 22", "+22", "-1", "2.2"] {
            precondition(RemoteProfileEditor.parsedPort(port) == nil)
        }
        for port in [1, 22, 65535] { precondition(RemoteProfileEditor.parsedPort(String(port)) == port) }
        print("PASS invalid and boundary ports")
        precondition(!state.persist(JournalTodo(text: "Stale", privateTaskID: UUID())))
        let todo = JournalTodo(text: "Check")
        precondition(state.persist(todo))
        let disk = JarvisStore(dataFolder: state.home)
        precondition(disk.desk.todos.first?.text == todo.text)
        state.searchDestination = .todo(todo.id)
        var newer = todo
        newer.text = "Updated"
        precondition(state.persist(newer))
        state.finishSearch()
        precondition(state.editTodo?.text == newer.text && state.searchDestination == nil)
        state.editTodo = nil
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
        let broken = JarvisStore(dataFolder: blocked)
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
                    let view = NSHostingView(rootView: Group {
                        if id == "remember-input" || id == "folded" { content }
                        else { DeskPanelCard { content } }
                    }.environmentObject(state).environmentObject(memory).environmentObject(state.memoryRuntime)
                        .environment(\.locale, Locale(identifier: en ? "en_US" : "zh_CN"))
                        .environment(\.colorScheme, dark ? .dark : .light))
                    let size = view.fittingSize
                    if id.hasPrefix("memory-detail") {
                        precondition(size == MemoryDetail.panelSize)
                    } else {
                        precondition(size.width > 300 && size.height > 250 && size.width < 900 && size.height < 820)
                    }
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
                try await render("todo", TodoEditor(item: .init(text: text, due: next, priority: true)))
                try await render("schedule", ScheduleEditor(planner: planner, job: .init(prompt: text, date: next, frequency: .weekdays)))
                try await render("invalid-date", ScheduleEditor(planner: planner, job: .init(prompt: text, date: .now.addingTimeInterval(-90))))
                var record = MemoryRecord(title: en ? "Product experience" : "产品体验", body: text, category: .tasks)
                record.evidenceQuotes = (1...3).map { i in
                    MemoryEvidenceQuote(source: "codex", title: "Sample \(i)", quote: text)
                }
                try await render("memory", MemoryEditor(initial: record, fixedTopic: true) { _ in })
                record.fields["0"] = state.name
                precondition(memory.save(record))
                try await render("memory-picker", ContextPicker())
                try await render("memory-detail", MemoryDetail(initial: record, preview: false))
                // Use identical content to compare the project reader with the other detail sheets.
                for category in [MemoryCategory.projects, .knowledge, .people] {
                    var sample = MemoryRecord(title: record.title, body: text, category: category)
                    sample.evidenceQuotes = record.evidenceQuotes
                    let id = "memory-detail-" + category.rawValue
                    if category == .projects {
                        sample.projectProfile = ProjectMemoryProfile(summary: text, background: state.name)
                        precondition(memory.save(sample))
                        try await render(id, MemoryProjectDetailDrawer(initial: sample, preview: false, onClose: {})
                            .memoryDetailBounds())
                    } else {
                        sample.fields["0"] = "**\(state.name)**"
                        precondition(memory.save(sample))
                        try await render(id, MemoryDetail(initial: sample, preview: false))
                    }
                }
                try await render("remote", RemoteProfileEditor(host: .init(id: UUID().uuidString)))
                try await render("settings", PreferencePane())
                try await render("ui-kit", DeskKitGallery())
                try await render("sidebar", SidebarEditor(layout: state.sidebar))
                try await render("remember", MemoryEditor(initial: .remember(text), fixedTopic: false) { _ in })
                state.homeAccess = .memory
                state.memoryChat.edit(text, access: .memory)
                try await render("remember-input", MemoryChat().frame(width: 650, height: 300))
                let reply = Entry(user: false, text: Array(repeating: text, count: 10).joined(separator: "\n"))
                try await render("folded", ChatEntryView(item: reply).padding().frame(width: 540, height: 300))
                try await render("agent-setup", ConnectorAIView())
                try await render("sources", ReviewSourcesSheet(items: ConnectorInfo.catalog, initial: .init(ReviewActivitySelection.standard)) { _ in })
                try await render("wecom", ExtraSourcePanel(source: ExtraSource.native.first { $0.id == "wecom" }!))
                try await render("archive", AutoArchiveSheet())
                try await render("search", QuickSearch())
                try await render("shortcuts", DeskShortcuts())
            }
        }
    }
}
