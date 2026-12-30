import AppKit
import SwiftUI

/// A local helper can request a model turn only within a confirmed study.
/// No prompts, responses, temporary corpora or credentials in command lines.
struct ReadingHost: Sendable {
    struct Project: Decodable, Identifiable {
        let id, name: String
        let members: [UUID]
        let repairs: Int
    }
    struct Catalog: Decodable { let projects: [Project]; let failed: Int }
    struct Created: Decodable { let id: String }
    struct Source: Identifiable, Codable {
        let id, size, covered: Int
        let origin, revision, title: String
        let gaps: [Int]
        let repair: Bool
    }
    struct Note: Decodable, Identifiable {
        let id, title, text: String
        let spans: [[Int]]
    }
    struct Book: Decodable {
        let name: String
        let sources: [Source]
        let notes: [Note]
        let epoch, runs, calls, charged: Int
    }
    struct Excerpts: Decodable {
        struct Item: Decodable {
            let title, text, location: String
            let source, start, end: Int
        }
        let items: [Item]
    }
    struct Request: Encodable {
        let command: String
        var project: String?
        var epoch: Int?
        var name: String?
        var selection: [String: String]?
        var term: String?
        var span: [Int]?
        var confirmed: [Source]?
    }
    struct Progress: Sendable {
        let calls, charged: Int
        let role: String
    }
    private struct Turn: Decodable {
        let seq: Int
        let role, prompt, fingerprint: String
    }
    private struct Reply: Encodable { let seq: Int; let text: String }
    private struct Envelope<Result: Decodable>: Decodable { let result: Result }
    private final class InputBudget: @unchecked Sendable {
        private let lock = NSLock()
        private var remaining = 355_000

        func debit(_ input: String) throws {
            lock.lock()
            defer { lock.unlock() }
            // WorkBridge appends one newline for the CLI.
            remaining -= input.unicodeScalars.count - 1
            guard remaining >= 0 else { throw WorkIssue.tooLarge }
        }
    }

    let root: URL
    var runtime: URL = ConnectorRuntime.resources

