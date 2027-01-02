import SwiftUI

/// One disposable library per session. The bundle is read-only. There is
/// no import into the current desk and no list of "sample IDs" to delete from it.
@MainActor final class DemoLibrary: Identifiable {
    let id = UUID()
    let root: URL
    let app: JarvisStore
    let memory: MemoryStore
    let preferences: UserDefaults

    fileprivate init(in temporaryDirectory: URL) throws {
        let fm = FileManager.default
        let folder = temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("Jarvis-Demo-" + id.uuidString, isDirectory: true)
        guard let defaults = UserDefaults(suiteName: folder.lastPathComponent) else {
            throw DreamTransaction.Failure.storage
        }
        try fm.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        root = folder
        preferences = defaults
        app = JarvisStore(dataFolder: folder.appendingPathComponent("desktop"), sidebarDefaults: preferences)
        memory = MemoryStore(folder: folder.appendingPathComponent("memory"))
        app.demoRuntime = DreamRuntime(engine: DreamingEngine(book: BriefingStore(), sources: { [] }, sourceRoot: folder))
        app.navigate(.page(.memory))
    }

    func clear() throws {
        app.taskObserver = nil
        app.assistantLibrary = nil
        memory.onActivity = nil
        preferences.removePersistentDomain(forName: root.lastPathComponent)
        do { try FileManager.default.removeItem(at: root) }
        catch let error as CocoaError where error.code == .fileNoSuchFile { return }
    }

    fileprivate func load(_ source: URL, now: Date) async throws {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            now.addingTimeInterval(try decoder.singleValueContainer().decode(Double.self))
        }
        var rows = try decoder.decode([MemoryRecord].self, from: Data(contentsOf: source.appendingPathComponent("records.json")))
        let ids = Set(rows.map(\.id))
        guard !rows.isEmpty, ids.count == rows.count, rows.allSatisfy({ Set($0.links).isSubset(of: ids) }) else {
            throw CocoaError(.fileReadCorruptFile)
        }

        let files = try FileManager.default.contentsOfDirectory(at: source.appendingPathComponent("Materials"),
            includingPropertiesForKeys: [.isRegularFileKey], options: .skipsHiddenFiles)
        let store = app.materials.store
        for url in files.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            try Task.checkCancellation()
            guard TranscriptFile.previewExtensions.contains(url.pathExtension.lowercased()),
                  try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
                throw MaterialStore.Failure.invalidSource
            }
            _ = try await store.upload(url)
        }
        await app.materials.reload(english: app.english)
        guard !files.isEmpty, app.materials.records.count == files.count else { throw MaterialStore.Failure.storage }

        // Resolve bundled quotations against the *new* local version identifiers.
        // Only verified, cited copies are marked read. Other materials remain pending.
        let indexed = try await store.dreamFiles()
        var history = DreamHistory()
        history.manualOnly = true
        for i in rows.indices {
            guard var quotes = rows[i].evidenceQuotes, !quotes.isEmpty else { continue }
            for j in quotes.indices {
                try Task.checkCancellation()
                guard let file = indexed.first(where: { $0.record.name == quotes[j].title }),
                      let evidence = await MaterialDream.evidence(file, store: store),
                      !quotes[j].quote.isEmpty, evidence.text.contains(quotes[j].quote) else {
                    throw CocoaError(.fileReadCorruptFile)
                }
                quotes[j].ref = evidence.ref
                history.seen[evidence.ref] = history.stamp(for: evidence)
            }
            rows[i].evidenceQuotes = quotes
            rows[i].evidenceTrail = quotes.compactMap(\.ref)
        }
        try Task.checkCancellation()
        try history.save(app.home)
        guard memory.commitConsolidation(rows) else { throw DreamTransaction.Failure.storage }
        // This new desk has no legacy task mirrors. Avoid scheduling a migration
        // transaction over the first material read when the observer binds.
        app.desk.taskPrivacyRepair = 1
        try DreamTransaction.syncTasks(app: app, library: memory, at: now)
        app.assistantLibrary = memory
        app.bindTaskSync(memory)
        app.memoryRuntime.load(app)
    }
}

/// The login session and background services stay bound to the personal
/// library. Only a fully loaded desk may accept window and menu commands.
@MainActor final class DemoSession: ObservableObject {
    enum State {
        case personal, loading(DemoLibrary), active(DemoLibrary), loadFailed, cleanupFailed(DemoLibrary)
    }

    @Published private(set) var state = State.personal
    private(set) var loading: Task<Void, Never>?
    private let source: URL?
    private let directory: URL

