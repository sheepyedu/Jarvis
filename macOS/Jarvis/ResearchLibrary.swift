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
        progress: (@MainActor @Sendable (Int) -> Void)? = nil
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
                        await progress?(count)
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
    @State private var count = 0
    @State private var job: Task<Void, Never>?
    private var host: ReadingHost { library.reader }
    private var en: Bool { app.english }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label(app.t("资料精读", "Deep reading"), systemImage: "book.pages").font(.title2.bold())
                Spacer()
                if job != nil {
                    ProgressView().controlSize(.small)
                    if count > 0 { Text("\(count) / 48").monospacedDigit() }
                    Button(app.t("取消", "Cancel")) { job?.cancel() }
                }
                Button(app.t("完成", "Done")) { dismiss() }.keyboardShortcut(.cancelAction)
            }
            if !message.isEmpty { Text(message).foregroundStyle(.orange).font(.callout) }
            HStack(alignment: .top, spacing: 18) {
                sidebar.frame(width: 258)
                Divider()
                VStack(alignment: .leading, spacing: 12) {
                    if let book {
                        content(book)
                    } else {
                        ContentUnavailableView(app.t("选择或新建精读项目", "Choose or create a project"),
                            systemImage: "books.vertical", description: Text(app.t(
                                "从资料库选择本机副本。每个项目独立保存笔记和原文依据。",
                                "Choose local copies from Materials. Notes and sources are separate for each project.")))
                    }
                }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }.disabled(job != nil)
        }
        .padding(24).sheetBounds(width: 960, height: 690)
        .onAppear { if let id = library.projects.first?.id { open(id) } }
        .onDisappear { job?.cancel() }
        .onChange(of: app.account?.signedIn) { _, signedIn in
            if signedIn != true { job?.cancel(); confirming = false }
        }
        .onChange(of: library.records) { _, _ in
            job?.cancel()
            book = nil
            confirming = false
            excerpts = nil
        }
        .sheet(isPresented: $confirming) {
            if let book {
                VStack(alignment: .leading, spacing: 14) {
                    Text(app.t("确认本次精读", "Confirm this reading")).font(.title2.bold())
                    Text(verbatim: book.name).font(.headline)
                    Text(app.t("将通过当前 Codex 登录（\(JarvisModel.options[1])）发送以下资料的文件名、正文片段和本项目已有笔记。仅授权本次，最多 48 次调用。标有重整的资料会重新核对。",
                               "This run can send file names, text excerpts and prior project notes to \(JarvisModel.options[1]) via the current Codex sign-in. Up to 48 calls, including files marked for repair."))
                    ScrollView {
                        VStack(alignment: .leading) {
                            ForEach(book.sources) { source in
                                Text(verbatim: (source.repair ? app.t("待重整 · ", "Repair · ") : "")
                                    + source.title + " · " + String(source.revision.prefix(8)))
                            }
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }
                    HStack {
                        Spacer()
                        Button(app.t("稍后", "Later")) { confirming = false }.keyboardShortcut(.cancelAction)
                        Button(app.t("确认发送并精读", "Send and read")) {
                            confirming = false
                            run {
                                let request = ReadingHost.Request(command: "study", project: selected,
                                    epoch: book.epoch, confirmed: book.sources)
                                let updated: ReadingHost.Book = try await host.run(request) { count = $0 }
                                self.book = updated
                                await library.reload(english: en)
                            }
                        }.buttonStyle(.borderedProminent).accessibilityIdentifier("reading.confirm")
                    }
                }.padding(24).frame(width: 520, height: 410)
            }
        }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                TextField(app.t("项目名称", "Project name"), text: $name)
                Button(app.t("新建", "Create")) {
                    run {
                        let made: ReadingHost.Created = try await host.run(.init(command: "create", name: name))
                        name = ""
                        await library.reload(english: en)
                        try await load(made.id)
                    }
                }.disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            ScrollView {
                VStack(spacing: 6) {
                    ForEach(library.projects) { project in
                        Button { open(project.id) } label: {
                            HStack {
                                Text(verbatim: project.name).lineLimit(1)
                                Spacer()
                                if project.repairs > 0 { Image(systemName: "arrow.triangle.2.circlepath").foregroundStyle(.orange) }
                                Text("\(project.members.count)").monospacedDigit()
                            }.padding(8).background(app.accent.opacity(selected == project.id ? 0.13 : 0),
                                                   in: .rect(cornerRadius: 8)).contentShape(Rectangle())
                        }.buttonStyle(.plain)
                    }
                }
            }.frame(maxHeight: 160)
            Divider()
            Text(app.t("从资料库加入", "Add from Materials")).font(.headline)
            ScrollView {
                VStack(alignment: .leading, spacing: 9) {
                    ForEach(library.records) { record in
                        let added = book?.sources.contains(where: { $0.origin == record.id.uuidString }) == true
                        Toggle(isOn: Binding(get: { added || choices.contains(record.id) }, set: { value in
                            if value { choices.insert(record.id) } else { choices.remove(record.id) }
                        })) {
                            VStack(alignment: .leading) {
                                Text(verbatim: record.name).lineLimit(1).truncationMode(.middle)
                                HStack {
                                    Text(record.updatedAt, style: .date)
                                    Text(verbatim: String(record.fileURL.deletingLastPathComponent().lastPathComponent.prefix(8)))
                                }.font(.caption).foregroundStyle(.secondary)
                            }
                        }.disabled(book == nil || added || !record.canStudy)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            Button(app.t("加入项目（仅本机）", "Add locally")) {
                guard let book else { return }
                run {
                    let files = library.records.filter { choices.contains($0.id) }
                    let pairs = files.map { ($0.id.uuidString, $0.fileURL.deletingLastPathComponent().lastPathComponent) }
                    self.book = try await host.run(.init(command: "add", project: selected, epoch: book.epoch,
                                                        selection: Dictionary(uniqueKeysWithValues: pairs)))
                    choices = []
                    excerpts = nil
                    await library.reload(english: en)
                }
            }.disabled(choices.isEmpty || book == nil)
        }
    }

    @ViewBuilder private func content(_ book: ReadingHost.Book) -> some View {
        HStack {
            Text(verbatim: book.name).font(.title3.bold()).lineLimit(1)
            Spacer()
            Button(app.t("刷新", "Refresh")) { open(selected) }
            Button(app.t("开始精读…", "Read…")) { confirming = true }
                .buttonStyle(.borderedProminent).disabled(book.sources.isEmpty)
                .accessibilityIdentifier("reading.start")
        }
        Text(en ? "\(book.runs) runs · Last run \(book.calls) calls, \(book.charged) input characters"
                : "已精读 \(book.runs) 次 · 上次 \(book.calls) 次调用，输入 \(book.charged) 字符")
            .font(.callout).foregroundStyle(.secondary)
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(book.sources) { row in
                    HStack {
                        Text(verbatim: row.title).lineLimit(1).truncationMode(.middle)
                        if row.repair { Text(app.t("待确认重整", "Repair pending")).foregroundStyle(.orange) }
                        if !row.gaps.isEmpty { Text(app.t("缺页 \(row.gaps.count)", "\(row.gaps.count) gaps")).foregroundStyle(.orange) }
                        Spacer()
                        Text("\(row.covered) / \(row.size)").monospacedDigit()
                    }.font(.callout)
                }
            }
        }.frame(maxHeight: 114)
        HStack {
            TextField(app.t("在本项目原文中查找，至少两个字", "Find exact text in project sources"), text: $term)
                .onSubmit { search(book) }
            Button(app.t("查原文", "Search")) { search(book) }.disabled(term.count < 2)
            if excerpts != nil { Button(app.t("返回笔记", "Notes")) { excerpts = nil } }
        }
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 14) {
                if let excerpts {
                    if excerpts.items.isEmpty { Text(app.t("当前项目没有匹配段落。", "No matching passages.")) }
                    ForEach(Array(excerpts.items.enumerated()), id: \.offset) { _, item in
                        Text(verbatim: "\(item.title) · \(item.location) · \(item.start)–\(item.end)").font(.headline)
                        Text(verbatim: item.text).textSelection(.enabled)
                        Divider()
                    }
                } else {
                    if book.notes.isEmpty { Text(app.t("加入资料后，确认精读即可生成附原文依据的笔记。",
                        "Add materials and confirm a reading to create notes with sources.")).foregroundStyle(.secondary) }
                    ForEach(book.notes) { note in
                        Text(verbatim: note.title).font(.headline)
                        Text(verbatim: note.text).textSelection(.enabled)
                        ForEach(Array(note.spans.enumerated()), id: \.offset) { _, span in
                            if span.count == 3, let source = book.sources.first(where: { $0.id == span[0] }) {
                                Button {
                                    run { excerpts = try await host.run(.init(command: "inspect", project: selected,
                                                                               epoch: book.epoch, span: span)) }
                                } label: {
                                    Label("\(source.title) · \(span[1])–\(span[2])", systemImage: "text.quote")
                                }.buttonStyle(.link)
                            }
                        }
                        Divider()
                    }
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
        }.id(excerpts == nil)
    }

    private func search(_ book: ReadingHost.Book) {
        guard term.count >= 2 else { return }
        run { excerpts = try await host.run(.init(command: "inspect", project: selected, epoch: book.epoch, term: term)) }
    }

    private func open(_ id: String) { run { try await load(id) } }

    private func load(_ id: String) async throws {
        selected = id
        choices = []
        book = nil
        excerpts = nil
        term = ""
        book = try await host.run(.init(command: "show", project: id))
    }

    private func run(_ action: @escaping @MainActor () async throws -> Void) {
        guard job == nil else { return }
        count = 0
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
                if count > 0 { book = nil; excerpts = nil }
            }
        }
    }
}
