import AppKit
import SwiftUI

/// Synthetic museum records, with a fresh private profile for each test.
@main @MainActor enum DreamLayoutChecks {
    static func main() async throws {
        NSApplication.shared.setActivationPolicy(.accessory)
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("Oddot-DreamViews-" + UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let out = URL(fileURLWithPath: CommandLine.arguments[1])
        try fm.createDirectory(at: out, withIntermediateDirectories: true)
        let app = OddotStore(dataFolder: root.appendingPathComponent("desktop"))
        let memory = MemoryStore(folder: root.appendingPathComponent("memory"))
        let day = Calendar.current.startOfDay(for: Date()).addingTimeInterval(-86400)
        var h = DreamHistory()
        h.initialStart = day.addingTimeInterval(-70 * 86400)
        h.cursor = day.addingTimeInterval(86400)
        h.lastScan = Date()
        h.entries.append(DreamEntry(stage: .initial, start: day.addingTimeInterval(-604800), end: day))
        let subjects = ["讨论展览动线", "确认玻璃展柜的尺寸", "完成首轮打样", "和团队审阅海报"]
        let details = ["和设计同学走了一遍入口到中庭的路线。", "为玻璃展柜的两侧各留出一米通行空间。", "第一版导览册已交付，等待校样反馈。", "保留浅色底稿，明天检查英文版的可读性。"]
        for (i, name) in subjects.enumerated() {
            let moment = DreamMoment(
                at: day.addingTimeInterval(Double(9 + i * 3) * 3600 + 600), title: name, detail: details[i],
                refs: ["event\(i)"], sources: ["calendar"])
            h.entries.append(
                DreamEntry(
                    stage: .increment, start: day, end: moment.at.addingTimeInterval(1800), moments: [moment],
                    summary: details[i]))
        }
        h.entries.append(
            DreamEntry(
                stage: .daily, start: day, end: h.cursor!,
                summary: "今天定下了展厅入口的动线和展柜尺寸，首轮导览册也已经印出来了。明天主要核对英文版，并跟进校样反馈。"))
        for j in 7...21 {
            for i in 0..<(1 + (j * j + 3) % 14) {
                h.seen["event-\(j)-\(i)"] = DreamStamp(
                    at: day.addingTimeInterval(Double(j * 3600 + i)), signature: "sample",
                    source: ["calendar", "browser", "github", "feishu"][i % 4])
            }
        }
        h.messages.append(
            DreamMessage(
                at: day.addingTimeInterval(13 * 3600), kind: "question", title: "导览册的样稿收到了吗？",
                text: "如果已经收到，我可以把这件事标为完成。", refs: [], replay: false))
        try h.save(app.home)
        DreamRuntime.shared.load(app)
        let snapshot = DreamDaySummary(history: h, day: day)
        precondition(snapshot.historyDays == 70 && snapshot.moments.count == 4 && snapshot.sources.count == 4)
        precondition(snapshot.bins.reduce(0, +) == h.seen.count)
        for r in MemoryPreview.records(false) { precondition(memory.save(r)) }
        app.account = WorkAccount(signedIn: true)
        app.dreamDay = day
        let window = NSWindow(contentRect: .zero, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        var series = memory.records.filter { $0.category != .people && $0.category != .tasks }
        for i in series.indices { series[i].links = [] }
        let people = [
            "林一", "夏舟", "许言", "宁禾", "何夕", "左微", "方辰", "纪然", "岚岚", "沐青", "小桐", "唐星", "澄澄", "郑霁", "白露", "知南", "赵易",
            "乔木", "阿念", "景平", "许冰", "陈初", "梅子", "齐欢", "叶芮", "阿澄", "星语", "苏羽", "夏林", "江南", "高雅", "文若", "安宁",
        ]
        for (i, name) in people.enumerated() {
            var person = MemoryRecord(
                title: name, body: "示例", category: .people, source: "Dreaming-001 · P-F\(i)",
                interactions: max(0, Int(pow(Double(33 - i), 2.0)) - 40))
            if i < 8 { person.samplePortraitIndex = i }
            person.peopleGroup = i % 5 == 0 ? .family : .friends
            series.append(person)
        }
        let titles = ["确认摄影展进场时间", "核对活动手册页码", "检查展柜高度", "确认场馆照明", "完成第一轮打样", "寄出邀请函", "上传平面图"]
        for i in 0..<25 {
            var t = MemoryRecord(
                title: i < titles.count ? titles[i] : "展览材料 \(i)", body: "请和美术馆核对交付情况。", category: .tasks,
                updated: Date().addingTimeInterval(-Double(i)), state: i < 2 ? 1 : i < 4 ? 2 : 4)
            t.taskDomain = i % 3 == 0 ? "life" : "work"
            t.importance = i < 1 ? 2 : i < 4 ? 1 : 0
            series.append(t)
        }
        precondition(memory.commitConsolidation(series))
        let tasks = series.filter { $0.category == .tasks }
        let board = TaskSections(tasks, focused: false)
        precondition(
            board.length(2, expanded: false) == 2 && board.extra == 19 && board.length(2, expanded: true) == 21)
        let archive = TaskSections(tasks.filter { $0.state == 4 }, focused: false)
        precondition(archive.length(2, expanded: false) == 0 && archive.extra == 21)
        let onlyClosed = TaskSections(archive.lanes[2], focused: true)
        precondition(onlyClosed.length(2, expanded: false) == 10 && onlyClosed.extra == 11)
        let narrow = TaskSections(tasks.filter { $0.state != 2 }, focused: false)
        precondition(narrow.length(2, expanded: false) == 2)
        for (index, width) in [734, 930].enumerated() {
            let dark = index == 0
            app.english = dark
            let size = NSSize(width: width + 38, height: dark ? 593 : 680)
            window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            func render<V: View>(_ value: V, _ key: String) async throws {
                let host = NSHostingView(
                    rootView: value.padding(.horizontal, 19).padding(.vertical, 12).background(DeskBackground())
                        .environmentObject(app).environmentObject(memory).environment(
                            \.colorScheme, dark ? .dark : .light
                        ).environment(\.locale, app.locale))
                window.setContentSize(size)
                window.contentView = host
                host.frame = NSRect(origin: .zero, size: size)
                try await Task.sleep(for: .milliseconds(450))
                host.layoutSubtreeIfNeeded()
                precondition(host.bounds.size == size, key)
                let rep = NSBitmapImageRep(
                    bitmapDataPlanes: nil, pixelsWide: Int(size.width), pixelsHigh: Int(size.height),
                    bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                    bytesPerRow: 0, bitsPerPixel: 0)!
                window.effectiveAppearance.performAsCurrentDrawingAppearance {
                    host.cacheDisplay(in: host.bounds, to: rep)
                }
                try rep.representation(using: .png, properties: [:])!.write(
                    to: out.appendingPathComponent("\(key)-\(width).png"))
            }
            app.navigate(.page(.memory))
            try await render(MemoryView(), "overview")
            app.filterLibrary(.people)
            try await render(MemoryView(), "people")
            app.filterLibrary(.tasks)
            try await render(MemoryView(), "tasks")
            app.navigate(.page(.oddot))
            app.mode = .dream
            try await render(DreamDesk(), "dream")
            try await render(
                VStack(spacing: 0) {
                    TopBar().frame(height: 66)
                    DreamDesk()
                }, "header")
            app.firstDream = DreamSetup(stage: .authorized, days: 30, chosenAt: day)
            try app.beginDreamWrites(memory)
            app.firstRunning = true
            app.navigate(.page(.memory))
            try await render(
                HStack(spacing: 10) {
                    Rail().frame(width: 204)
                    VStack(spacing: 8) {
                        DreamReadOnlyBar()
                        MemoryView()
                    }
                }, "dream-browse")
            app.firstRunning = false
            app.endDreamWrites(memory)
            app.collapsed = true
            app.navigate(.page(.oddot))
            app.mode = .dream
            try await render(
                VStack(spacing: 0) {
                    TopBar().frame(height: 66)
                    DreamDesk()
                }, "dream-compact")
            app.collapsed = false
        }
        print(
            "PASS: 14 native layouts including read-only Dreaming and compact controls, 33 people, 25 tasks, collapsed and expanded lane bounds, header and local-day counting."
        )
    }
}
