import AppKit
import AVFoundation
import PDFKit
import SwiftUI
import UniformTypeIdentifiers

@main struct MaterialIntegrationChecks {
    @MainActor static func main() async throws {
        NSApplication.shared.setActivationPolicy(.accessory)
        let fm = FileManager.default
        let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        try checkSidebar(at: root)
        let app = JarvisStore(dataFolder: root)
        app.english = false
        app.name = "Taylor"
        app.account = WorkAccount(signedIn: true)
        app.navigate(.page(.memory))
        precondition(!app.showingMaterials)
        app.openMaterials()
        precondition(app.section == .memory && app.showingMaterials && app.materials.records.isEmpty)
        let formats = """
        pdf doc docx ppt pptx xls xlsx rtf pages numbers key odt ods
        jpeg jpg png gif webp avif tiff tif bmp heic heif ico
        mp4 mov m4v webm mpg mpeg m4a mp3 aiff wav caf aac flac
        txt eml md markdown json jsonl log swift csv tsv py rs js ts css sh xml yaml yml sql toml
        htm html svg mmd mermaid
        """.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        precondition(Set(formats) == TranscriptFile.previewExtensions)
        for ext in formats {
            precondition(UTType(filenameExtension: ext) != nil)
            precondition(TranscriptFile(path: "Test." + ext.uppercased(), location: "").previewable)
        }
        precondition(Set(formats.map { MaterialFileType(extension: $0) }) == Set(MaterialFileType.allCases))
        precondition(MaterialFileType(extension: "KEY") == .presentation)
        precondition(MaterialFileType(extension: "csv") == .spreadsheet)
        precondition(MaterialFileType(extension: "numbers") == .spreadsheet)
        precondition(MaterialFileType(extension: "svg") == .image)
        let marker = UUID().uuidString
        let file = root.appendingPathComponent("调研笔记.md")
        let other = root.appendingPathComponent("月度预算.csv")
        let skipped = root.appendingPathComponent("test.unsupported")
        try Data(marker.utf8).write(to: file)
        try Data("count,price\n2,45".utf8).write(to: other)
        let library = app.materials
        await library.upload([file, skipped, other], english: false)
        precondition(library.records.count == 2 && library.failures.count == 1)
        precondition(library.failures[0].contains(skipped.lastPathComponent))
        precondition(library.lastImport == Set(library.records.map(\.id)))
        await library.upload([file], english: false)
        precondition(library.notice.contains("跳过 1") && library.failures.isEmpty)
        try fm.removeItem(at: file)
        let reopened = JarvisStore(dataFolder: root).materials
        await reopened.reload(english: false)
        let copy = reopened.records.first { $0.name == file.lastPathComponent }!.fileURL
        let preview = TranscriptFile(path: copy.lastPathComponent, location: "")
        let page = try await DocumentWindow.load(file: preview, root: copy.deletingLastPathComponent(),
                                                 remote: nil, page: 0, previous: nil)
        precondition(page.text == marker)
        let files = fm.enumerator(at: root, includingPropertiesForKeys: nil)!.allObjects
        for case let url as URL in files where !url.hasDirectoryPath {
            if url.standardizedFileURL != copy.standardizedFileURL {
                let bytes = try Data(contentsOf: url)
                precondition(bytes.range(of: Data(marker.utf8)) == nil)
            }
        }
        try await checkPreviewSamples(root, library: reopened)
        let normal = SetupRequest(source: "feishu", operation: "feishu_oauth").wireRequest()
        precondition(normal.materialKind == nil)
        let cli = SetupRequest(source: "account-feishu-2", operation: "feishu_cli_connect",
                               account: "expected", purpose: "wiki", profile: "team", stamp: "current").wireRequest()
        precondition(cli.source == "feishu" && cli.account == "expected" && cli.secret.isEmpty)
        precondition(cli.purpose == "wiki" && cli.profile == "team" && cli.stamp == "current")
        for (kind, target, format, expected): (String, String, String?, String) in [
            ("document", "", nil, "documents"), ("meeting", "", nil, "meetings"),
            ("document", "https://a.feishu.cn/docx/abc", nil, "document"),
            ("document", "https://a.feishu.cn/docx/abc", "docx", "export"),
            ("document", "https://a.feishu.cn/wiki/abc", nil, "wiki"),
            ("document", "https://a.feishu.cn/wiki/abc", "docx", "wikiExport"),
            ("meeting", "123", nil, "meeting"), ("meeting", "123", "pdf", "meetingExport"),
            ("meeting", "123", "md", "summaryExport")
        ] {
            precondition(FeishuMaterialSession.purpose(kind: kind, target: target, exportFormat: format) == expected)
        }
        let setup = ConnectorInfo.catalog.first { $0.id == "feishu" }!
        precondition(ConnectorSetup(item: setup).choices)
        precondition(!ConnectorSetup(item: setup, materialKind: "document", materialsAuthorized: {}).choices)
        for authorized in [false, true] {
            let session = FeishuMaterialSession(kind: "meeting")
            library.pending = (setup, session)
            app.navigate(.page(.connectors))
            if authorized { library.resume = session }
            library.finishAuthorization(in: app)
            precondition(app.showingMaterials && library.pending == nil)
            precondition(authorized ? library.resume === session : library.resume == nil)
            library.resume = nil
        }
        app.navigate(.page(.memory))
        library.finishAuthorization(in: app)
        precondition(!app.showingMaterials)
        app.openMaterials()
        print("Checked \(formats.count) formats, partial upload, skip, offline preview, isolation and Feishu return routes.")
        library.filter = MaterialFilter(source: .local, type: .markdown)
        try await library.save(FeishuMaterialPayload(data: Data("# 评审\n讨论了第一版的范围。".utf8),
            title: "产品评审纪要", format: "md", account: "fixture", kind: "meeting",
            sourceID: "123", revision: "1"), english: false)
        let total = library.records.count
        app.filterLibrary(.knowledge)
        app.openMaterials()
        precondition(library.filter == MaterialFilter(source: .local, type: .markdown))
        precondition(total == reopened.records.count + 1 && app.showingMaterials)
        let local = library.records.filter(library.filter.matches)
        precondition(local.map(\.name) == [file.lastPathComponent])
        precondition(library.lastImport.isDisjoint(with: local.map(\.id)))
        let doc = MaterialRecord(id: UUID(), name: "报告.docx", kind: "document", updatedAt: Date(),
                                 size: 1, fileURL: root.appendingPathComponent("报告.docx"))
        let records = library.records + [doc]
        library.filter.source = .feishu
        precondition(records.filter(library.filter.matches).map(\.kind) == ["meeting"])
        library.filter.type = .spreadsheet
        precondition(records.filter(library.filter.matches).isEmpty)
        library.filter.type = nil
        precondition(records.filter(library.filter.matches).map(\.kind) == ["meeting", "document"])
        library.filter = MaterialFilter()
        precondition(records.filter(library.filter.matches) == records)
        library.filter.query = "  调研笔记.MD  "
        let listed = records.filter(library.filter.matches)
        let request = MaterialApproval(listed, history: DreamHistory(), app: app)
        precondition(request.files.map(\.name) == [file.lastPathComponent])
        library.filter.source = .feishu
        precondition(records.filter(library.filter.matches).isEmpty)
        library.filter = MaterialFilter()
        precondition(records.filter(library.filter.matches) == records)
        print("Checked local name search with source filters and the exact approval list.")
        print("Checked source tabs, file type combinations, hidden uploads, empty results and reset.")
        try await checkDemoLibrary(root)
        if CommandLine.arguments.count > 2 {
            let catalog = MemoryStore(folder: root)
            let suite = "jarvis.materials.test." + UUID().uuidString
            let prefs = UserDefaults(suiteName: suite)!
            defer { prefs.removePersistentDomain(forName: suite) }
            let path = URL(fileURLWithPath: CommandLine.arguments[2])
            func render(_ name: String, grid: Bool, width: CGFloat = 1160) async throws {
                prefs.set(grid, forKey: "jarvis.materials.grid")
                let view = NSHostingView(rootView: RootDesk().environmentObject(app).environmentObject(catalog)
                    .defaultAppStorage(prefs))
                let rect = NSRect(x: 0, y: 0, width: width, height: width == 1020 ? 670 : 748)
                let win = NSWindow(contentRect: rect, styleMask: [.borderless], backing: .buffered, defer: false)
                win.appearance = NSAppearance(named: .aqua)
                view.frame = rect
                win.contentView = view
                if name == "overview" {
                    app.openMaterials()
                    try await Task.sleep(for: .milliseconds(350))
                    app.filterLibrary(nil)
                }
                try await Task.sleep(for: .seconds(1))
                view.layoutSubtreeIfNeeded()
                let rep = view.bitmapImageRepForCachingDisplay(in: rect)!
                win.effectiveAppearance.performAsCurrentDrawingAppearance { view.cacheDisplay(in: rect, to: rep) }
                let output = name.isEmpty ? path : path.deletingPathExtension().appendingPathExtension(name + ".png")
                try rep.representation(using: .png, properties: [:])!.write(to: output)
            }
            try await render("", grid: false)
            try await render("grid", grid: true)
            library.filter = MaterialFilter(source: .local, type: .spreadsheet)
            try await render("filtered", grid: false, width: 1020)
            library.filter.source = .feishu
            try await render("empty", grid: true, width: 1020)
            prefs.set(359.0, forKey: "jarvis.sidebar.width")
            library.filter = MaterialFilter()
            try await render("narrow", grid: false, width: 1020)
            library.notice = ""
            app.english = true
            try await render("english", grid: true, width: 1020)
            app.navigate(.page(.memory))
            try await render("overview", grid: false, width: 1020)
        }
    }

