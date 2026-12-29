import AppKit
import SwiftUI

// These transparent markers exist only in the window test build. They follow
// SwiftUI layout, so a click exercises the button even if its position changes.
private final class Target: NSView {
    var value: String?
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

private struct Position: NSViewRepresentable {
    let id: String
    let value: String?
    func makeNSView(context: Context) -> Target {
        let view = Target()
        view.identifier = NSUserInterfaceItemIdentifier(id)
        return view
    }
    func updateNSView(_ view: Target, context: Context) {
        view.identifier = NSUserInterfaceItemIdentifier(id)
        view.value = value
    }
}

extension View {
    func windowTarget(_ id: String, value: String? = nil) -> some View {
        background { Position(id: id, value: value).allowsHitTesting(false) }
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
            // Observe the destination state without starting a Work or Chat session.
            if app.section == .oddot && app.mode == .tasks {
                DeskSurface().sheet(item: $app.editTodo) { draft in
                    TodoEditor(item: filled(draft))
                }
            } else {
                Color.clear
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

    static func click(_ id: String, in window: NSWindow, trackMouse: Bool = false,
                      beforeClick: () throws -> Void = {}) async throws {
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
        let point = button.convert(CGPoint(x: trackMouse ? 8 : button.bounds.midX, y: button.bounds.midY), to: nil)
        guard content.bounds.contains(content.convert(point, from: nil)) else { throw Failure.failed(id) }
        // Dispatch both halves to the same test window. The application event
        // queue can drop a click in a locked session. This still exercises
        // AppKit hit testing and SwiftUI buttons without global input or focus.
        func event(_ kind: NSEvent.EventType) throws -> NSEvent {
            guard let event = NSEvent.mouseEvent(
                with: kind, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1
            ), event.window === window else { throw Failure.failed(id) }
            return event
        }
        // A native checkbox may synchronously track the mouse. Queue its
        // release for the same invisible window before sending the press.
        let down = try event(.leftMouseDown)
        let up = try event(.leftMouseUp)
        if trackMouse { NSApp.postEvent(up, atStart: true) }
        window.sendEvent(down)
        if !trackMouse { window.sendEvent(up) }
    }

    static func inspectionData() throws {
        let now = Date(timeIntervalSince1970: 1_900_000_000)
        let proof = TodoProof(id: "proof", appID: "manual", date: now, summary: "source summary",
                              excerpt: "for reference", mine: true)
        var todo = JournalTodo(text: "明天 10:15 与小鹿检查 Orion", due: now.addingTimeInterval(-3600),
                               priority: true, created: now.addingTimeInterval(-86400), proofs: [proof])
        todo.plan = TodoPlan(action: "Ask 小鹿 about Orion tomorrow", importance: 2, progress: 45)
        let person = MemoryRecord(title: "小鹿", body: "personal note", category: .people)
        let hidden = MemoryRecord(title: "Hidden", body: "", category: .people, isPrivate: true)
        let archived = MemoryRecord(title: "Archived", body: "", category: .projects, frozenAt: now)
        var task = TaskSync.mirror(todo, id: UUID())
        task.links = [person.id, hidden.id, archived.id]
        task.fields["1"] = "Recorded owner"
        task.fields["3"] = "do not infer a deadline"
        let project = MemoryRecord(title: "Orion", body: "project notes", category: .projects, state: 2, links: [task.id])
        let rows = [task, person, project, hidden, archived]
        var desk = PersonalDesk()
        desk.todos = [todo]
        desk.taskPairs = [TaskPair(task, todo: todo.id, fromTodo: true)]
        let info = TodoInspectionIndex(desk: desk, records: rows).inspect(todo)
        let projected = TaskSync.project(task, as: todo.id)
        let projection = TodoInspectionIndex(desk: desk, records: rows).inspect(projected)
        guard projection.proofs.first?.appID == "tasks", projected.proofs?.first?.appID == "oddot" else {
            throw Failure.failed("task evidence mislabeled as chat or stored proof changed")
        }
        let all = TodoWorkOptions(links: true, sources: true)
        let marks = TodoMark.matches(info.title, connections: info.connections)
        let text = "⛰️ 周五 18:30 @Nova #Field"
        let mentions = TodoMark.matches(text, connections: [])
        guard Set(info.connections.map(\.title)) == ["小鹿", "Orion", "Recorded owner"],
              marks.map(\.focus) == [.record(person.id), .record(project.id), .timing],
              mentions.map(\.focus) == [.timing, .timing, .mentions, .mentions],
              mentions.map({ String(text[$0.range]) }) == ["周五", "18:30", "@Nova", "#Field"],
              let basic = info.workText(english: true, options: .init(), at: now),
              basic.contains(todo.text), basic.contains(info.title), basic.contains("Overdue"),
              !basic.contains(proof.summary), !basic.contains("Recorded owner"),
              let extra = info.workText(english: true, options: all, at: now),
              extra.contains(proof.summary), extra.contains(proof.excerpt), extra.contains("Recorded owner"),
              !extra.contains(person.body), !extra.contains(project.body), !extra.contains("Hidden"),
              !extra.contains("Archived"), !extra.contains("infer a deadline"),
              TodoInspection.validates(extra, item: todo, desk: desk, records: rows, english: true, options: all, at: now),
              !TodoInspection.validates(extra, item: todo, desk: desk, records: rows, english: true, options: .init(), at: now)
        else { throw Failure.failed("verified links, inline ranges or opt-in draft text") }

        var changed = desk
        changed.todos[0].text = "edited after preview"
        var renamed = rows
        renamed[1].title = "Renamed"
        var privateRows = rows
        privateRows[0].isPrivate = true
        var removed = desk
        removed.todos = []
        var privateTodo = todo
        privateTodo.privateTaskID = task.id
        guard !TodoInspection.validates(extra, item: todo, desk: changed, records: rows, english: true, options: all, at: now),
              !TodoInspection.validates(extra, item: todo, desk: desk, records: renamed, english: true, options: all, at: now),
              !TodoInspection.validates(extra, item: todo, desk: removed, records: rows, english: true, options: all, at: now),
              !TodoInspection.validates(basic, item: todo, desk: desk, records: privateRows, english: true, options: .init(), at: now),
              TodoInspectionIndex(desk: desk, records: rows).inspect(privateTodo).workText(english: false, options: all) == nil,
              TodoInspectionIndex(desk: desk, records: []).inspect(todo).workText(english: false, options: all) == nil
        else { throw Failure.failed("stale preview, missing binding or private task") }

        var sibling = JournalTodo(text: "group member")
        sibling.actionGroup = todo.id
        todo.actionGroup = sibling.actionGroup
        desk.todos = [todo, sibling]
        desk.taskPairs?.append(TaskPair(task, todo: sibling.id, fromTodo: true))
        desk.taskPairs?[1].muted = true
        let group = TodoInspectionIndex(desk: desk, records: rows).inspect(todo)
        let empty = JournalTodo(text: " \n ")
        let missing = JournalTodo(text: "Only a title")
        let index = TodoInspectionIndex(desk: PersonalDesk(), records: [])
        guard group.locked && group.proofs.isEmpty && group.workText(english: true, options: all) == nil,
              index.inspect(empty).workText(english: false, options: all) == nil,
              index.inspect(missing).workText(english: false, options: all) == "待办 · Only a title\n状态 · 未完成"
        else { throw Failure.failed("group privacy or empty inputs") }
        print("PASS to-do inspection, inline links, draft contents, stale and private tasks")
    }

    static func run(_ phase: String, _ home: URL) async throws {
        let desktop = home.appendingPathComponent("desktop")
        let folder = home.appendingPathComponent("memory")
        let receipt = home.appendingPathComponent("ids.json")
        let app = OddotStore(dataFolder: desktop)
        let memory = MemoryStore(folder: folder)
        app.name = "Test profile"
        app.english = false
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
            try inspectionData()
            guard app.desk.todos.isEmpty, memory.allRecords.isEmpty else { throw Failure.failed("dirty profile") }
        } else {
            try verify(phase == "reload")
        }
        app.bindTaskSync(memory)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1210, height: 780),
            styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: .aqua)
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
            try await click("inspect", in: window)
            try await wait("right inspector") { target("inspectClose", window.contentView) != nil }
            guard app.editTodo == nil, window.attachedSheet == nil,
                  target("workStage", window.contentView) == nil else { throw Failure.failed("row opened editor or draft") }
            try await click("inspectEdit", in: window)
            try await wait("explicit edit") { app.editTodo?.id == app.desk.todos.first?.id && window.attachedSheet != nil }
            app.editTodo = nil
            try await wait("editor dismissed") { window.attachedSheet == nil }
            try await click("source", in: window)
            try await wait("right sources") {
                target("inspectEdit", window.contentView) == nil && target("inspectClose", window.contentView) != nil
            }
            try await click("inspectClose", in: window)
            try await wait("inspector closed") { target("inspectClose", window.contentView) == nil }