    func run<Result: Decodable & Sendable>(_ request: Request,
        progress: (@MainActor @Sendable (Progress) -> Void)? = nil
    ) async throws -> Result {
        let worker = Process()
        let job = Task.detached(priority: .userInitiated) { [worker] () throws -> Result in
            try Task.checkCancellation()
            let output = Pipe(), input = Pipe()
            let writer = input.fileHandleForWriting
            _ = fcntl(writer.fileDescriptor, F_SETNOSIGPIPE, 1)
            let binary = runtime.appendingPathComponent("python/bin/python3.12")
            guard FileManager.default.isExecutableFile(atPath: binary.path) else { throw WorkIssue.notInstalled }
            worker.executableURL = binary
            worker.arguments = ["-I", "-S", "-B", runtime.appendingPathComponent("run.py").path,
                                "dreaming", "--root", root.path]
            worker.environment = ["LC_ALL": "en_US.UTF-8", "PATH": "/usr/bin:/bin",
                                  "HOME": FileManager.default.homeDirectoryForCurrentUser.path,
                                  "CFFIXED_USER_HOME": FileManager.default.homeDirectoryForCurrentUser.path,
                                  "TMPDIR": NSTemporaryDirectory()]
            worker.standardOutput = output
            worker.standardInput = input
            worker.standardError = FileHandle.nullDevice
            // A turn can resume on another executor after WorkBridge awaits.
            // Process.waitUntilExit spins the launching thread's RunLoop and
            // can hang there after the child has already exited.
            let (statuses, ended) = AsyncStream<Int32>.makeStream()
            worker.terminationHandler = { process in
                ended.yield(process.terminationStatus)
                ended.finish()
            }
            try worker.run()
            defer {
                try? writer.close()
                if worker.isRunning { worker.terminate() }
            }
            let timeout = request.command == "study" ? 1200 : 120
            DispatchQueue.global().asyncAfter(deadline: .now() + .seconds(timeout)) { [weak worker] in
                if let worker, worker.isRunning { worker.terminate() }
            }
            try Task.checkCancellation()
            try writer.write(contentsOf: JSONEncoder().encode(request) + Data([10]))
            let budget = InputBudget()
            var buffer = Data(), count = 0, charged = 0
            var result: Result?
            while true {
                let chunk = output.fileHandleForReading.availableData
                try Task.checkCancellation()
                if chunk.isEmpty { break }
                buffer.append(chunk)
                guard buffer.count <= 64 * 1024 * 1024 else { throw WorkIssue.tooLarge }
                while let end = buffer.firstIndex(of: 10) {
                    let line = Data(buffer[..<end])
                    buffer.removeSubrange(...end)
                    guard result == nil else { throw WorkIssue.failed }
                    if let turn = try? JSONDecoder().decode(Turn.self, from: line) {
                        count += 1
                        charged += turn.prompt.unicodeScalars.count
                        guard request.command == "study", request.confirmed?.isEmpty == false,
                              count == turn.seq, count <= 48, charged <= 355_000,
                              ["plan", "write", "follow", "reconcile"].contains(turn.role)
                        else { throw WorkIssue.failed }
                        let lease: @Sendable () throws -> FileHandle = {
                            try MaterialStore.lease(root, fingerprint: turn.fingerprint)
                        }
                        try lease().close()
                        await progress?(Progress(calls: count, charged: charged, role: turn.role))
                        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: false,
                                                                attributes: [.posixPermissions: 0o700])
                        defer { try? FileManager.default.removeItem(at: scratch) }
                        let answer = try await withThrowingTaskGroup(of: String.self) { group in
                            defer { group.cancelAll() }
                            group.addTask {
                                try await WorkBridge.execute(
                                    prompt: turn.prompt, agent: .codex, at: scratch, access: .restricted, assistant: true,
                                    readingEffort: turn.role == "reconcile" ? "high" : "medium",
                                    inputLease: WorkInputLease { input in
                                        try budget.debit(input)
                                        return try lease()
                                    })
                            }
                            group.addTask {
                                while worker.isRunning {
                                    try await Task.sleep(for: .milliseconds(300))
                                    try lease().close()
                                }
                                throw WorkIssue.failed
                            }
                            guard let text = try await group.next() else { throw WorkIssue.failed }
                            return text
                        }
                        try Task.checkCancellation()
                        try lease().close()
                        try writer.write(contentsOf: JSONEncoder().encode(Reply(seq: count, text: answer)) + Data([10]))
                    } else {
                        result = try JSONDecoder().decode(Envelope<Result>.self, from: line).result
                    }
                }
            }
            var status = statuses.makeAsyncIterator()
            let exitCode = await status.next()
            try Task.checkCancellation()
            guard exitCode == 0, let result, buffer.isEmpty else { throw WorkIssue.failed }
            return result
        }
        return try await withTaskCancellationHandler {
            try await job.value
        } onCancel: {
            job.cancel()
            if worker.isRunning { worker.terminate() }
        }
    }
}