    @MainActor static func checkDemoLibrary(_ root: URL) async throws {
        let source = URL(fileURLWithPath: "Resources/DemoLibrary", isDirectory: true)
        let fm = FileManager.default
        let control = root.appendingPathComponent("control/memory")
        let controlStore = MemoryStore(folder: control)
        precondition(controlStore.add(title: "Control", body: "Keep this library intact"))
        let untouched = controlStore.records
        let other = JarvisStore(dataFolder: root.appendingPathComponent("control/desktop"))
        other.navigate(.todos)
        let demo = DemoSession(source: source, directory: root)
        let updater = AppUpdater()
        updater.start(app: other, demo: demo)
        precondition(demo.desk(other) === other && updater.waitingReason(other) == nil)
        other.showSettings = true
        demo.enter(from: other)
        guard case .loading(let cancelled) = demo.state else { preconditionFailure("Demo did not start") }
        let firstLoad = demo.loading
        precondition(!other.showSettings && demo.desk(other) == nil)
        precondition(updater.waitingReason(other) != nil, "Update must wait while demo loads")
        demo.exit()
        precondition(updater.waitingReason(other) == nil)
        other.draft = "Keep my draft"
        demo.enter(from: other)
        await firstLoad?.value
        precondition(!fm.fileExists(atPath: cancelled.root.path))
        await demo.loading?.value
        guard case .active(let sample) = demo.state else { preconditionFailure("Demo not active") }
        precondition(other.draft == "Keep my draft")
        other.draft = ""
        precondition(updater.waitingReason(other) != nil, "Update must wait on the demo desktop")
        other.draft = "Keep my draft"
        let app = sample.app
        let memory = sample.memory
        let original = memory.records
        precondition(app.isDemo && app.memoryRuntime !== DreamRuntime.shared && app.account?.signedIn == false)
        precondition(app.memoryPreferences === sample.preferences)
        precondition(Set(original.map(\.category)) == Set(MemoryCategory.allCases))
        // Earlier demo journals are now personal knowledge. Their linked IDs,
        // text and scope must survive the same decoder as the regular library.
        let archive = try JSONSerialization.jsonObject(with: Data(contentsOf: source.appendingPathComponent("records.json"))) as! [[String: Any]]
        let personal = archive.filter { $0["category"] as? String == "life" }
        precondition(!personal.isEmpty && original.count == archive.count)
        for entry in personal {
            let migrated = original.first { $0.id == UUID(uuidString: entry["id"] as! String) }
            precondition(migrated?.category == .knowledge && migrated?.memoryDomain == "life")
            precondition(migrated?.body.hasPrefix(entry["body"] as! String) == true)
        }
        precondition(Set(original.compactMap(\.investmentStage)) == Set(InvestmentStage.allCases))
        precondition(original.allSatisfy { $0.category.states.indices.contains($0.state) })
        let copies = app.materials.records
        let formats = Set(copies.map { $0.fileURL.pathExtension.lowercased() })
        precondition(formats.isSuperset(of: ["md", "txt", "csv", "eml", "html", "docx", "xlsx", "pdf"]))
        let skipped = try await MaterialDream.noText(in: copies, store: app.materials.store)
        precondition(!skipped.isEmpty && skipped.allSatisfy { ["txt", "pdf"].contains($0.fileURL.pathExtension) })
        let csv = copies.first { $0.fileURL.pathExtension == "csv" }!
        let mixed = try await app.materials.prepareApproval([csv] + skipped, app: app)
        precondition(mixed == nil && app.materials.notice.contains("1") && app.materials.noText == Set(skipped))
        let normal = try await other.materials.store.upload(csv.fileURL).record
        let blank = try await other.materials.store.upload(skipped.first { $0.fileURL.pathExtension == "txt" }!.fileURL).record
        let consent = try await other.materials.prepareApproval([blank, normal], app: other)
        guard let consent else { preconditionFailure("Missing mixed selection approval") }
        precondition(consent.files == [normal] && consent.skipped == [blank])
        precondition(MaterialLibrary.Operation.analyzing.failureTitle(false) == "提炼失败")
        precondition(MaterialLibrary.Operation.importing.failureTitle(true) == "Import failed")

        // The new panels size themselves to the owner, not to the full screen.
        func checkFit(_ content: some View, _ size: CGSize) {
            let host = NSHostingController(rootView: content.environmentObject(other))
            precondition(host.sizeThatFits(in: size) == size)
        }
        let compact = CGSize(width: 480, height: 340)
        checkFit(MaterialApprovalSheet(request: consent) {}, compact)
        checkFit(MaterialRemovalSheet(record: normal) {}, compact)

        precondition(demo.desk(other) === app && app.section == .memory)
        precondition(QuickSearchQuery().rows(in: app, memories: original).map(\.id)
            == [.link(.page(.memory)), .materials, .link(.todos)])
        let view = NSHostingView(rootView: DesktopWorkspace(demo: demo)
            .environmentObject(other).environmentObject(controlStore))
        let rect = NSRect(x: 0, y: 0, width: 1020, height: 670)
        let window = NSWindow(contentRect: rect, styleMask: [.borderless], backing: .buffered, defer: false)
        view.frame = rect
        window.contentView = view
        for link in [SidebarLink.page(.jarvis), .page(.connectors), .todos, .page(.memory)] {
            app.navigate(link)
            view.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(30))
            precondition(app.sidebarSelection == link && demo.desk(other) === app)
        }
        demo.desk(other)?.tasks("Demo-only task")
        precondition(other.editTodo == nil && app.persist(app.editTodo!))
        app.editTodo = nil
        app.syncTasks()
        let reopened = JarvisStore(dataFolder: app.home)
        precondition(reopened.desk.todos.contains { $0.text == "Demo-only task" })
        precondition(memory.records.contains { $0.title == "Demo-only task" })
        app.toggleShortcut(.topic(.projects))
        precondition(!other.sidebar.visible.contains(.topic(.projects)))
        for category in [nil] + MemoryCategory.allCases.map(Optional.some) {
            app.filterLibrary(category)
            view.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(20))
        }
        app.openMaterials()
        view.layoutSubtreeIfNeeded()
        let pair = app.desk.taskPairs!.first!
        let task = memory.records.first { $0.id == pair.task }!
        memory.chooseTopicState(4, for: task)
        app.syncTasks()
        precondition(app.desk.todos.first(where: { $0.id == pair.todo })?.finished != nil)
        let note = memory.records.first { $0.category == .knowledge }!
        precondition(memory.archive(note, app: app))
        try memory.restoreArchived(memory.allRecords.first { $0.id == note.id }!, app: app)
        precondition(memory.records.contains { $0.id == note.id })
        let project = original.first { $0.category == .projects && !$0.evidenceIDs.isEmpty }!
        let ref = project.evidenceIDs[0]
        let material = copies.first { MaterialDream.reference($0) == ref }!
        let evidence = try await TimelineEvent.evidence(ref, history: app.memoryRuntime.history, app: app)
        precondition(evidence.text.contains(project.evidenceQuotes!.first!.quote))
        let retired = ChatLog(entries: [Entry(user: true, text: "Source")], materialRefs: [ref])
        let kept = ChatLog(entries: [Entry(user: true, text: "Other")])
        app.desk.chats += [retired, kept]
        app.openChat(retired.id)
        app.draft = "Retire with source"
        let receiver = app.chatInput.attachments
        app.openChat(kept.id)
        app.draft = "Keep this draft"
        precondition(app.inputDrafts[retired.id]?.attachments === receiver)
        _ = try await app.memoryRuntime.revoke(material, app: app, library: memory)
        precondition(app.inputDrafts[retired.id] == nil && receiver.discarded)
        precondition(app.chatID == kept.id && app.draft == "Keep this draft")
        precondition(!memory.allRecords.contains { $0.id == project.id } && app.materials.records.count == copies.count - 1)
        demo.reset()
        precondition(demo.desk(other) == nil && !fm.fileExists(atPath: sample.root.path))
        await demo.loading?.value
        guard case .active(let reset) = demo.state else { preconditionFailure("Demo reset failed") }
        precondition(demo.desk(other) === reset.app && reset.app.sidebar == SidebarLayout())
        precondition(!reset.app.desk.todos.contains { $0.text == "Demo-only task" })
        precondition(reset.root != sample.root && reset.memory.records.map(\.id) == original.map(\.id))
        precondition(reset.app.materials.records.count == copies.count && reset.memory.pendingChanges.isEmpty)
        precondition(reset.memory.records.first { $0.id == task.id }?.state == task.state)
        demo.exit()
        view.layoutSubtreeIfNeeded()
        precondition(demo.desk(other) === other && other.draft == "Keep my draft" && other.sidebarSelection == .todos)
        other.draft = ""
        precondition(updater.waitingReason(other) == nil)
        let failed = DemoSession(source: root.appendingPathComponent("no-bundle"), directory: root)
        let recoveryUpdater = AppUpdater()
        recoveryUpdater.start(app: other, demo: failed)
        failed.enter(from: other)
        await failed.loading?.value
        guard case .loadFailed = failed.state else { preconditionFailure("Bad bundle accepted") }
        precondition(failed.desk(other) == nil && recoveryUpdater.waitingReason(other) != nil)
        failed.exit()
        precondition(failed.desk(other) === other && recoveryUpdater.waitingReason(other) == nil)
        let leftovers = try fm.contentsOfDirectory(atPath: root.path).filter { $0.hasPrefix("Jarvis-Demo-") }
        precondition(leftovers.isEmpty && JarvisStore(dataFolder: other.home).desk.todos.isEmpty)
        precondition(!fm.fileExists(atPath: reset.root.path) && MemoryStore(folder: control).records == untouched)
        let retained = try await other.materials.store.verify([normal, blank])
        precondition(retained && other.desk.todos.isEmpty && !other.isDemo)
        print("PASS demo: \(original.count) records, \(copies.count) materials, \(skipped.count) blank, desktop switch, search, local task sync, archive, citations, revocation, reset, cancellation, bad bundle and cleanup")
    }

    @MainActor static func checkPreviewSamples(_ root: URL, library: MaterialLibrary) async throws {
        let png = root.appendingPathComponent("sample.png")
        let pdf = root.appendingPathComponent("sample.pdf")
        let html = root.appendingPathComponent("sample.html")
        let rtf = root.appendingPathComponent("sample.rtf")
        let mail = root.appendingPathComponent("sample.eml")
        try Data("Subject: Ignore\nContent-Transfer-Encoding: base64\n\nT2ZmbGluZQ==".utf8).write(to: mail)
        let wav = root.appendingPathComponent("sample.wav")
        try FileManager.default.copyItem(at: URL(fileURLWithPath: "Resources/GuideImages/feishu/authorize.png"), to: png)
        let document = PDFDocument()
        document.insert(PDFPage(image: NSImage(contentsOf: png)!)!, at: 0)
        precondition(document.write(to: pdf))
        try Data("<p>Offline</p>".utf8).write(to: html)
        try Data(#"{\rtf1\ansi Offline}"#.utf8).write(to: rtf)
        do {
            let format = AVAudioFormat(standardFormatWithSampleRate: 16000, channels: 1)!
            let audio = try AVAudioFile(forWriting: wav, settings: format.settings)
            let silence = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 8000)!
            silence.frameLength = silence.frameCapacity
            silence.floatChannelData![0].update(repeating: 0, count: 8000)
            try audio.write(from: silence)
        }
        let fixtures = [png, pdf, html, rtf, wav, mail]
        await library.upload(fixtures, english: true)
        precondition(library.failures.isEmpty)
        for url in fixtures { try FileManager.default.removeItem(at: url) }
        for url in fixtures {
            let copy = library.records.first { $0.name == url.lastPathComponent }!.fileURL
            let file = TranscriptFile(path: copy.lastPathComponent, location: "")
            let dir = copy.deletingLastPathComponent()
            let readable = file.regular(in: dir)!
            switch file.ext {
            case "png": precondition(ChatThumbnail.image(readable) != nil)
            case "pdf": precondition(PDFDocument(url: readable)?.pageCount == 1)
            case "rtf":
                let text = try NSAttributedString(url: readable, options: [.documentType: NSAttributedString.DocumentType.rtf],
                                                  documentAttributes: nil)
                precondition(file.office && text.string == "Offline")
            case "eml":
                let page = try await DocumentWindow.load(file: file, root: dir, remote: nil, page: 0, previous: nil)
                precondition(page.text == "Offline" && page.count == 1)
            case "html":
                let page = try await DocumentWindow.load(file: file, root: dir, remote: nil, page: 0, previous: nil)
                precondition(page.text == "<p>Offline</p>")
            case "wav":
                let safe = await MediaIntegrity.mayOpen(readable)
                let playable = try await ChatThumbnail.asset(readable).load(.isPlayable)
                precondition(safe && playable)
            default: preconditionFailure()
            }
        }
        print("Read offline PNG, PDF, RTF, HTML, EML and playable WAV copies after removing originals.")
    }
}
