import AppKit
import SwiftUI

/// Compile with check-topics.sh. Only synthetic records in the private test folder.
@main @MainActor
enum TopicChecks {
    static func checkTopicChat(in folder: URL) throws {
        let app = JarvisStore(dataFolder: folder)
        app.chatInput.toolsEnabled = true
        app.homeAccess = .full
        var project = MemoryRecord(
            title: "展览", body: "原计划", category: .projects, state: 1, fields: ["3": "确认展厅"])
        let task = MemoryRecord(
            title: "画册", body: "核对页数", category: .tasks, state: 2, fields: ["3": "周五"],
            importance: 2)
        let preview = JarvisStore.context(task)
        precondition(preview.components(separatedBy: "\n")[2] == task.topicRank.label(JarvisLanguage.english))
        let old = ChatLog()
        app.desk.chats = [old]
        app.openChat(old.id)
        app.draft = "待补充的旧草稿"
        app.chosen = [project.id]
        app.navigate(.topic(.tasks))
        app.openTopicChat(task)
        precondition(app.section == .jarvis && app.mode == .chat && app.composing)
        precondition(app.chatID == nil && app.pending == nil && app.draft.isEmpty)
        precondition(app.desk.chats.count == 1 && app.desk.chats[0].entries.isEmpty)
        precondition(app.chosen == [task.id])
        app.openTopicChat(task)
        precondition(app.chosen == [task.id])
        app.draft = "继续整理"
        app.openTopicChat(project)
        project.body = "更新的计划"
        let attached = app.chatAttachments(in: [project, task])
        precondition(app.draft == "继续整理" && attached == [task, project])
        let prompt = try HomeChat(access: .selected, sources: [], directory: folder).prompt(
            question: app.draft, history: [], attachments: attached, english: false)
        for value in [task.id.uuidString, project.id.uuidString, "更新的计划", "确认展厅", "核对页数", "周五", "进行中", "重要"] {
            precondition(prompt.contains(value), "Missing topic context: \(value)")
        }
        precondition(!prompt.contains("原计划") && !prompt.contains("待补充的旧草稿"))
        app.openChat(old.id)
        precondition(app.chosen == [project.id] && app.draft == "待补充的旧草稿")
        app.openChat()
        project.isPrivate = true
        app.openTopicChat(project)
        precondition(app.chatAttachments(in: [project]) == [project])
        app.homeAccess = .memory
        precondition(app.chatAttachments(in: [project]).isEmpty)
        app.homeAccess = .full
        app.chatInput.toolsEnabled = false
        precondition(app.chatAttachments(in: [project]).isEmpty)
        app.chatInput.toolsEnabled = true
        project.frozenAt = Date()
        precondition(app.chatAttachments(in: [project]).isEmpty)
        precondition(app.chatAttachments(in: []).isEmpty)
        let reminder=JournalTodo(text:"交付附录",due:Date(timeIntervalSince1970:1798005600))
        app.chosen=[]
        app.desk.todos.append(reminder)
        app.sendToJarvis(reminder)
        let attachment=app.chatAttachments(in:[])
        precondition(attachment.count==1 && attachment.first?.id==reminder.id)
        let context=JarvisStore.context(attachment[0])
        precondition(context.contains("交付附录") && context.contains("2026-12-23"))
        app.chosen=[]
        print("PASS project and task handoff, retained draft, current context, no auto-send, privacy and freeze.")
    }

