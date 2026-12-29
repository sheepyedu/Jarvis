import AppKit
import QuartzCore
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

    // The reference buttons write to the system clipboard. Inspect their actual
    // labels without pressing them, including when separate launches share IDs.
    static func checkReference(_ expected: String, in window: NSWindow, inspector: Bool = false) async throws {
        try await wait("expected \(expected) on \(inspector ? "inspector" : "row")") {
            let id = inspector ? "todoInspectorReference" : "todoRowReference"
            return (target(id, window.contentView) as? Target)?.value == expected
        }
    }

    static func click(_ id: String, in window: NSWindow, trackMouse: Bool = false, firstWord: Bool = false,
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
        guard let button = target(id, window.contentView), button.window === window else { throw Failure.failed(id) }
        let top = button.isFlipped ? button.bounds.minY + 8 : button.bounds.maxY - 8
        let point = CGPoint(x: trackMouse || firstWord ? 8 : button.bounds.midX, y: firstWord ? top : button.bounds.midY)
        try sendClick(id, at: button.convert(point, to: nil), in: window, trackMouse: trackMouse)
    }

    static func sendClick(_ id: String, at point: NSPoint, in window: NSWindow, trackMouse: Bool = false) throws {
        guard !NSApp.isActive, window.windowNumber > 0, window.isVisible, let content = window.contentView,
              content.bounds.contains(content.convert(point, from: nil)) else { throw Failure.failed(id) }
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

    // Keep the same DeskSurface mounted across the actual DeskHome transitions.
    // The editor fixture intentionally unmounts it on leaving the to-do list.
    static func checkPages(_ window: NSWindow, home: URL) async throws {
        let app = OddotStore(dataFolder: home.appendingPathComponent("desktop"))
        let memory = MemoryStore(folder: home.appendingPathComponent("memory"))
        app.english = false
        app.mode = .tasks
        app.assistantLibrary = memory
        let date = Date()
        let person = MemoryRecord(title: "小鹿", body: "虚构联络人", category: .people)
        let project = MemoryRecord(title: "纸鸢", body: "虚构展览", category: .projects)
        guard memory.commitConsolidation([person, project]) else { throw Failure.failed("page records") }
        var desk = PersonalDesk()
        for i in 1...6 {
            let start = i.isMultiple(of: 2) ? "明天 10:15 和小鹿检查纸鸢展览" : "联系同组成员并检查风筝展览"
            let action = start + "，确认第\(i)组展台的场地与音响安排，整理反馈并附上演示清单。"
            let proof = TodoProof(id: "proof-\(i)", appID: "manual", date: date,
                                  summary: "展台 \(i)", excerpt: "测试摘要", mine: true)
            var item = JournalTodo(text: "准备展台 \(i)", due: i > 4 ? date : nil,
                                   created: date.addingTimeInterval(Double(i - 6)), proofs: [proof])
            item.plan = TodoPlan(action: action, importance: 1, progress: i * 10)
            desk.todos.append(item)
        }
        app.desk = desk
        app.bindTaskSync(memory)
        app.syncTasks()
        var history = DreamHistory()
        history.cursor = date
        for i in 0..<10 {
            let end = date.addingTimeInterval(-Double(i) * 3600)
            history.entries.append(DreamEntry(stage: .increment, start: end.addingTimeInterval(-600),
                                              end: end, saved: end, sources: ["manual": 1], summary: "整理 \(i)"))
        }
        try history.save(app.home)

        window.setContentSize(NSSize(width: 1210, height: 780))
        window.contentView = NSHostingView(rootView: DeskSurface().environmentObject(app)
            .environmentObject(memory).environment(\.locale, app.locale))
        // A synthetic profile starts with the standard 230 pt sidebar and a
        // centered Chinese tab strip. Verify the resulting destination each time.
        func switchTo(_ mode: DeskMode, offset: CGFloat) async throws {
            guard let view = window.contentView else { throw Failure.failed("missing desk") }
            let point = NSPoint(x: (view.frame.width + 230) / 2 + offset, y: view.frame.height - 33)
            let leavingRows = app.mode == .tasks && mode != .tasks && target("toggle", view) != nil
            let start = ContinuousClock.now
            try sendClick(mode.rawValue, at: point, in: window)
            try await wait("mode \(mode)") { app.mode == mode }
            if leavingRows {
                // Inspect the first layout. Waiting for the fade to finish would
                // miss a retained lazy list updating its menus during navigation.
                view.layoutSubtreeIfNeeded()
                CATransaction.flush()
                guard target("toggle", view) == nil, target("inspect", view) == nil else {
                    throw Failure.failed("outgoing to-do rows still mounted on \(mode)")
                }
            }
            // Force another main-queue turn. A synchronous state change alone
            // can succeed just before layout starts starving subsequent input.
            try await Task.sleep(for: .milliseconds(25))
            guard start.duration(to: .now) < .seconds(2) else { throw Failure.failed("stalled on \(mode)") }
        }
        for narrow in [false, true] {
            if narrow { window.setContentSize(NSSize(width: 950, height: 690)) }
            // Newest and furthest along is displayed first, but keeps number six.
            try await checkReference("#6", in: window)
            try await click("inspect", in: window, firstWord: true)
            try await wait("inline date") { (target("inspectHeading", window.contentView) as? Target)?.value == "时间" }
            try await checkReference("#6", in: window, inspector: true)
            app.reviewDay = date
            try await switchTo(.review, offset: 40)
            try await wait("review mounted") { app.reviewDay == nil }
            // Exercise both a completed fade and a second click mid-transition.
            if !narrow { try await Task.sleep(for: .milliseconds(250)) }
            try await switchTo(.dream, offset: 120)
            try await wait("history loaded and outgoing list removed") {
                DreamRuntime.shared.history.entries.first?.id == history.entries.first?.id
                    && target("inspect", window.contentView) == nil
            }
            try await switchTo(.tasks, offset: -40)
            try await checkReference("#6", in: window)
            try await click("source", in: window)
            try await wait("source after transition") {
                (target("inspectHeading", window.contentView) as? Target)?.value == "来源摘要"
            }
            try await checkReference("#6", in: window, inspector: true)
            try await click("inspectClose", in: window)
            try await wait("close after transition") { target("inspectClose", window.contentView) == nil }
        }
        // Moving between filters must preserve the identity of the clicked row.
        guard let lastID = desk.todos.last?.id else { throw Failure.failed("missing page fixture") }
        try await click("toggle", in: window)
        try await wait("wrong completed row") {
            app.desk.todos.filter { $0.finished != nil }.map(\.id) == [lastID]
        }
        try await checkReference("#5", in: window)
        try await click("completed", in: window)
        try await checkReference("#6", in: window)
        try await click("toggle", in: window)
        try await wait("completed list after reopening") {
            app.desk.todos.allSatisfy { $0.finished == nil } && target("toggle", window.contentView) == nil
        }
        try await switchTo(.review, offset: 40)
        try await switchTo(.tasks, offset: -40)
        try await checkReference("#6", in: window)
        guard !app.storageProblem, !memory.error, app.editTodo == nil, window.attachedSheet == nil else {
            throw Failure.failed("switch side effect")
        }
        print("PASS to-do references, inline dates and page transitions at two widths")
    }

    // Stream a valid, roughly 58 MiB ledger. Building the entire dictionary
    // first would make fixture allocation dominate the memory measurement.
    private static func checkboxHistory(_ desktop: URL) throws {
        let encoder = JSONEncoder()
        let stamp = DreamStamp(at: Date(timeIntervalSinceReferenceDate: 700_000_000),
                               signature: "synthetic-test-stamp", source: "manual", revision: 1)
        let value = String(decoding: try encoder.encode(stamp), as: UTF8.self)
        let data = try encoder.encode(DreamHistory())
        guard let seen = data.range(of: Data("\"seen\":{}".utf8)) else { throw Failure.failed("history format") }
        let path = DreamHistory.file(desktop)
        try data.prefix(seen.upperBound - 1).write(to: path)
        let file = try FileHandle(forWritingTo: path)
        defer { try? file.close() }
        try file.seekToEnd()
        for start in stride(from: 0, to: 570_000, by: 1_000) {
            var chunk = ""
            for i in start..<(start + 1_000) {
                if i != 0 { chunk += "," }
                chunk += "\"synthetic-task-\(i)\":\(value)"
            }
            try file.write(contentsOf: Data(chunk.utf8))
        }
        try file.write(contentsOf: data.suffix(from: seen.upperBound - 1))
        print("Checkbox history bytes", try file.offset())
    }

    private static func checkCheckboxes(_ home: URL) async throws {
        let desktop = home.appendingPathComponent("desktop")
        let folder = home.appendingPathComponent("memory")
        let app = OddotStore(dataFolder: desktop)
        let memory = MemoryStore(folder: folder)
        app.assistantLibrary = memory
        app.mode = .tasks
        app.english = false
        let now = Date()
        var desk = PersonalDesk()
        let project = MemoryRecord(title: "纸鸢", body: "展览", category: .projects)
        var cards = [project] + (1...116).map { MemoryRecord(title: "资料 \($0)", body: "样例", category: .knowledge) }
        for local in [false, true] {
            for i in 0..<(local ? 7 : 6) {
                let created = now.addingTimeInterval(Double(i - 20) * 60)
                let prefix = local ? "本机样例" : "展览样例"
                let text = "\(prefix) \(i) 明天和小鹿检查纸鸢展览，确认场地与音响安排，整理反馈并附上演示清单。"
                let done = i >= (local ? 5 : 4)
                var todo = JournalTodo(text: text, due: i < 2 ? now : nil, priority: i < 2,
                                       created: created, finished: done ? created : nil)
                todo.plan = TodoPlan(action: text, importance: 1, progress: (local ? 99 : 88) - i)
                if local {
                    if i == 0 {
                        todo.suggestCompletion(at: created, reason: "本机材料已交付", evidence: ["test"], sources: ["manual"])
                    }
                    var row = MemoryRecord(id: todo.id, title: text, body: "本机正文 \(i)", category: .tasks,
                                           updated: created, isPrivate: true, state: done ? 4 : 1)
                    row.importance = i < 2 || i == 4 ? 2 : 1
                    row.deadline = todo.due
                    if i != 4 { row.privateReminder = todo } // Also exercise an unbound, projected task.
                    cards.append(row)
                } else {
                    desk.todos.append(todo)
                    if i == 0 {
                        var linked = TaskSync.mirror(todo, id: UUID())
                        linked.links = [project.id]
                        cards.append(linked)
                    }
                }
            }
        }
        guard memory.commitConsolidation(cards) else { throw Failure.failed("checkbox cards") }
        app.desk = desk
        app.bindTaskSync(memory)
        app.syncTasks()
        // Model an existing library. The initial privacy migration and mirror
        // creation are complete before the large ledger and user clicks.
        try checkboxHistory(desktop)
        func visible(_ done: Bool) -> [JournalTodo] {
            TaskSync.visible(memory.records, app.desk, at: now, finished: done)
        }
        func references(_ store: OddotStore, _ library: MemoryStore) throws -> [UUID: String] {
            var result: [UUID: String] = [:]
            for done in [false, true] {
                for row in TaskSync.visible(library.records, store.desk, at: now, finished: done) {
                    let prefix = row.privateTaskID == nil ? "#" : "#P"
                    guard let ref = store.todoReference(row), ref.hasPrefix(prefix),
                          let number = Int(ref.dropFirst(prefix.count)), number > 0,
                          result.updateValue(ref, forKey: row.id) == nil else { throw Failure.failed("missing reference") }
                }
            }
            guard result.count == 13, Set(result.values).count == 13 else { throw Failure.failed("duplicate reference") }
            return result
        }
        guard visible(false).count == 9, visible(true).count == 4, memory.records.count == 130,
              app.desk.taskPairs?.count == 6 else { throw Failure.failed("mixed task fixture") }
        let original = try references(app, memory)
        var done = Set(visible(true).map(\.id))
        func verify() throws {
            let raw = try Data(contentsOf: desktop.appendingPathComponent("desk-v1.json"))
            let saved = try JSONDecoder().decode(PersonalDesk.self, from: raw)
            let rows = try JSONDecoder().decode([MemoryRecord].self,
                from: Data(contentsOf: folder.appendingPathComponent("library-v1.json")))
            guard !DreamTransaction.hasPending(home: desktop), !app.storageProblem, !memory.error,
                  saved.todos.count == 6, saved.taskPairs?.count == 6, rows.count == 130,
                  Set(TaskSync.visible(rows, saved, at: now, finished: true).map(\.id)) == done,
                  Set(visible(true).map(\.id)) == done, try references(app, memory) == original
            else { throw Failure.failed("lost checkmark or changed number") }
            for pair in saved.taskPairs ?? [] {
                guard let task = rows.first(where: { $0.id == pair.task }), !task.isPrivate,
                      pair.done == done.contains(pair.todo), (task.state >= 4) == pair.done
                else { throw Failure.failed("stale task mirror") }
            }
            let json = String(decoding: raw, as: UTF8.self)
            for row in cards where row.isPrivate {
                guard !json.localizedCaseInsensitiveContains(row.id.uuidString),
                      !json.contains(row.title), !json.contains(row.body)
                else { throw Failure.failed("private task leaked into desk") }
            }
        }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1210, height: 780),
            styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        window.contentView = NSHostingView(rootView: DeskSurface().environmentObject(app).environmentObject(memory))
        window.orderFrontRegardless()
        let first = Array(visible(false).prefix(3))
        guard first[0].proposedCompletion != nil, first[1].privateTaskID != nil, first[2].privateTaskID == nil
        else { throw Failure.failed("expected suggestion, private and linked public tasks") }
        try app.beginDreamWrites(memory)
        try await click("toggle", in: window)
        try verify()
        app.endDreamWrites(memory)
        for reopening in [false, true] {
            if reopening { try await click("completed", in: window) }
            for item in reopening ? Array(first.reversed()) : first {
                guard let ref = original[item.id], visible(reopening).first?.id == item.id
                else { throw Failure.failed("unexpected row order") }
                try await checkReference(ref, in: window)
                if !reopening {
                    try await click("inspect", in: window)
                    try await checkReference(ref, in: window, inspector: true)
                }
                var start = 0.0
                try await click("toggle", in: window) { start = ProcessInfo.processInfo.systemUptime }
                let pending = app.taskSyncPending
                func milliseconds() -> Int { Int((ProcessInfo.processInfo.systemUptime - start) * 1000) }
                let returned = milliseconds()
                if reopening { done.remove(item.id) } else { done.insert(item.id) }
                try await Task.sleep(for: .milliseconds(16))
                window.contentView?.layoutSubtreeIfNeeded()
                CATransaction.flush()
                let frame = milliseconds()
                try verify()
                print("Checkbox", ref, reopening ? "reopen" : "complete", "eventMs", returned, "layoutMs", frame,
                      "verifiedMs", milliseconds(), "syncPendingAtReturn", pending)
                guard frame < 2_000 else { throw Failure.failed("slow checkbox " + ref) }
                try await wait("stale checkbox inspector") { target("inspectClose", window.contentView) == nil }
            }
        }
        let restored = OddotStore(dataFolder: desktop)
        let library = MemoryStore(folder: folder)
        restored.assistantLibrary = library
        restored.bindTaskSync(library)
        guard try references(restored, library) == original, !NSApp.isActive else { throw Failure.failed("reopened references") }
        print("PASS checkbox, linked and private tasks, read-only, numbering and persistence")
    }

    static func run(_ phase: String, _ home: URL) async throws {
        if phase == "checkbox" {
            try await checkCheckboxes(home.appendingPathComponent("checkbox"))
            return
        }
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
            try await checkReference("#1", in: window)
            try await click("inspect", in: window)
            try await wait("right inspector") { target("inspectClose", window.contentView) != nil }
            try await checkReference("#1", in: window, inspector: true)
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
            try await checkReference("#1", in: window)
            try await click("inspect", in: window)
            try await wait("inspector before completion") { target("inspectClose", window.contentView) != nil }
            try await checkReference("#1", in: window, inspector: true)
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
            try await checkReference("#1", in: window)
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
            try await checkReference("#1", in: window, inspector: true)
            guard app.persist(JournalTodo(text: "Unrelated incoming to-do")) else { throw Failure.failed("incoming fixture") }
            try await checkReference("#1", in: window, inspector: true)
            try await click("oddotChat", in: window)
            try await wait("Oddot attachment") {
                let pair = app.desk.taskPairs?.first { $0.todo == item.id }
                return app.mode == .chat && app.chosen.first == pair?.task && pair != nil
            }
            guard app.section == .oddot, app.pending == nil, app.workDraft.isEmpty else { throw Failure.failed("chat draft") }
            try await checkPages(window, home: home.appendingPathComponent("pages"))
        default: throw Failure.failed("phase")
        }
        guard !NSApp.isActive, !app.storageProblem, !memory.error else { throw Failure.failed(phase) }
        print("PASS window", phase, "pid", getpid())
    }
}