            let attachment = home.appendingPathComponent("old-draft.txt")
            app.workDraft = "do not replace"
            WorkSession.shared.files = [attachment]
            let tabs = WorkTabs.shared
            let oldCount = tabs.other.count
            try await click("workPreview", in: window)
            func draftText() -> String? { (target("workText", window.contentView) as? Target)?.value }
            try await wait("draft preview") { draftText()?.contains(title) == true }
            guard app.section == .oddot, tabs.other.count == oldCount, app.workApproval == nil,
                  app.workDraft == "do not replace", WorkSession.shared.files == [attachment],
                  let basic = draftText() else { throw Failure.failed("preview changed the original draft") }
            try await click("workSources", in: window, trackMouse: true)
            try await wait("opt in to sources") { draftText().map { $0 != basic } == true }
            guard let preview = draftText(), preview.contains(TrackingPolicy.name("manual", app.english)) else {
                throw Failure.failed("source not reflected in preview")
            }
            try app.beginDreamWrites(memory)
            try await click("workStage", in: window)
            try await wait("new Work draft") { app.section == .work && tabs.other.count == oldCount + 1 }
            let work = tabs.current
            guard work !== WorkSession.shared, work.draft.utf8.elementsEqual(preview.utf8),
                  !work.active, work.lines.isEmpty, work.files.isEmpty, work.links.isEmpty,
                  work.memoryScope.mode == .off, work.remoteServerID == nil,
                  app.workDraft == "do not replace", WorkSession.shared.files == [attachment],
                  app.workApproval == nil else { throw Failure.failed("handoff changed context or started work") }
            app.endDreamWrites(memory)
            try verify(false)
        case "complete":
            try await click("inspect", in: window)
            try await wait("inspector before completion") { target("inspectClose", window.contentView) != nil }
            try await click("toggle", in: window)
            try await wait("row still open") {
                app.desk.todos.first?.finished != nil && target("toggle", window.contentView) == nil
                    && target("inspectClose", window.contentView) == nil
            }
            try verify(true)
        case "reload":
            try await click("completed", in: window) {
                // Check the default list after layout, immediately before changing filters.
                guard target("toggle", window.contentView) == nil else { throw Failure.failed("leaked into open") }
            }
            try await wait("missing completed row") { target("toggle", window.contentView) != nil }
            try verify(true)
            app.english = true
            window.setContentSize(NSSize(width: 950, height: 690))
            window.appearance = NSAppearance(named: .darkAqua)
            var job = TodoSchedule(prompt: "Tomorrow", enabled: false)
            job.lastRun = Date()
            job.result = "Synthetic result"
            guard app.planner.save(job) else { throw Failure.failed("schedule fixture") }
            app.planner.showScheduled = true
            try await click("inspectSchedule", in: window)
            try await wait("schedule inspector") { target("inspectClose", window.contentView) != nil }
            guard app.planner.draft == nil, app.editTodo == nil else { throw Failure.failed("schedule opened editor") }
            try await click("inspectClose", in: window)
            try await click("scheduleTitle", in: window)
            try await wait("inline date opened timing") {
                (target("inspectHeading", window.contentView) as? Target)?.value == "Timing"
            }
            try await click("inspectClose", in: window)
            guard let item = app.desk.todos.first else { throw Failure.failed("missing task") }
            app.inspectTodo(item.id)
            try await wait("external inspection of completed row") {
                app.todoInspectionID == nil && target("oddotChat", window.contentView) != nil && app.editTodo == nil
            }
            guard app.persist(JournalTodo(text: "Unrelated incoming to-do")) else { throw Failure.failed("incoming fixture") }
            try await click("oddotChat", in: window)
            try await wait("Oddot attachment") {
                let pair = app.desk.taskPairs?.first { $0.todo == item.id }
                return app.mode == .chat && app.chosen.first == pair?.task && pair != nil
            }
            guard app.section == .oddot, app.pending == nil, app.workDraft.isEmpty else { throw Failure.failed("chat draft") }
        default: throw Failure.failed("phase")
        }
        guard !NSApp.isActive, !app.storageProblem, !memory.error else { throw Failure.failed(phase) }
        print("PASS window", phase, "pid", getpid())
    }
}