    init(source: URL? = Bundle.main.url(forResource: "DemoLibrary", withExtension: nil),
         directory: URL = FileManager.default.temporaryDirectory) {
        self.source = source
        self.directory = directory
    }

    func desk(_ personal: JarvisStore) -> JarvisStore? {
        switch state {
        case .personal: personal
        case .active(let sample): sample.app
        default: nil
        }
    }

    func enter(from owner: JarvisStore) {
        guard case .personal = state else { return }
        owner.showSettings = false
        owner.voice.stop(app: owner)
        ChatPreviewWindows.shared.closeAll()
        prepare()
    }

    func reset() {
        guard case .active = state, clear() else { return }
        prepare()
    }

    func exit() {
        guard clear() else { return }
        state = .personal
    }

    func retry() {
        guard case .loadFailed = state else { return }
        prepare()
    }

    private func prepare() {
        guard let source, let sample = try? DemoLibrary(in: directory) else {
            state = .loadFailed
            return
        }
        state = .loading(sample)
        loading = Task {
            do {
                try await sample.load(source, now: Date())
                try Task.checkCancellation()
                state = .active(sample)
            } catch {
                // A cancelled loader owns only its original temporary directory.
                guard !Task.isCancelled else {
                    try? sample.clear()
                    return
                }
                if clear() { state = .loadFailed }
            }
            loading = nil
        }
    }

    private func clear() -> Bool {
        switch state {
        case .personal, .loadFailed: return true
        case .loading(let sample), .active(let sample), .cleanupFailed(let sample):
            loading?.cancel()
            loading = nil
            ChatPreviewWindows.shared.closeAll()
            do {
                try sample.clear()
                return true
            } catch {
                state = .cleanupFailed(sample)
                return false
            }
        }
    }
}

extension EnvironmentValues {
    @Entry var demoSession: DemoSession? = nil
}

struct DemoToggle: View {
    @EnvironmentObject private var app: JarvisStore
    @Environment(\.demoSession) private var demo

    var body: some View {
        if let demo {
            Toggle(isOn: Binding(get: { app.isDemo }, set: { enabled in
                if enabled { demo.enter(from: app) } else { demo.exit() }
            })) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(app.t("演示版", "Demo mode")).deskFont(.headline)
                    Text(app.t("在独立的临时库中体验记忆、资料和待办。退出时清除演示改动。",
                               "Explore memories, materials and to-dos in a separate library. Changes are discarded on exit."))
                        .deskFont(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .toggleStyle(.switch)
            .accessibilityIdentifier("preferences.demo")
        }
    }
}

struct DesktopWorkspace: View {
    @ObservedObject var demo: DemoSession
    @EnvironmentObject private var owner: JarvisStore

    var body: some View {
        ZStack {
            switch demo.state {
            case .personal:
                RootDesk()
            case .active(let sample):
                VStack(spacing: 0) {
                    RootDesk()
                    Divider()
                    HStack(spacing: 12) {
                        Label(owner.t("演示版", "Demo mode"), deskIcon: "testtube.2")
                            .deskFont(.headline).foregroundStyle(MemoryPalette.project)
                        Text(owner.t("虚构数据 · 仅限本机 · 退出后清除所有改动",
                                     "Fictional data · Offline · Changes are discarded on exit"))
                            .deskFont(.callout).foregroundStyle(.secondary)
                        Spacer()
                        Button(owner.t("重置测试库", "Reset demo")) { demo.reset() }
                        Button(owner.t("清空并退出", "Clear and exit")) { demo.exit() }
                    }
                    .padding(.horizontal, 20).padding(.vertical, 8)
                }
                .environmentObject(sample.app).environmentObject(sample.memory)
                .environment(\.financeAccount, nil)
                .defaultAppStorage(sample.preferences)
                .id(sample.id)
            case .loading, .loadFailed, .cleanupFailed:
                VStack(spacing: 16) {
                    switch demo.state {
                    case .loading:
                        ProgressView(owner.t("正在本机创建测试库…", "Preparing a local demo library…"))
                    case .loadFailed:
                        Text(owner.t("测试库载入失败，请检查可用磁盘空间。", "Could not load the demo. Check available disk space."))
                        Button(owner.t("重试", "Retry")) { demo.retry() }
                    default:
                        Text(owner.t("测试库清理失败，请重试。", "Could not clear the demo. Try again."))
                    }
                    Button(owner.t("清空并退出", "Clear and exit")) { demo.exit() }
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .environment(\.demoSession, demo)
        .onDisappear { demo.exit() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in demo.exit() }
    }
}