    static func checkClassifications(in folder: URL) throws {
        let now = Date()
        let cal = Calendar.current
        let old = cal.date(byAdding: .day, value: -46, to: now)!
        let dormant = MemoryRecord(
            title: "旧计划", body: "", category: .projects, state: 1,
            occurred: old, dreamManaged: true)
        var active = dormant
        active.lastActivity = now
        var pinned = dormant
        pinned.pinned = true
        var future = dormant
        future.occurred = now.addingTimeInterval(3600)
        var recent = dormant
        recent.occurred = cal.date(byAdding: .day, value: -44, to: now)
        precondition(dormant.isDormantProject && dormant.topicFilterState == 4 && dormant.state == 1)
        precondition([active, pinned, future, recent].allSatisfy { !$0.isDormantProject })
        precondition(dormant.dormantProject(at: cal.date(byAdding: .day, value: 45, to: old)!, calendar: cal))
        let projects = (0..<26).map {
            MemoryRecord(title: String($0), body: "", category: .projects, state: $0 < 13 ? $0 % 3 : 3 + $0 % 2)
        }
        let sections = ProjectSections(projects + [dormant])
        precondition(sections.active.count == 13 && sections.inactive.count == 14)
        precondition(Set(projects.map(\.projectSymbol)).count == 5)
        for rows in [sections.active, sections.inactive] {
            precondition(ProjectSections.page(rows, expanded: false) == rows.prefix(10))
            precondition(Array(ProjectSections.page(rows, expanded: true)) == rows)
        }
        precondition(ProjectProgress(done: 0, total: 2) == .notStarted)
        precondition(ProjectProgress(done: 1, total: 3) == .started)
        precondition(ProjectProgress(done: 1, total: 2) == .halfway)
        precondition(ProjectProgress(done: 2, total: 2) == .complete)

        let oldTask = TopicActions.draft(.tasks)
        let decoded = try JSONDecoder().decode(MemoryRecord.self, from: JSONEncoder().encode(oldTask))
        precondition(decoded.importance == nil && decoded.topicRank == .unassigned)
        let all = TopicRank.allCases.map { TopicRefinement(rank: $0).applying(to: TopicActions.draft(.tasks)) }
        precondition(all.count == 4 && all.filter(TopicRefinement().matches).count == 4)
        for rank in TopicRank.allCases {
            let filter = TopicRefinement(rank: rank)
            let hits = all.filter(filter.matches)
            precondition(hits.count == 1 && hits[0].topicRank == rank)
            let note = filter.applying(to: TopicActions.draft(.knowledge))
            precondition(filter.matches(note) && note.topicRank == rank)
        }
        precondition(Set(TopicRank.allCases.map(\.color)).count == 4)
        precondition(all.reversed().sorted(by: TopicOrder.priority.precedes).first?.topicRank == .important)

        let model = MemoryStore(folder: folder)
        precondition(model.commitConsolidation([dormant]))
        model.chooseTopicState(1, for: dormant)
        precondition(model.records.first?.isDormantProject == false)
        var row = all.first!
        row.title = "核对展位"
        precondition(model.canSaveDraft(row, original: nil) && model.save(row))
        let initial = model.records.first { $0.id == row.id }!
        let reloaded = MemoryStore(folder: folder)
        let saved = reloaded.records.first { $0.id == row.id }!
        precondition(saved.importance == 2)
        precondition(model.canSaveDraft(row, original: initial) && !model.canSaveDraft(row, original: nil))
        model.chooseTopicState(4, for: row)
        precondition(!model.canSaveDraft(row, original: initial))
        precondition(model.remove(row.id) && !model.canSaveDraft(row, original: initial))
        print("PASS project cap, dormancy, restoration, task progress, task and knowledge ranking, stale editor.")
    }

