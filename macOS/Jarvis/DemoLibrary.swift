import SwiftUI

/// One disposable library per presentation. The bundle is read-only. There is
/// no import into the current desk and no list of "sample IDs" to delete from it.
@MainActor final class DemoLibrary: Identifiable {
    let id = UUID()
    let root: URL
    let app: JarvisStore
    let memory: MemoryStore
    let preferences: UserDefaults

    private init(in temporaryDirectory: URL) throws {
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

    static func open(from source: URL, now: Date = Date(),
                     in temporaryDirectory: URL = FileManager.default.temporaryDirectory) async throws -> DemoLibrary {
        let sample = try DemoLibrary(in: temporaryDirectory)
        do {
            try await sample.load(source, now: now)
            return sample
        } catch {
            try? sample.clear()
            throw error
        }
    }

    func clear() throws {
        app.taskObserver = nil
        app.assistantLibrary = nil
        memory.onActivity = nil
        preferences.removePersistentDomain(forName: root.lastPathComponent)
        do { try FileManager.default.removeItem(at: root) }
        catch let error as CocoaError where error.code == .fileNoSuchFile { return }
    }

    private func load(_ source: URL, now: Date) async throws {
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

struct DemoLibrarySheet: View {
    @EnvironmentObject private var owner: JarvisStore
    @Environment(\.deskDismiss) private var dismiss
    @State private var sample: DemoLibrary?
    @State private var generation = UUID()
    @State private var failed = false
    @State private var cleanupFailed = false

    var body: some View {
        VStack(spacing: 14) {
            HStack(spacing: 12) {
                Label(owner.t("测试库", "Demo library"), deskIcon: "testtube.2")
                    .deskFont(.headline).foregroundStyle(MemoryPalette.project)
                Text(owner.t("虚构数据 · 仅限本机 · 退出后清除所有改动",
                             "Fictional data · Offline · Changes are discarded on exit"))
                    .deskFont(.callout).foregroundStyle(.secondary)
                Spacer()
                Button(owner.t("重置测试库", "Reset demo")) {
                    guard clear() else { return }
                    generation = UUID()
                }.disabled(sample == nil && !failed)
                Button(owner.t("清空并退出", "Clear and exit")) {
                    if clear() { dismiss() }
                }.keyboardShortcut(.cancelAction)
            }
            Divider()
            if let sample {
                DemoMemoryPage()
                    .environmentObject(sample.app).environmentObject(sample.memory)
                    .defaultAppStorage(sample.preferences)
                    .id(sample.id)
            } else if failed {
                ContentUnavailableView(owner.t("测试库载入失败", "Could not load demo library"),
                    deskIcon: "exclamationmark.triangle",
                    description: Text(owner.t("请检查可用磁盘空间后重试。", "Check available disk space and retry.")))
            } else {
                ProgressView(owner.t("正在本机创建测试库…", "Preparing a local demo library…"))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        // The owner can be smaller than the screen. Let the board shrink
        // inside it so reset and exit never sit outside the child window.
        .padding(20)
        .frame(minWidth: 0, idealWidth: 1130, maxWidth: 1130,
               minHeight: 0, idealHeight: 760, maxHeight: 760)
        .task(id: generation) {
            failed = false
            do {
                guard let source = Bundle.main.url(forResource: "DemoLibrary", withExtension: nil) else {
                    throw CocoaError(.fileReadNoSuchFile)
                }
                sample = try await DemoLibrary.open(from: source)
            } catch is CancellationError { return }
            catch { failed = true }
        }
        .onDisappear { _ = clear() }
        .alert(owner.t("测试库清理失败，请重试。", "Could not clear the demo. Try again."), isPresented: $cleanupFailed) {}
    }

    private func clear() -> Bool {
        do {
            try sample?.clear()
            sample = nil
            return true
        } catch {
            cleanupFailed = true
            return false
        }
    }
}
