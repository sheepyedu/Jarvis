import AppKit
import SwiftUI

@main struct JarvisVisualCheck {
    @MainActor static func main() async throws {
        let application = NSApplication.shared
        application.setActivationPolicy(.accessory)
        let fm = FileManager.default
        let test = fm.temporaryDirectory.appendingPathComponent("JarvisChecks-" + UUID().uuidString)
        defer { try? fm.removeItem(at: test) }
        let state = JarvisStore(dataFolder: test)
        let catalog = MemoryStore(folder: test)
        let out = URL(fileURLWithPath: CommandLine.arguments[1])
        try fm.createDirectory(at: out, withIntermediateDirectories: true)
        let size = NSSize(width: 1160, height: 748)
        let win = NSWindow(
            contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false
        )
        win.isReleasedWhenClosed = false
        let view = NSHostingView(
            rootView: RootDesk().environmentObject(state).environmentObject(catalog))
        view.frame = NSRect(origin: .zero, size: size)
        win.contentView = view
        func render(_ title: String, _ width: Int = 1160, _ height: Int = 748) async throws {
            win.setContentSize(NSSize(width: width, height: height))
            view.frame = NSRect(x: 0, y: 0, width: width, height: height)
            win.appearance = NSAppearance(named: (state.english || title.hasSuffix("-dark")) ? .darkAqua : .aqua)
            try await Task.sleep(
                for: .milliseconds(
                    title == "assistant" || title.contains("editor") || title.contains("composer")
                        || title == "folded" ? 1250 : 740))
            view.layoutSubtreeIfNeeded()
            guard view.bounds.size == NSSize(width: width, height: height) else {
                throw NSError(
                    domain: "Jarvis.Layout", code: 1,
                    userInfo: [
                        NSLocalizedDescriptionKey: "Unexpected bounds in " + title + " "
                            + String(describing: view.bounds)
                    ])
            }
            print(title, view.bounds.size)
            view.needsDisplay = true
            guard
                let rep = NSBitmapImageRep(
                    bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8,
                    samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0,
                    bitsPerPixel: 0)
            else { return }
            win.effectiveAppearance.performAsCurrentDrawingAppearance { view.cacheDisplay(in: view.bounds, to: rep) }
            try rep.representation(using: .png, properties: [:])?.write(
                to: out.appendingPathComponent(title + ".png"))
        }
        state.name = "Taylor"
        state.english = false
        state.account = WorkAccount(signedIn: true)
        try await render("assistant")
        state.composing = true
        try await render("editor")
        state.composing = false
        for section in SectionID.allCases.dropFirst() {
            state.section = section
            try await render(section.rawValue)
        }
        state.section = .jarvis
        try await render("home-dark")
        state.composing = true
        try await render("composer-dark")
        state.composing = false
        state.navigate(.topic(.people))
        try await render("people-dark")
        state.navigate(.page(.memory))
        try await render("memory-dark")
        for topic in MemoryCategory.allCases { state.sidebar.toggle(.topic(topic)) }
        try await render("memory-pins-dark", 1020, 670)
        state.navigate(.topic(.people))
        precondition(state.focusedTopic == .people)
        try await render("people-pinned-dark")
        state.english = true
        try await render("people-pinned-en", 1020, 670)
        state.english = false
        state.navigate(.page(.memory))
        precondition(state.focusedTopic == nil)
        try await render("profiles-dark", 1020, 670)
        for topic in MemoryCategory.allCases where topic != .people {
            state.navigate(.topic(topic))
            precondition(state.focusedTopic == topic)
            let dark = topic == .tasks || topic == .life
            try await render(topic.rawValue + (dark ? "-pinned-dark" : "-pinned"), 1020, 670)
        }
        state.sidebar = SidebarLayout()
        state.section = .jarvis
        state.mode = .review
        try await render("review")
        try await render("review-dark")
        state.mode = .tasks
        try await render("tasks-empty-dark")
        let prior = state.desk.todos
        let examples = TaskExamples.facts(Date())
        var sample = state.desk
        _ = try TodoDiscovery.apply(
            TaskExamples.reply, evidence: examples, newIDs: Set(examples.map(\.id)), now: Date(), english: false,
            to: &sample)
        sample.tracking?.policy.sources = ["jarvis", "done", "feishu", "gmail", "messages"]
        sample.todos[0].priority = true
        sample.todos[0].due = Date().addingTimeInterval(28_000)
        sample.todos[2].due = Date().addingTimeInterval(45_000)
        state.desk = sample
        state.persist(JournalTodo(text: "约好展览场地", finished: Date()))
        state.persist(JournalTodo(text: "收齐三张作品图", finished: Date()))
        try await render("tasks-dark")
        try await render("tasks-light", 1020, 670)
        let first = state.desk.todos.first { $0.insight != nil }!
        func sheet<V: View>(_ name: String, _ content: V) async throws {
            let panel = NSHostingView(
                rootView: content.environmentObject(state).environmentObject(catalog)
                    .background(Color(white: 0.135)).environment(\.colorScheme, .dark))
            let bounds = panel.fittingSize
            let dialog = NSWindow(
                contentRect: NSRect(origin: .zero, size: bounds), styleMask: .borderless, backing: .buffered,
                defer: false)
            dialog.appearance = NSAppearance(named: .darkAqua)
            panel.frame = NSRect(origin: .zero, size: bounds)
            dialog.contentView = panel
            try await Task.sleep(for: .milliseconds(250))
            panel.layoutSubtreeIfNeeded()
            let rep = panel.bitmapImageRepForCachingDisplay(in: panel.bounds)!
            dialog.effectiveAppearance.performAsCurrentDrawingAppearance {
                panel.cacheDisplay(in: panel.bounds, to: rep)
            }
            try rep.representation(using: .png, properties: [:])!.write(to: out.appendingPathComponent(name + ".png"))
            print(name, panel.bounds.size)
        }
        try await sheet(
            "todo-source",
            TodoOrigins(title: first.text, reason: first.insight?.reason, proofs: first.proofs!, english: false))
        var edited = SidebarLayout()
        edited.toggle(.topic(.people))
        edited.toggle(.topic(.life))
        try await sheet("sidebar-editor", SidebarEditor(layout: edited))
        try checkPortraits(at: test)
        state.memoryCategory = nil
        try await sheet("memory-sample", MemoryView(sample: true).frame(width: 890, height: 739).padding(22))
        try checkSidebar(at: test)
        try SkyChecks.run(out)
        checkPeopleLayout()
        try checkLocalConnectors(at: test)
        WeChatChecks.run()
        try await sheet("wechat-search", WeChatChecks.example())
        try await sheet("wechat-panel", ConnectorPanel(id: "wechat"))
        state.english = true
        try await sheet("wechat-english", ConnectorPanel(id: "wechat"))
        state.english = false
        try await sheet(
            "connector-import", ConnectorsView(importing: true).frame(width: 886, height: 615).padding(24))
        try await sheet("todo-results", AutoArchiveSheet())
        try await sheet("todo-schedule", ScheduleEditor(planner:state.planner,job:TodoSchedule(prompt:"今日工作清单")))
        try await render("tasks-list-dark")
        for page in [BriefingKind.guide, .review] {
            let key = BriefingKey(page, day: Date(), home: test)
            let text =
                page == .guide
                ? """
                先确认入口尺寸，减少展板送印后的返工。
                ## 第一件事
                带着最新平面图核对入口宽度，标出需要调整的展板。
                ## 接下来
                把尺寸放在简报首行，再列出三张作品图对应的位置。
                ## 送印前
                逐项核对数量和印刷规格，暂时没有尺寸的项目单独留出。
                """
                : """
                展览场地已经约好，三张作品图也已收齐。
                ## 已有进展
                场地和图稿都已就绪，下一步可以确认现场的摆放方式。
                ## 还需确认
                现有记录里没有入口宽度和最终展板尺寸。
                ## 明天的第一步
                对照平面图确认动线，再核对印刷清单。
                """
            try fm.createDirectory(at: key.url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(BriefingPage(body: text)).write(to: key.url)
            BriefingStore.shared.load(key)
            state.mode = page == .guide ? .tasks : .review
            try await render(page == .guide ? "guide-sample-dark" : "report-sample-dark")
        }
        state.desk.todos = prior
        state.english = true
        state.mode = .chat
        try await render("english", 1020, 670)
        state.composing = true
        try await render("editor-small", 1020, 670)
        state.draft = String(repeating: "Retain my draft\n", count: 8)
        try await render("editor-tall", 1020, 670)
        state.composing = false
        try await render("folded", 1020, 670)
        state.draft = ""
        state.navigate(.topic(.people))
        try await render("people-small", 1020, 670)
        state.navigate(.page(.memory))
        try await render("memory-small", 1020, 670)
        try await render("memory-small-again", 1020, 670)
        state.section = .jarvis
        state.mode = .tasks
        state.persist(JournalTodo(text: "Check visual layouts", due: Date(), priority: true))
        try await render("tasks", 1020, 670)
        state.handoff("Review this plan")
        precondition(state.workDraft == "Review this plan" && state.section == .work)
        try await render("work-small", 1020, 670)
        state.section = .connectors
        try await render("connections-small", 1020, 670)
        precondition(JarvisStore(dataFolder: test).desk.todos.count == 1)
        try checkTaskEngine(test)
        try checkDesk(state, catalog)
        try checkSignalInputs(at: test)
        try checkAurora(out)
        print("Preview, data, scope and handoff checks passed")
    }
}