    static func checkRetiredCategory(in folder: URL) throws {
        precondition(MemoryCategory.allCases == [.people, .projects, .tasks, .knowledge])
        precondition(MemoryCategory(rawValue: "life") == nil)
        let note = MemoryRecord(title: "Old note", body: "Original", category: .knowledge, isPrivate: true,
                                state: 1, fields: ["0": "Hike", "2": "River"], links: [UUID()], pinned: true)
        var archived = note
        archived.id = UUID()
        archived.frozenAt = .now
        let data = try JSONEncoder().encode([note, archived])
        let old = String(decoding: data, as: UTF8.self).replacingOccurrences(of: #""knowledge""#, with: #""life""#)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("library-v1.json")
        try Data(old.utf8).write(to: file)
        let library = MemoryStore(folder: folder)
        precondition(!library.error && library.matchesSavedLibrary())
        precondition(library.records.count == 1 && library.allRecords.count == 2)
        let row = library.records[0]
        precondition(row.id == note.id && row.isPrivate && row.links == note.links && row.pinned)
        precondition(row.category == .knowledge && row.state == 0 && row.fields.isEmpty)
        precondition(row.body == "Original\n\n原状态：计划\n活动与场景：Hike\n时间与地点：River")
        precondition(library.allRecords.contains { $0.id == archived.id && $0.isFrozen && $0.category == .knowledge })
        precondition(library.add(title: "New note", body: "Other"))
        let restored = MemoryStore(folder: folder)
        precondition(restored.allRecords == library.allRecords && restored.records.contains(row))
        print("PASS retired category imports once, preserving links, privacy, archive and note details")
    }

    static func checkRetiredTaskDomain() throws {
        let original = MemoryRecord(title: "跟进", body: "保留原文", category: .tasks,
                                    updated: Date(timeIntervalSince1970: 60), state: 2,
                                    links: [UUID()], importance: 2, deadline: Date(timeIntervalSince1970: 1000))
        let encoder = JSONEncoder()
        let decoder = JSONDecoder()
        let cases: [(String, String?, String)] = [
            ("work", nil, "work"), ("life", nil, "life"), ("life", "work", "mixed"),
            ("work", "life", "life"), ("work", "mixed", "mixed")
        ]
        for (legacy, scope, expectedScope) in cases {
            var json = try JSONSerialization.jsonObject(with: encoder.encode(original)) as! [String: Any]
            json["taskDomain"] = legacy
            json["memoryDomain"] = scope
            let task = try decoder.decode(MemoryRecord.self, from: JSONSerialization.data(withJSONObject: json))
            var expected = original
            expected.memoryDomain = expectedScope
            precondition(task == expected)
            precondition(WorkMemoryScope.standard.permits(task, enabled: []) == (expectedScope == "work"))
            let saved = try JSONSerialization.jsonObject(with: encoder.encode(task)) as! [String: Any]
            precondition(saved["taskDomain"] == nil)
        }
        let reminder = JournalTodo(text: "独立提醒", priority: true, created: original.updated)
        var json = try JSONSerialization.jsonObject(with: encoder.encode(reminder)) as! [String: Any]
        json["taskDomain"] = "life"
        let restored = try decoder.decode(JournalTodo.self, from: JSONSerialization.data(withJSONObject: json))
        precondition(restored == reminder)
        print("PASS legacy tasks and reminders retain content, priority, links and memory access scope")
    }

    static func main() async throws {
        NSApplication.shared.setActivationPolicy(.accessory)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("TopicChecks-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let app = JarvisStore(dataFolder: root.appendingPathComponent("desktop"))
        try checkTopicChat(in: root.appendingPathComponent("topic-chat"))
        try checkClassifications(in: root.appendingPathComponent("classifications"))
        let store = MemoryStore(folder: root.appendingPathComponent("memory"))
        let out = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let old = UserDefaults.standard.object(forKey: "language")
        defer { UserDefaults.standard.set(old, forKey: "language") }

        var sample = MemoryPreview.records(false)
        let task = sample.first { $0.category == .tasks }!
        let project = sample.first { $0.category == .projects }!
        let personal = sample.first { $0.category == .knowledge && $0.isPrivate }!
        let followup = TopicActions.draft(.tasks, linkedTo: personal)
        precondition(followup.state == 1 && followup.links == [personal.id] && followup.isPrivate)
        var active = task
        active.state = 2
        active.fields = ["1": "林一", "3": "周六午后", "4": "等场地方回复"]
        precondition(store.save(active))
        store.chooseTopicState(4, for: task)
        precondition(store.records.first?.fields == active.fields && store.records.first?.state == 4)
        store.chooseTopicState(9, for: task)
        precondition(store.records.first?.state == 4)
        precondition(store.remove(active.id))
        store.chooseTopicState(2, for: active)
        precondition(store.records.isEmpty)
        let cancelled = MemoryRecord(title: "撤销", body: "", category: .tasks, state: 5, links: [project.id])
        let completed = MemoryRecord(title: "交付", body: "", category: .tasks, state: 4, links: [project.id])
        var duplicate = project
        duplicate.links += [task.id, task.id, duplicate.id, UUID()]
        let index = TopicIndex([duplicate, task, cancelled, completed])
        precondition(index[duplicate].count == 3)
        precondition(TopicIndex.progress(index[duplicate]) == (1, 2))
        precondition([task, active, completed, cancelled].map(TopicIndex.lane) == [0, 1, 2, 2])
        let calendar = Calendar(identifier: .gregorian)
        try checkRetiredTaskDomain()
        try checkRetiredCategory(in: root.appendingPathComponent("legacy"))

        let size = NSSize(width: 774, height: 618)
        let frame = NSRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let sections: [MemoryCategory] = [.projects, .tasks, .knowledge]
        for type in sections { app.toggleShortcut(.topic(type)) }
        func capture<V: View>(_ page: V, _ name: String, dark: Bool) async throws {
            window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            let view = NSHostingView(
                rootView:
                    page.frame(maxWidth: .infinity, maxHeight: .infinity).padding(20).background(DeskBackground())
                    .environment(\.locale, app.locale).environmentObject(app).environmentObject(store)
                    .environmentObject(app.memoryRuntime))
            view.frame = frame
            window.contentView = view
            try await Task.sleep(for: .milliseconds(220))
            view.layoutSubtreeIfNeeded()
            precondition(view.bounds.size == size)
            let rep = NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: Int(size.width), pixelsHigh: Int(size.height), bitsPerSample: 8,
                samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0,
                bitsPerPixel: 0)!
            window.effectiveAppearance.performAsCurrentDrawingAppearance {
                view.cacheDisplay(in: view.bounds, to: rep)
            }
            try rep.representation(using: .png, properties: [:])!.write(to: out.appendingPathComponent(name + ".png"))
        }
        func render(_ type: MemoryCategory, _ name: String, dark: Bool, pinned: Bool = true) async throws {
            if pinned {
                app.navigate(.topic(type))
                precondition(app.focusedTopic == type)
            } else {
                app.navigate(.page(.memory))
                app.filterLibrary(type)
                precondition(app.focusedTopic == nil && app.memoryCategory == type)
            }
            try await capture(MemoryView(), name, dark: dark)
        }
        app.english = false
        try await render(.projects, "empty", dark: false)
        sample[sample.firstIndex(where: { $0.id == project.id })!].fields["3"] = "周日 10 点确认场地清单"
        sample[sample.firstIndex(where: { $0.id == task.id })!] = active
        sample[sample.firstIndex(where: { $0.category == .knowledge })!].fields["1"] = "样张对比，两组照明测试"
        sample.append(completed)
        let independentTask = MemoryRecord(
            title: "整理周末徒步装备", body: "列出需要借用的设备。", category: .tasks, state: 1, importance: 0)
        sample.append(independentTask)
        sample.append(MemoryRecord(title: "整理旧展览资料", body: "整理开幕后收到的照片。", category: .projects, state: 4))
        sample.append(MemoryRecord(title: "个人作品集", body: "初稿已确认。", category: .projects, state: 3))
        for offset in [0, 2, 8, 11, 35] {
            let date = calendar.date(byAdding: .day, value: -offset, to: Date())!
            sample.append(
                MemoryRecord(
                    title: "晨跑记录", body: "沿着运河跑了三公里。", category: .knowledge,
                    isPrivate: true, state: 0, fields: ["0": "河岸公园"], occurred: date))
        }
        for row in sample { precondition(store.save(row)) }
        // Return from a pinned board via Materials, then inspect the regular
        // overview and its destinations at the same compact content width.
        app.openMaterials()
        precondition(app.showingMaterials && app.focusedTopic == nil)
        app.navigate(.page(.memory))
        precondition(!app.showingMaterials && app.memoryCategory == nil && app.focusedTopic == nil)
        try await capture(MemoryView(), "overview", dark: false)
        try await capture(
            MemoryFullStatsView(records: store.records, preview: false, onBack: {},
                                onSelectCategory: { _ in }, onOpenRecord: { _ in }),
            "full-stats", dark: true)
        try await capture(
            DeskPanelCard {
                MemoryProjectDetailDrawer(initial: project, preview: false, onClose: {}).frame(width: 420)
            }, "project-drawer", dark: false)
        print("PASS memory overview routing, statistics and project drawer renders")
        for type in MemoryCategory.allCases {
            try await render(type, "library-" + type.rawValue, dark: false, pinned: false)
        }
        for type in sections { try await render(type, type.rawValue, dark: false) }
        app.openTopicChat(task)
        try await capture(Conversation(), "task-chat", dark: false)
        app.openChat()
        let taskEdit = store.records.first { $0.id == independentTask.id }!
        precondition(store.canSaveDraft(taskEdit, original: taskEdit))
        try await capture(MemoryEditor(initial: taskEdit, editingExisting: true) { _ in }, "task-edit", dark: false)
        let actions = TopicActions(preview: false, open: { _ in }, add: { _ in })
        let projects = store.records.filter { $0.category == .projects }
        let inactive =
            projects.filter { $0.state == 4 }
            + (1...11).map { i in
                MemoryRecord(
                    title: "季度展览记录 · \(i)", body: "", category: .projects, state: 1,
                    occurred: Date().addingTimeInterval(-90 * 86400), dreamManaged: true)
            }
        for (values, state, label) in [(projects, nil as Int?, "compact"), (inactive, 4, "inactive")] {
            try await capture(
                ScrollView {
                    MemoryTopicBoard(
                        type: .projects, items: values, results: values, library: store.records,
                        state: .constant(state), actions: actions, compact: true
                    ).padding(6)
                }, label, dark: false)
        }
        for row in store.records { precondition(store.remove(row.id)) }
        app.english = true
        for row in MemoryPreview.records(true) { precondition(store.save(row)) }
        for type in sections { try await render(type, type.rawValue + "-en", dark: true) }
        let note = store.records.first { $0.category == .knowledge }!
        try await capture(MemoryEditor(initial: note, editingExisting: true) { _ in }, "note-edit-en", dark: true)
        try await render(.tasks, "filtered", dark: true, pinned: false)
        print("Topic checks passed: navigation, dates, project links, state updates, privacy and isolated renders.")

        let fixture = URL(fileURLWithPath: ProcessInfo.processInfo.environment["JARVIS_PROJECT_ROOT"]!)
        precondition(fixture.standardizedFileURL.path == app.projectRoot.standardizedFileURL.path)
        let day = Calendar.current.startOfDay(for: Date())
        let end = Calendar.current.date(byAdding: .day, value: 1, to: day)!
        var desk = PersonalDesk()
        desk.todos = [
            JournalTodo(text: "跨日核对", created: day.addingTimeInterval(-60)),
            JournalTodo(text: "和同事确认动线", created: day.addingTimeInterval(36000)),
            JournalTodo(text: "正好隔天", created: end),
        ]
        app.desk = desk
        let batch = try DreamInputs.joined(
            root: root, sources: [], start: day.addingTimeInterval(-60),
            end: end.addingTimeInterval(1), project: app.projectRoot)
        precondition(batch.rows.count == 3)
        let refs = [batch.rows[1].ref, batch.rows[0].ref]
        let first = DreamMoment(
            at: day, title: "核对跨日安排", detail: "确认影展日程与展品的交接安排。", refs: refs,
            sources: ["todos", "calendar"])
        let second = DreamMoment(
            at: batch.rows[1].date, title: "展览现场讨论", detail: "确定入口和无障碍动线。",
            refs: [refs[0]], sources: ["todos"])
        let other = DreamMoment(at: end, title: "次日记录", detail: "", refs: [batch.rows[2].ref], sources: ["todos"])
        let entry = DreamEntry(stage: .late, start: day, end: end, moments: [other, second, first, first])
        var history = DreamHistory()
        history.log(entry, rows: batch.rows)
        let events = TimelineEvent.summaries(history, day: day)
        precondition(events.map(\.title) == [second.title, first.title])
        precondition(TimelineEvent.summaries(history, day: end).map(\.title) == [other.title])
        let proof = try await TimelineEvent.evidence(refs[1], history: history, app: app, selection: [])
        precondition(proof.date < day && proof.text == "跨日核对")
        history.hold([batch.rows[0]])
        try history.save(app.home)
        let privateProof = try await TimelineEvent.evidence(refs[1], history: history, app: app, selection: [])
        precondition(privateProof.text == proof.text)
        let hidden = try await DreamingEngine.evidence(
            ["ref": refs[1], "day": DreamHistory.stamp(proof.date)], app: app, selection: [])
        precondition((hidden["items"] as? [[String: Any]])?.isEmpty == true)
        for doc in DreamArchive.allCases {
            let file = doc.file(app.home, day: day)
            let bytes =
                doc == .report ? Data("## 核对记录\n模拟报告".utf8) : try JSONEncoder().encode(BriefingPage(body: "模拟复盘"))
            try bytes.write(to: file)
            let body = try doc.read(app.home, day: day)
            precondition(body.contains("模拟"))
            let redirect = doc.file(app.home, day: end)
            try FileManager.default.createSymbolicLink(at: redirect, withDestinationURL: file)
            precondition((try? doc.read(app.home, day: end)) == nil)
            let reader = NSHostingView(
                rootView: DreamArchiveReader(doc: doc, day: day, home: app.home, english: false))
            window.setContentSize(NSSize(width: 680, height: 510))
            window.contentView = reader
            try await Task.sleep(for: .milliseconds(200))
            reader.layoutSubtreeIfNeeded()
            precondition(reader.fittingSize == NSSize(width: 680, height: 510))
        }
        print(
            "Replay archive passed: local-only display, MCP filtering, report and review reader, symlink rejection.")
        app.homeAccess = .memory
        do {
            _ = try await TimelineEvent.evidence(refs[1], history: history, app: app, selection: [])
            preconditionFailure("Read source records after revocation")
        } catch MemoryTools.Issue.unavailable {}
        app.homeAccess = .full
        for raw in [false, true] {
            app.english = raw
            let bounds = NSRect(x: 0, y: 0, width: 750, height: 410)
            window.setContentSize(bounds.size)
            window.appearance = NSAppearance(named: raw ? .darkAqua : .aqua)
            let view = NSHostingView(
                rootView: DreamTimeline(history: history, day: .constant(day), raw: raw)
                    .padding(15).background(DeskBackground()).environment(\.locale, app.locale).environmentObject(app)
            )
            view.frame = bounds
            window.contentView = view
            try await Task.sleep(for: .milliseconds(400))
            view.layoutSubtreeIfNeeded()
            precondition(view.bounds.size == bounds.size)
            let rep = NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: Int(bounds.width), pixelsHigh: Int(bounds.height),
                bitsPerSample: 8,
                samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0,
                bitsPerPixel: 0)!
            window.effectiveAppearance.performAsCurrentDrawingAppearance {
                view.cacheDisplay(in: view.bounds, to: rep)
            }
            let file = raw ? "raw.png" : "timeline.png"
            try rep.representation(using: .png, properties: [:])!.write(to: out.appendingPathComponent(file))
        }
        print("Timeline passed: local day bounds, order, deduplication, cross-day source lookup and revocation.")
    }
}
