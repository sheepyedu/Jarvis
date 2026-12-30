import AppKit
import SwiftUI

/// Native fixture window. Only synthetic prompts, no live service credentials.
@main @MainActor struct ChatWindowChecks {
    static func main() {
        let app = NSApplication.shared
        app.appearance = NSAppearance(named: .darkAqua)
        app.setActivationPolicy(.regular)
        let bar = NSMenu()
        let edit = NSMenuItem()
        bar.addItem(edit)
        let menu = NSMenu(title: "Edit")
        menu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.submenu = menu
        app.mainMenu = bar
        Task { @MainActor in
            do { try await run() } catch {
                print("FAIL", error)
                exit(1)
            }
            NSApp.terminate(nil)
        }
        app.run()
    }
    static func wait(_ delay: Int = 190) async throws { try await Task.sleep(for: .milliseconds(delay)) }
    static func editor(_ root: NSView?) -> WorkTextView? {
        guard let root else { return nil }
        if let v = root as? WorkTextView { return v }
        for child in root.subviews { if let input = editor(child) { return input } }
        return nil
    }
    static func event(_ window: NSWindow, _ code: UInt16, _ chars: String, flags: NSEvent.ModifierFlags = []) {
        for type: NSEvent.EventType in [.keyDown, .keyUp] {
            let key = NSEvent.keyEvent(
                with: type, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, characters: chars,
                charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code)!
            NSApp.sendEvent(key)
        }
    }
    static func snapshot(_ window: NSWindow, _ url: URL) throws {
        guard let view = window.contentView else { return }
        view.layoutSubtreeIfNeeded()
        let rect = view.bounds
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: Int(rect.width), pixelsHigh: Int(rect.height), bitsPerSample: 8,
            samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0,
            bitsPerPixel: 0)!
        window.effectiveAppearance.performAsCurrentDrawingAppearance { view.cacheDisplay(in: rect, to: rep) }
        try rep.representation(using: .png, properties: [:])!.write(to: url)
    }
    final class DragSource: NSView, NSDraggingSource {
        var file: URL?
        func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext)
            -> NSDragOperation
        { .copy }
        override func mouseDragged(with event: NSEvent) {
            guard let file else { return }
            let item = NSDraggingItem(pasteboardWriter: file as NSURL)
            item.setDraggingFrame(bounds, contents: NSImage(systemSymbolName: "doc", accessibilityDescription: nil)!)
            let session = beginDraggingSession(with: [item], event: event, source: self)
            session.animatesToStartingPositionsOnCancelOrFail = false
            self.file = nil
            print("native drag start")
        }
        override func mouseDown(with event: NSEvent) { print("mouseDown on test source") }
    }
    static func drag(_ w: NSWindow, _ file: URL, to view: WorkTextView) async throws {
        guard NSApp.isActive, w.isKeyWindow, let root = w.contentView else {
            throw Check.failed("inactive drag target")
        }
        let source = DragSource(frame: .init(x: 30, y: root.bounds.height - 100, width: 34, height: 34))
        source.file = file
        guard let enclosing = root.superview else { throw Check.failed("missing frame view") }
        source.frame = root.convert(source.frame, to: enclosing)
        enclosing.addSubview(source, positioned: .above, relativeTo: root)
        try await wait(200)
        defer { source.removeFromSuperview() }
        let start = source.convert(.init(x: 16, y: 16), to: nil)
        let end = view.convert(.init(x: view.frame.width / 2, y: 18), to: nil)
        let top = NSScreen.screens[0].frame.height
        let initial = NSEvent.mouseLocation
        let points = [start, end].map { w.convertPoint(toScreen: $0) }
        let a = points[0]
        let b = points[1]
        let pid = ProcessInfo.processInfo.processIdentifier
        defer { CGWarpMouseCursorPosition(.init(x: initial.x, y: top - initial.y)) }
        guard enclosing.hitTest(enclosing.convert(start, from: nil)) === source else {
            throw Check.failed("drag source hit testing")
        }
        try await Task.detached {
            func post(_ kind: CGEventType, _ f: CGFloat) {
                let p = CGPoint(x: a.x + (b.x - a.x) * f, y: top - a.y - (b.y - a.y) * f)
                let e = CGEvent(mouseEventSource: nil, mouseType: kind, mouseCursorPosition: p, mouseButton: .left)!
                e.setIntegerValueField(.mouseEventClickState, value: 1)
                guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { return }
                e.post(tap: .cghidEventTap)
            }
            post(.mouseMoved, 0)
            try await Task.sleep(for: .milliseconds(140))
            post(.leftMouseDown, 0)
            try await Task.sleep(for: .milliseconds(140))
            for i in 1...20 {
                try await Task.sleep(for: .milliseconds(22))
                post(.leftMouseDragged, CGFloat(i) / 20)
            }
            try await Task.sleep(for: .milliseconds(140))
            post(.leftMouseUp, 1)
        }.value
        try await wait(600)
        print("Drag began", source.file == nil, "mouse stayed", NSEvent.mouseLocation == initial)
    }
    enum Check: Error { case failed(String) }
    static func run() async throws {
        let out = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let app = JarvisStore(dataFolder: out.appendingPathComponent("data/desktop"))
        let memory = MemoryStore(folder: out.appendingPathComponent("data/memory"))
        app.account = WorkAccount(signedIn: true)
        app.english = false
        app.composing = true
        app.mode = .chat
        app.homeAccess = .selected
        let work = WorkSession.shared
        work.update(agent: .codex, directory: out)
        work.access = .restricted
        work.account = app.account
        app.chatInput.folder = out
        let w = NSWindow(
            contentRect: .init(x: 0, y: 0, width: 870, height: 680), styleMask: [.titled, .closable, .resizable],
            backing: .buffered, defer: false)
        w.title = "Jarvis · Chat acceptance"
        w.isReleasedWhenClosed = false
        let active = NSWorkspace.shared.frontmostApplication
        defer {
            w.orderOut(nil)
            if NSApp.isActive { active?.activate() }
        }
        w.center()
        func show(_ home: Bool) {
            let v = NSHostingView(
                rootView: Group {
                    if home {
                        Conversation().padding(.horizontal, 28).padding(.top, 66).padding(.bottom, 20)
                    } else {
                        WorkView().padding(20)
                    }
                }.frame(maxWidth: .infinity, maxHeight: .infinity).background(Color(nsColor: .windowBackgroundColor))
                    .environmentObject(app).environmentObject(memory).environment(\.colorScheme, .dark).environment(
                        \.locale, app.locale))
            w.appearance = NSAppearance(named: .darkAqua)
            w.contentView = v
            w.setContentSize(.init(width: 870, height: 680))
            w.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
        }
        func check(_ result: Bool, _ label: String) throws {
            print(result ? "PASS" : "FAIL", label)
            fflush(stdout)
            if !result { throw Check.failed(label) }
        }
        let png = out.appendingPathComponent("Sample.png")
        let file = out.appendingPathComponent("Example.txt")
        try "fixture material".write(to: file, atomically: true, encoding: .utf8)
        let test = JarvisStore(dataFolder: out.appendingPathComponent("isolated/desktop"))
        test.homeAccess = .selected
        for (engine, model, tier, body, reply) in [
            (WorkAgent.codex, "gpt-6.2-astra", "priority", "JARVIS_CODEX_IMAGE", "IMAGE_RESULT"),
            (.claude, "sonnet", "", "JARVIS_CLAUDE_IMAGE", "CLAUDE_RESULT"),
            (.antigravity, "gemini-4-neon-medium", "", "JARVIS_AGY_IMAGE", "AGY_RESULT"),
        ] {
            test.openChat()
            test.chatInput.agent = engine
            test.chatInput.options = WorkOptions(model: model, effort: "medium", tier: tier)
            test.chatInput.attach([file, png])
            test.draft = body
            test.send(records: [])
            for _ in 0..<250 where test.pending != nil { try await wait(25) }
            try check(
                test.failed == nil && test.activeChat?.entries.last?.text == reply
                    && test.activeChat?.entries.last?.model == model, "Home wire · " + engine.title)
        }
        let previous = test.chatID!
        test.chatInput.attach([file])
        test.draft = "draft-A"
        test.openChat()
        try check(test.draft.isEmpty && test.chatInput.files.isEmpty, "isolate drafts")
        test.openChat(previous)
        try check(
            test.draft == "draft-A" && test.chatInput.files == [file] && test.chatInput.agent == .antigravity,
            "restore drafts")
        let board = NSPasteboard.general
        let saved = (board.pasteboardItems ?? []).map { item -> NSPasteboardItem in
            let clone = NSPasteboardItem()
            for type in item.types { if let data = item.data(forType: type) { clone.setData(data, forType: type) } }
            return clone
        }
        var own = -1
        defer {
            if own == board.changeCount {
                board.clearContents()
                if !saved.isEmpty { board.writeObjects(saved) }
            }
        }
        func click(_ id: String) async throws {
            let child = Process()
            child.executableURL = URL(fileURLWithPath: ProcessInfo.processInfo.environment["CHAT_AX"]!)
            child.arguments = [String(ProcessInfo.processInfo.processIdentifier), id]
            try child.run()
            while child.isRunning { try await wait(50) }
            try await wait(275)
            guard child.terminationStatus == 0 else { throw Check.failed(id) }
        }
        for home in [false, true] {
            let name = home ? "home" : "work"
            let record = home ? app.chatInput : work
            func value() -> String { home ? app.draft : app.workDraft }
            if home { app.composing = false }
            show(home)
            try await wait(580)
            if home {
                board.clearContents()
                board.setData(try Data(contentsOf: png), forType: .png)
                own = board.changeCount
                event(w, 9, "v", flags: .command)
                try await wait(950)
                try check(record.files.count == 1 && app.composing, name + " folded image Cmd+V")
                record.removeFiles()
                try await wait(280)
            }
            guard let view = editor(w.contentView) else { throw Check.failed(name + " missing text view") }
            print(name, "frame", view.frame, "first", w.firstResponder === view, "key", w.isKeyWindow)
            try check(view.frame.width > 120 && view.frame.height > 34, name + " editor covers composer")
            try check(w.makeFirstResponder(view), name + " focus")
            event(w, 44, "/")
            try await wait(520)
            try check(value() == "/", name + " slash typed")
            try snapshot(w, out.appendingPathComponent(name + "-slash.png"))
            if ProcessInfo.processInfo.environment["CHAT_AX"] != nil {
                try await click("chat.group.1")
                try snapshot(w, out.appendingPathComponent(name + "-jarvis.png"))
                event(w, 48, "\t")
                try await wait()
                try check(value() == "/memory ", name + " Jarvis category selection")
                view.setSelectedRange(.init(location: 0, length: view.string.utf16.count))
                view.insertText("/", replacementRange: view.selectedRange())
                try await wait(320)
                try await click("chat.command.btw")
                try check(value() == "/btw ", name + " click slash command")
                view.setSelectedRange(.init(location: 0, length: view.string.utf16.count))
                view.insertText("/", replacementRange: view.selectedRange())
                try await wait(320)
            }
            event(w, 125, "\u{f701}", flags: .function)
            try await wait()
            event(w, 48, "\t")
            try await wait()
            try check(value().hasPrefix("/btw "), name + " arrows and Tab")
            view.setSelectedRange(.init(location: 0, length: view.string.utf16.count))
            view.insertText("draft", replacementRange: view.selectedRange())
            event(w, 36, "\r", flags: .shift)
            try await wait()
            try check(value() == "draft\n", name + " Shift Return")
            board.clearContents()
            board.writeObjects([file as NSURL])
            own = board.changeCount
            event(w, 9, "v", flags: .command)
            try await wait()
            try check(record.files.count == 1 && record.files[0].path == file.path, name + " Finder Cmd+V")
            board.clearContents()
            board.setData(try Data(contentsOf: png), forType: .png)
            own = board.changeCount
            event(w, 9, "v", flags: .command)
            try await wait(430)
            try check(record.files.count == 2, name + " image Cmd+V and chips")
            try snapshot(w, out.appendingPathComponent(name + "-files.png"))
            record.removeFiles()
            view.setSelectedRange(.init(location: 0, length: view.string.utf16.count))
            view.insertText("/model", replacementRange: view.selectedRange())
            try await wait(220)
            event(w, 36, "\r")
            try await wait(550)
            try check(w.attachedSheet != nil && record.panel == .models, name + " model dialog")
            if let sheet = w.attachedSheet { try snapshot(sheet, out.appendingPathComponent(name + "-models.png")) }
            if ProcessInfo.processInfo.environment["CHAT_AX"] != nil {
                for (id, expected) in [
                    ("chat.effort.medium", "medium"), ("chat.tier.priority", "priority"),
                    ("chat.engine.claude", "claude"), ("chat.model.sonnet", "sonnet"),
                    ("chat.engine.antigravity", "antigravity"), ("chat.engine.codex", "codex"),
                    ("chat.effort.high", "high"), ("chat.tier.default", ""),
                ] {
                    try await click(id)
                    let value =
                        id.contains("tier.")
                        ? record.options.tier
                        : id.contains("engine.")
                            ? record.agent.rawValue
                            : id.contains("model.") ? record.options.model : record.options.effort
                    try check(expected == value, name + " " + id)
                }
            }
            record.panel = nil
            try await wait(400)
            if ProcessInfo.processInfo.environment["CHAT_AX"] != nil {
                if !home {
                    try await click("chat.speed")
                    try check(record.options.tier == "priority", name + " quick speed on")
                    try await click("chat.speed")
                    try check(record.options.tier.isEmpty, name + " quick speed off")
                }
                try await click("chat.models")
                try check(w.attachedSheet != nil && record.panel == .models, name + " click model button")
                record.panel = nil
                try await wait(500)
            }
            guard let renewed = editor(w.contentView) else { throw Check.failed("missing after provider") }
            try check(w.firstResponder === renewed, name + " focus after model switch")
            w.makeFirstResponder(renewed)
            if ProcessInfo.processInfo.environment["CHAT_DRAG"] != nil {
                try await drag(w, file, to: renewed)
                try check(record.files.first?.path == file.path, name + " native file drop")
                record.removeFiles()
            }
            renewed.setSelectedRange(.init(location: 0, length: renewed.string.utf16.count))
            renewed.insertText("WORKER_CODEX", replacementRange: renewed.selectedRange())
            try await wait()
            event(w, 36, "\r")
            try await wait(650)
            try check(
                value().isEmpty
                    && (home
                        ? app.activeChat?.entries.first?.text == "WORKER_CODEX"
                        : work.lines.first?.text == "WORKER_CODEX"),
                name + " Return")
            for _ in 0..<200 where app.pending != nil || work.active { try await wait(20) }
            try check(
                home ? app.activeChat?.entries.last?.text == "HOME_FIXTURE" : work.lines.last?.text == "CODEX_RESULT",
                name + " answer")
        }
    }
}
