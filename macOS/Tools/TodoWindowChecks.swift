import AppKit
import SwiftUI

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

    // Mount the real desk and editor without starting account discovery, sync
    // or notification services. Supply a fixture title in place of typing.
    struct Fixture: View {
        @ObservedObject var app: OddotStore
        var body: some View {
            DeskSurface().sheet(item: $app.editTodo) { draft in
                TodoEditor(item: filled(draft))
            }
        }
        private func filled(_ draft: JournalTodo) -> JournalTodo {
            var item = draft
            item.text = title
            return item
        }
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
        // Dispatch both halves to the same test window. The application event
        // queue can drop a click in a locked session. This still exercises
        // AppKit hit testing and SwiftUI buttons without global input or focus.
        for kind in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            guard let event = NSEvent.mouseEvent(
                with: kind, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1
            ), event.window === window else { throw Failure.failed(id) }
            window.sendEvent(event)
        }
    }

    static func run(_ phase: String, _ home: URL) async throws {
        let desktop = home.appendingPathComponent("desktop")
        let folder = home.appendingPathComponent("memory")
        let receipt = home.appendingPathComponent("ids.json")
        let app = OddotStore(dataFolder: desktop)
        let memory = MemoryStore(folder: folder)
        app.mode = .tasks
        app.assistantLibrary = memory

        // Reopen both files before binding observers, so a repair on startup
        // cannot hide an incomplete write in the preceding process.
        func verify(_ done: Bool, first: Bool = false) throws {
            let saved = OddotStore(dataFolder: desktop)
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
            try app.beginDreamWrites(memory)
            try await click("add", in: window)
            guard app.editTodo == nil, window.attachedSheet == nil, app.desk.todos.isEmpty else {
                throw Failure.failed("read-only add")
            }
            app.endDreamWrites(memory)
            try await click("add", in: window)
            try await wait("editor") { window.attachedSheet != nil && app.editTodo?.text == "" }
            guard let sheet = window.attachedSheet else { throw Failure.failed("sheet") }
            try await click("save", in: sheet)
            try await wait("saved row") {
                window.attachedSheet == nil && target("toggle", window.contentView) != nil
                    && app.desk.taskPairs?.count == 1
            }
            try verify(false, first: true)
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
        default: throw Failure.failed("phase")
        }
        guard !NSApp.isActive, !app.storageProblem, !memory.error else { throw Failure.failed(phase) }
        print("PASS window", phase, "pid", getpid())
    }
}