struct ResearchLibrary: View {
    @EnvironmentObject private var app: JarvisStore
    @ObservedObject var library: MaterialLibrary
    @Environment(\.dismiss) private var dismiss
    @State private var selected = ""
    @State private var name = ""
    @State private var choices = Set<UUID>()
    @State private var book: ReadingHost.Book?
    @State private var term = ""
    @State private var excerpts: ReadingHost.Excerpts?
    @State private var confirming = false
    @State private var message = ""
    @State private var progress: ReadingHost.Progress?
    @State private var job: Task<Void, Never>?
    @State private var fileQuery = ""
    @State private var expanded = true
    @State private var browsing = true
    @State private var narrow = false
    private var host: ReadingHost { library.reader }
    private var en: Bool { app.english }
    private var query: String { term.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var searchable: Bool { (2...512).contains(query.unicodeScalars.count) }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if !message.isEmpty {
                Text(message).font(.callout).foregroundStyle(MemoryStyle.amber)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(12)
                    .background(MemoryStyle.amber.opacity(0.09))
            }
            HStack(alignment: .top, spacing: 0) {
                if !narrow || browsing {
                    sidebar.padding(16)
                        .frame(maxWidth: narrow ? .infinity : 282, maxHeight: .infinity, alignment: .topLeading)
                        .background(MemoryStyle.soft)
                }
                if !narrow { Divider() }
                if !narrow || !browsing {
                    VStack(alignment: .leading, spacing: 14) {
                        if let book {
                            content(book)
                        } else if job == nil {
                            ContentUnavailableView(app.t("选择或新建精读项目", "Choose or create a project"),
                                systemImage: "books.vertical", description: Text(app.t(
                                    "从资料库加入本机副本。每个项目独立保存笔记和原文依据，确认精读后才会发送。",
                                    "Add local materials. Each project keeps its own notes and sources. Sending requires confirmation.")))
                        }
                    }
                    .padding(20)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                }
            }
            .disabled(job != nil)
        }
        .background(MemoryStyle.paper)
        .onGeometryChange(for: Bool.self) { $0.size.width < 804 } action: { narrow = $0 }
        .sheetBounds(width: 980, height: 710)
        .onAppear { if let id = library.projects.first?.id { open(id) } }
        .onDisappear { job?.cancel() }
        .onChange(of: app.account?.signedIn) { _, signedIn in
            if signedIn != true { job?.cancel(); confirming = false }
        }
        .onChange(of: library.records) { _, _ in
            fileQuery = ""
            job?.cancel()
            book = nil
            confirming = false
            choices = []
            excerpts = nil
            term = ""
            browsing = true
        }
        .sheet(isPresented: $confirming) {
            if let book {
                ReadingConfirmation(book: book, cancel: { confirming = false }) {
                    confirming = false
                    let request = ReadingHost.Request(command: "study", project: selected,
                                                      epoch: book.epoch, confirmed: book.sources)
                    run {
                        let updated: ReadingHost.Book = try await host.run(request) { progress = $0 }
                        try Task.checkCancellation()
                        self.book = updated
                        excerpts = nil
                        term = ""
                        await library.reload(english: en)
                    }
                }
            }
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            if narrow {
                Button { browsing.toggle() } label: {
                    Image(systemName: "sidebar.left").frame(width: 28, height: 28)
                }.buttonStyle(.plain).modifier(MemoryHover())
                    .accessibilityLabel(app.t("切换项目和笔记", "Switch projects and notes"))
            }
            Label(app.t("资料精读", "Deep reading"), systemImage: "book.pages")
                .font(.system(size: 18, weight: .semibold))
            Spacer(minLength: 0)
            if job != nil {
                ProgressView().controlSize(.small)
                if let progress {
                    Text("\(progress.calls) / 48").font(MemoryStyle.number())
                    if !narrow {
                        Text(app.t("输入 \(progress.charged) 字符", "\(progress.charged) input characters"))
                            .monospacedDigit().foregroundStyle(MemoryStyle.muted)
                    }
                }
                Button(app.t("取消", "Cancel")) { job?.cancel() }.buttonStyle(MemoryAction())
            }
            Button(app.t("完成", "Done")) { dismiss() }
                .buttonStyle(MemoryAction()).keyboardShortcut(.cancelAction)
        }
        .padding(.horizontal, 20).padding(.vertical, 13)
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(app.t("精读项目", "Reading projects")).font(.headline)
            HStack {
                TextField(app.t("项目名称", "Project name"), text: $name)
                    .textFieldStyle(.plain).padding(.horizontal, 10).frame(height: 33)
                    .modifier(MemoryPanel(radius: 8))
                Button(app.t("新建", "Create")) {
                    run {
                        let made: ReadingHost.Created = try await host.run(.init(command: "create", name: name))
                        name = ""
                        await library.reload(english: en)
                        try await load(made.id)
                    }
                }.buttonStyle(MemoryAction()).disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            if !library.projects.isEmpty {
                ScrollView {
                    LazyVStack(spacing: 4) {
                        ForEach(library.projects) { project in
                            Button { open(project.id) } label: {
                                HStack(spacing: 7) {
                                    Image(systemName: selected == project.id ? "books.vertical.fill" : "books.vertical")
                                        .foregroundStyle(MemoryStyle.blue)
                                    Text(verbatim: project.name).lineLimit(1).truncationMode(.middle)
                                    Spacer(minLength: 0)
                                    if project.repairs > 0 {
                                        Image(systemName: "arrow.triangle.2.circlepath").foregroundStyle(MemoryStyle.amber)
                                            .accessibilityLabel(app.t("待确认重整", "Repair pending"))
                                    }
                                    Text(String(project.members.count)).font(MemoryStyle.number())
                                }
                                .padding(9).modifier(MemoryHover())
                                .background(MemoryStyle.blue.opacity(selected == project.id ? 0.12 : 0), in: .rect(cornerRadius: 8))
                            }
                            .buttonStyle(.plain).help(project.name)
                            .accessibilityAddTraits(selected == project.id ? .isSelected : [])
                        }
                    }
                }
                .frame(maxHeight: min(144, CGFloat(library.projects.count) * 42))
            }
            Divider()
            Text(app.t("从资料库加入", "Add from Materials")).font(.headline)
            if library.records.count > 5 {
                MemorySearch(text: $fileQuery, hint: app.t("筛选文件名", "Filter by name"))
            }
            fileChoices
            Button {
                guard let book else { return }
                run {
                    let files = library.records.filter { choices.contains($0.id) }
                    let pairs = files.map { ($0.id.uuidString, $0.fileURL.deletingLastPathComponent().lastPathComponent) }
                    let updated: ReadingHost.Book = try await host.run(.init(command: "add", project: selected,
                        epoch: book.epoch, selection: Dictionary(uniqueKeysWithValues: pairs)))
                    try Task.checkCancellation()
                    self.book = updated
                    choices = []
                    excerpts = nil
                    expanded = true
                    browsing = false
                    await library.reload(english: en)
                }
            } label: {
                HStack {
                    Text(app.t("加入项目（仅本机）", "Add locally"))
                    if !choices.isEmpty { Text(String(choices.count)).font(MemoryStyle.number()) }
                }.frame(maxWidth: .infinity)
            }.buttonStyle(MemoryAction()).disabled(choices.isEmpty || book == nil)
        }
    }

    private var fileChoices: some View {
        let needle = fileQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let rows = library.records.filter { needle.isEmpty || $0.name.localizedCaseInsensitiveContains(needle) }
        let included = Set(book?.sources.map(\.origin) ?? [])
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                if rows.isEmpty {
                    Text(library.records.isEmpty ? app.t("请先在资料库导入文件。", "Import a file in Materials first.")
                         : app.t("没有匹配的文件。", "No matching files.")).foregroundStyle(MemoryStyle.muted)
                }
                ForEach(rows) { record in
                    let added = included.contains(record.id.uuidString)
                    Toggle(isOn: Binding(get: { added || choices.contains(record.id) }, set: { value in
                        if value { choices.insert(record.id) } else { choices.remove(record.id) }
                    })) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(verbatim: record.name).lineLimit(1).truncationMode(.middle)
                            HStack(spacing: 7) {
                                if !record.canStudy { Text(app.t("仅预览", "Preview only")) }
                                Text(record.updatedAt, style: .date).monospacedDigit()
                                Text(verbatim: String(record.fileURL.deletingLastPathComponent().lastPathComponent.prefix(8)))
                                    .font(MemoryStyle.number(11))
                            }.font(.caption).foregroundStyle(MemoryStyle.muted)
                        }
                    }.toggleStyle(.checkbox).help(record.name).disabled(book == nil || added || !record.canStudy)
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder private func content(_ book: ReadingHost.Book) -> some View {
        HStack {
            Text(verbatim: book.name).font(.system(size: 18, weight: .semibold))
                .lineLimit(1).truncationMode(.middle).help(book.name)
            Spacer(minLength: 0)
            Button { open(selected) } label: {
                Image(systemName: "arrow.clockwise").frame(width: 29, height: 29)
            }.buttonStyle(.plain).modifier(MemoryHover())
                .help(app.t("刷新", "Refresh")).accessibilityLabel(app.t("刷新项目", "Refresh project"))
            Button { confirming = true } label: {
                Label(app.t("开始精读…", "Read…"), systemImage: "sparkles")
            }
            .buttonStyle(MemoryAction(primary: true)).disabled(book.sources.isEmpty)
            .accessibilityIdentifier("reading.start")
        }
        if !book.sources.isEmpty {
            sourceSummary(book)
            HStack {
                MemorySearch(text: $term, hint: app.t("本机查原文，至少两个字", "Find text locally, 2+ characters"))
                    .onSubmit { search(book) }
                    .help(app.t("精确查找 2–512 个字符，区分大小写", "Exact match, 2–512 characters, case sensitive"))
                Button(app.t("查原文", "Search")) { search(book) }
                    .buttonStyle(MemoryAction()).disabled(!searchable)
            }
            HStack(spacing: 7) {
                Text(excerpts == nil ? app.t("精读笔记", "Notes") : app.t("原文片段", "Passages"))
                    .font(.system(size: 15, weight: .semibold))
                Text(String(excerpts?.items.count ?? book.notes.count))
                    .font(MemoryStyle.number()).foregroundStyle(MemoryStyle.muted)
                Spacer()
                if excerpts != nil {
                    Button { excerpts = nil } label: {
                        Label(app.t("返回笔记", "Back to notes"), systemImage: "arrow.left")
                    }.buttonStyle(.plain).foregroundStyle(MemoryStyle.blue)
                }
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    if let excerpts {
                        if excerpts.items.isEmpty {
                            Text(app.t("当前项目没有匹配段落。", "No matching passages.")).foregroundStyle(MemoryStyle.muted)
                        }
                        ForEach(Array(excerpts.items.enumerated()), id: \.offset) { _, item in
                            passage(item)
                        }
                    } else {
                        if book.notes.isEmpty {
                            Text(app.t("确认精读后，附有原文依据的笔记会显示在这里。",
                                       "Confirm a reading to create notes linked to their sources."))
                                .foregroundStyle(MemoryStyle.muted)
                        }
                        ForEach(book.notes) { note in
                            noteCard(note, book: book)
                        }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }.id(excerpts == nil)
        } else {
            ContentUnavailableView(app.t("先加入资料", "Add materials first"), systemImage: "doc.badge.plus",
                description: Text(app.t("勾选文件后点「加入项目」。加入和检索都在本机完成。",
                                        "Choose files and click Add locally. Adding files and searching stays on this Mac.")))
        }
    }

    private func sourceSummary(_ book: ReadingHost.Book) -> some View {
        let size = book.sources.reduce(0) { $0 + $1.size }
        let covered = book.sources.reduce(0) { $0 + $1.covered }
        let repairs = book.sources.filter(\.repair).count
        return VStack(alignment: .leading, spacing: 10) {
            Button { expanded.toggle() } label: {
                HStack(spacing: 7) {
                    Image(systemName: expanded ? "chevron.down" : "chevron.right").frame(width: 13)
                    Text(app.t("原文覆盖", "Source coverage")).fontWeight(.medium)
                    Text("\(covered.formatted()) / \(size.formatted())").font(MemoryStyle.number())
                    Spacer(minLength: 0)
                    if repairs > 0 {
                        MemoryChip(title: app.t("\(repairs) 份待重整", "\(repairs) to repair"), color: MemoryStyle.amber)
                    }
                    Text(app.t("\(book.sources.count) 份", "\(book.sources.count) files")).monospacedDigit()
                }.contentShape(Rectangle())
            }.buttonStyle(.plain)
            .help(app.t("显示或收起各份原文的已读字符数", "Show or hide characters read per file"))
            Text(en ? "\(book.runs) runs · Last run \(book.calls) calls, \(book.charged) input characters"
                    : "已精读 \(book.runs) 次 · 上次 \(book.calls) 次调用，输入 \(book.charged) 字符")
                .font(.system(size: 12)).monospacedDigit().foregroundStyle(MemoryStyle.muted)
            if expanded {
                Divider()
                ScrollView {
                    LazyVStack(spacing: 8) {
                        ForEach(book.sources) { row in
                            HStack {
                                Text(verbatim: row.title).lineLimit(1).truncationMode(.middle).help(row.title)
                                if row.repair {
                                    Text(app.t("待确认重整", "Repair pending")).foregroundStyle(MemoryStyle.amber)
                                }
                                if !row.gaps.isEmpty {
                                    Text(app.t("缺页 \(row.gaps.count)", "\(row.gaps.count) gaps")).foregroundStyle(MemoryStyle.amber)
                                        .help(row.gaps.map(String.init).joined(separator: ", "))
                                }
                                Spacer(minLength: 2)
                                let fraction = min(1, CGFloat(row.covered) / CGFloat(max(row.size, 1)))
                                Capsule().fill(MemoryStyle.line)
                                    .frame(width: 68, height: 6)
                                    .overlay(alignment: .leading) {
                                        Capsule().fill(row.repair ? MemoryStyle.amber : MemoryStyle.chart)
                                            .frame(width: 68 * fraction)
                                    }
                                    .accessibilityHidden(true)
                                Text("\(row.covered) / \(row.size)").font(MemoryStyle.number(11.5))
                                    .fixedSize().foregroundStyle(MemoryStyle.muted)
                            }.font(.system(size: 12)).frame(minHeight: 18)
                        }
                    }
                }
                .frame(maxHeight: min(98, CGFloat(book.sources.count) * 26))
            }
        }.padding(13).modifier(MemoryPanel(radius: 11, fill: MemoryStyle.soft))
    }

    private func passage(_ item: ReadingHost.Excerpts.Item) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            Label(item.title, systemImage: "text.quote").font(.headline).foregroundStyle(MemoryStyle.blue)
            Text(verbatim: "\(item.location) · \(item.start)–\(item.end)")
                .font(MemoryStyle.number()).foregroundStyle(MemoryStyle.muted)
            Text(verbatim: item.text).font(.system(size: 14)).lineSpacing(5).textSelection(.enabled)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(15).modifier(MemoryPanel())
    }

    private func noteCard(_ note: ReadingHost.Note, book: ReadingHost.Book) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(verbatim: note.title).font(.system(size: 15, weight: .semibold))
            Text(verbatim: note.text).font(.system(size: 14)).lineSpacing(5).textSelection(.enabled)
            Divider()
            ForEach(Array(note.spans.enumerated()), id: \.offset) { _, span in
                if span.count == 3, let source = book.sources.first(where: { $0.id == span[0] }) {
                    Button {
                        run {
                            let result: ReadingHost.Excerpts = try await host.run(.init(command: "inspect",
                                project: selected, epoch: book.epoch, span: span))
                            try Task.checkCancellation()
                            excerpts = result
                        }
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "text.quote")
                            Text(verbatim: source.title).lineLimit(1).truncationMode(.middle)
                            Spacer(minLength: 0)
                            Text("\(span[1])–\(span[2])").font(MemoryStyle.number())
                            Image(systemName: "chevron.right").imageScale(.small)
                        }
                        .font(.system(size: 12)).foregroundStyle(MemoryStyle.blue)
                        .padding(6).modifier(MemoryHover())
                    }.buttonStyle(.plain).help(source.title)
                }
            }
        }.frame(maxWidth: .infinity, alignment: .leading).padding(15).modifier(MemoryPanel())
    }

    private func search(_ book: ReadingHost.Book) {
        guard searchable else { return }
        let request = ReadingHost.Request(command: "inspect", project: selected, epoch: book.epoch, term: query)
        run {
            let result: ReadingHost.Excerpts = try await host.run(request)
            try Task.checkCancellation()
            excerpts = result
        }
    }

    private func open(_ id: String) { run { try await load(id) } }

    private func load(_ id: String) async throws {
        selected = id
        choices = []
        book = nil
        excerpts = nil
        term = ""
        fileQuery = ""
        expanded = true
        let loaded: ReadingHost.Book = try await host.run(.init(command: "show", project: id))
        try Task.checkCancellation()
        book = loaded
        browsing = loaded.sources.isEmpty
    }

    private func run(_ action: @escaping @MainActor () async throws -> Void) {
        guard job == nil else { return }
        progress = nil
        message = ""
        job = Task { @MainActor in
            defer { job = nil }
            do { try await action() }
            catch {
                if Task.isCancelled { message = app.t("已取消，重试前请刷新。", "Cancelled. Refresh before retrying.") }
                else if case WorkIssue.authorization = error { message = app.t("请先登录 Codex。", "Sign in to Codex first.") }
                else if case WorkIssue.contentRestricted = error { message = app.t("提供方拒绝了这次请求。", "The provider declined this request.") }
                else if error is ModelInputHooks.Blocked { message = app.t("输入钩子已拦截请求。", "The model input hook blocked this request.") }
                else { message = app.t("操作未完成。请刷新项目，并检查文件文字层、模型登录和本机空间。",
                                       "Could not finish. Refresh, then check the text layer, model sign-in and storage.") }
                if progress != nil { book = nil; excerpts = nil; browsing = true }
            }
        }
    }
}

/// Snapshot of the exact source revisions used by the one-shot study request.
struct ReadingConfirmation: View {
    @EnvironmentObject private var app: JarvisStore
    let book: ReadingHost.Book
    let cancel: () -> Void
    let send: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            Label(app.t("确认本次精读", "Confirm this reading"), systemImage: "lock.shield")
                .font(.system(size: 18, weight: .semibold))
            Text(verbatim: book.name).font(.headline).lineLimit(2)
            Text(app.t("将通过当前 Codex 登录（\(JarvisModel.options[1])）发送以下资料的文件名、正文片段和本项目已有笔记。仅授权本次，最多 48 次调用、355,000 个输入字符。标有重整的资料会重新核对。",
                       "This run can send file names, excerpts and prior project notes to \(JarvisModel.options[1]) via the current Codex sign-in. Up to 48 calls and 355,000 input characters this time only. Files marked for repair will be checked again."))
                .lineSpacing(4).fixedSize(horizontal: false, vertical: true)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    ForEach(book.sources) { source in
                        HStack(alignment: .firstTextBaseline) {
                            Text(verbatim: source.title).fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 0)
                            if source.repair {
                                MemoryChip(title: app.t("待重整", "Repair"), color: MemoryStyle.amber)
                            }
                            Text(verbatim: String(source.revision.prefix(8)))
                                .font(MemoryStyle.number()).foregroundStyle(MemoryStyle.muted)
                        }
                    }
                }
            }.padding(12).modifier(MemoryPanel(radius: 10, fill: MemoryStyle.soft))
            HStack {
                Spacer()
                Button(app.t("稍后", "Later"), action: cancel).buttonStyle(MemoryAction()).keyboardShortcut(.cancelAction)
                Button(app.t("确认发送并精读", "Send and read"), action: send)
                    .buttonStyle(MemoryAction(primary: true)).accessibilityIdentifier("reading.confirm")
            }
        }.padding(22).sheetBounds(width: 554, height: 440).background(MemoryStyle.paper)
    }
}
