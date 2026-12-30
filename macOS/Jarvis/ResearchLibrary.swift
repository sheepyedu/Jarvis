import AppKit
import SwiftUI
import UniformTypeIdentifiers

private enum ResearchCommand {
    struct Receipt: Decodable { var id, status: String? }
    struct Account: Decodable { let label, pin: String }
    struct Problem: Error, Decodable {
        let error: String
        let confirmation: String?
        let releases, pages, sources: Int?
    }
    struct Event: Decodable {
        struct Update: Decodable { let stage, tool: String?; let ms, context: Int; let limit: Int? }
        let progress: Update
    }
    struct Projects: Decodable {
        struct Project: Decodable, Identifiable { let id, name: String }
        let projects: [Project]
    }
    struct Excerpt: Decodable { let text: String }
    struct Preview: Decodable {
        let text, location: String
        let start, end: Int
    }
    struct Library: Decodable {
        struct Source: Decodable, Identifiable {
            let id, title: String
            let revision, covered, chars: Int
            let published: Bool
            let shared: Bool
            let missing: [Int]
            let documents: [Int]
            struct Segment: Decodable, Identifiable {
                let id: String
                let number, covered, chars: Int
            }
            let segments: [Segment]
            let historical: Bool
        }
        struct Citation: Decodable, Identifiable {
            let id, title, location: String
            let start, end: Int
            let number: Int?
        }
        struct Entry: Decodable, Identifiable {
            struct Anchor: Decodable { let number: String; let chunk: String?; let offset: Int?; let linked: Bool }
            let anchors: [Anchor]?
            let links: [String]?
            let id, title, body, kind: String
            let version: Int
            let evidence: [Citation]
        }
        let id: String
        let head, epoch, generation, calls, gain, seconds: Int
        let model: String?
        let provider, effort: String?
        let engine, status: String?
        let repair_sources: Int?
        let sharing: String
        let shared_head: Int
        let sources: [Source]
        let entries: [Entry]
    }

    static func run<T: Decodable & Sendable>(_ args: [String], input: String = "", key: String = "",
            progress: (@MainActor @Sendable (Event.Update) -> Void)? = nil) async throws -> T {
        try Task.checkCancellation()
        let task = Process()
        let job = Task.detached(priority: .userInitiated) {
            guard let binary = Bundle.main.executableURL, ConnectorRuntime.installed else { throw WorkIssue.notInstalled }
            let output = Pipe(), stdin = Pipe()
            task.executableURL = binary
            task.arguments = ["--connector", "dreaming"] + args
            var env = ProcessInfo.processInfo.environment
            if !key.isEmpty { env["ARK_API_KEY"] = key }
            if args.first != "study" || !args.contains("ark") { env["ARK_API_KEY"] = nil }
            task.environment = env
            task.standardOutput = output
            task.standardError = FileHandle.nullDevice
            task.standardInput = stdin
            try task.run()
            if Task.isCancelled { task.terminate() }
            stdin.fileHandleForWriting.write(Data(input.utf8))
            try stdin.fileHandleForWriting.close()
            var buffer = Data(), data = Data()
            while true {
                let chunk = output.fileHandleForReading.availableData
                if chunk.isEmpty { break }
                buffer.append(chunk)
                while let end = buffer.firstIndex(of: 10) {
                    let line = Data(buffer[..<end])
                    buffer.removeSubrange(...end)
                    if let progress, let event = try? JSONDecoder().decode(Event.self, from: line) {
                        await progress(event.progress)
                    } else { data = line }
                }
            }
            task.waitUntilExit()
            if let failure = try? JSONDecoder().decode(Problem.self, from: data) { throw failure }
            guard task.terminationStatus == 0 else { throw WorkIssue.failed }
            return try JSONDecoder().decode(T.self, from: data)
        }
        return try await withTaskCancellationHandler {
            try await job.value
        } onCancel: {
            job.cancel()
            if task.isRunning { task.terminate() }
        }
    }
}

@MainActor private final class ResearchJob: ObservableObject {
    static let shared = ResearchJob()
    var projectID = ""
    @Published var running = false
    @Published var status = ""
    @Published var finished = ""
    var operation: Task<Void, Never>?
    private var count = 0, limit = 48
    func update(_ event: ResearchCommand.Event.Update) {
        if let maxCalls = event.limit { count = 0; limit = maxCalls }
        if event.tool != nil { count += 1 }
        if let action = event.tool ?? event.stage {
            status = "#\(event.context) · \(action) · \(count)/\(limit) · \(event.ms / 1000)s"
        }
    }
}

struct ResearchLibrary: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var app: JarvisStore
    @State private var projects: [ResearchCommand.Projects.Project] = []
    @State private var library: ResearchCommand.Library?
    @State private var project = ""
    @State private var name = ""
    @State private var provider = "codex"
    @State private var limited = false
    @State private var conflicts = false
    @State private var thinking = true
    @State private var focus: Set<String> = []
    @State private var key = ""
    @State private var link = ""
    @State private var activeEntry = ""
    @State private var excerpt: String?
    @State private var message = ""
    @State private var busy = false
    @ObservedObject private var job = ResearchJob.shared
    private var studying: Bool { job.running }
    @State private var login: ResearchCommand.Account?
    @State private var readiness = ""
    @State private var share: String?
    @State private var replacement: ResearchCommand.Problem?
    @State private var retry = [String]()
    @State private var retryInput = ""
    @State private var preview: ResearchCommand.Library.Source?
    @State private var pending: ResearchCommand.Library.Source?
    @State private var confirm = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label(app.t("项目研究", "Project research"), systemImage: "books.vertical").font(.title2.bold())
                Spacer()
                if busy || studying { ProgressView().controlSize(.small) }
                if studying {
                    Text(job.status).font(.caption.monospacedDigit())
                    Button(app.t("停止研究", "Stop research")) { job.operation?.cancel() }
                }
                Button(app.t("刷新", "Reload")) { reload() }.disabled(busy)
                Button(studying ? app.t("后台运行", "Run in background") : app.t("完成", "Done")) { dismiss() }.keyboardShortcut(.cancelAction).disabled(busy)
            }
            HStack {
                Picker("", selection: $project) {
                    Text(app.t("选择项目", "Select project")).tag("")
                    ForEach(projects) { row in
                        Text("\(row.name) · \(row.id.prefix(6))").tag(row.id)
                    }
                }.labelsHidden()
                TextField(app.t("新项目名称", "New project name"), text: $name).frame(width: 190)
                Button(app.t("创建", "Create")) { reload(["create", name]); name = "" }
                    .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }.disabled(busy || studying)
            if !message.isEmpty { Text(message).font(.callout).foregroundStyle(.orange).textSelection(.enabled) }
            if !job.finished.isEmpty { Text(job.finished).font(.caption).textSelection(.enabled) }
            if let library, library.id == project {
                HStack(alignment: .top, spacing: 16) {
                    materials(library).frame(width: 300)
                    Divider()
                    publications(library)
                }
                Divider()
                accessControls(library)
                HStack {
                    Toggle(app.t("核对更正与口径冲突", "Review corrections and scope"), isOn: $conflicts)
                    Text("DreamLite · 355k").foregroundStyle(.secondary)
                    Spacer()
                    if focus.isEmpty {
                        Text(app.t("自动选择重点", "Automatic focus"))
                    } else {
                        Button(app.t("清除 \(focus.count) 个重点段", "Clear \(focus.count) segments")) { focus.removeAll() }
                    }
                }.font(.caption).disabled(busy || studying)
                HStack {
                    Picker("", selection: $provider) {
                        Text("Codex · 6.3 Astra").tag("codex")
                        Text("Ark · DeepSeek Flash").tag("ark")
                    }.labelsHidden().frame(width: 196)
                    if provider == "ark" {
                        SecureField("ARK_API_KEY", text: $key).frame(width: 128)
                        Toggle(app.t("思考 · 高", "Thinking · High"), isOn: $thinking)
                    } else {
                        Text(app.t("自动推理强度", "Adaptive effort")).font(.caption)
                    }
                    Toggle(app.t("限 20 次请求", "20 requests"), isOn: $limited)
                    Spacer()
                    Text(readiness).font(.caption).lineLimit(2)
                    Button(studying ? app.t("研究中…", "Researching…") : app.t("开始研究", "Research")) {
                        preflight()
                    }.buttonStyle(.borderedProminent).disabled(library.sources.isEmpty)
                }.disabled(busy || studying)
            } else {
                ContentUnavailableView(app.t("创建或选择一个项目", "Create or select a project"),
                                       systemImage: "folder.badge.plus")
            }
        }
        .frame(width: 890, height: 620).padding(22)
        .interactiveDismissDisabled(busy)
        .onAppear {
            if studying { project = job.projectID }
            reload()
        }
        .onChange(of: studying) { _, running in if !running && !busy { reload() } }
        .onChange(of: provider) { _, _ in readiness = ""; login = nil; key = "" }
        .alert(app.t("确认更改 MCP 授权", "Change MCP access?"), isPresented: Binding(get:{share != nil},set:{if !$0 {share=nil}}), presenting: share) { mode in
            Button(app.t("取消", "Cancel"), role: .cancel) {}
            Button(app.t("确认", "Confirm")) {
                if let data = library {
                    reload(["share", project, mode, "--expected", String(data.generation), String(data.head), String(data.epoch)])
                }
            }
        } message: { mode in
            Text(accessNotice(mode))
        }
        .alert(app.t("检测到资料改版", "Material changed"), isPresented: Binding(get:{replacement != nil},set:{if !$0 {replacement=nil}}), presenting: replacement) { plan in
            Button(app.t("取消", "Cancel"), role: .cancel) { retryInput = "" }
            Button(app.t("保留两份", "Keep both")) { repeatImport(plan, "copy") }
            Button(app.t("替换并回滚", "Replace and roll back"),role:.destructive) { repeatImport(plan, "replace") }
        } message: { plan in
            Text(app.t("替换将关闭 MCP 授权，并清除 \(plan.releases ?? 0) 个发布版本，涉及 \(plan.pages ?? 0) 个页面。并存会让两份资料同时参与研究。",
                       "Replacement disables MCP and removes \(plan.releases ?? 0) releases affecting \(plan.pages ?? 0) pages. Keeping both includes both in future studies."))
        }
        .sheet(item: $preview) { row in
            if let library { ResearchPreview(project: library.id, epoch: library.epoch, source: row) }
        }
        .onChange(of: project) { _, _ in focus.removeAll(); if !busy { reload() } }
        .alert(app.t("确认发送项目资料", "Send project materials?"), isPresented: $confirm) {
            Button(app.t("取消", "Cancel"), role: .cancel) { key = "" }
            Button(app.t("发送并研究", "Send and research")) { study() }
        } message: {
            Text((login.map { "ChatGPT / Codex · \($0.label)" } ?? "Ark API · DeepSeek") + "\n" +
                 app.t("使用该账户的服务条款及额度。所选服务可接收本项目全部规范文本、文件名和已有研究。撤权无法收回已发送内容。勾选重点不限制可见资料。研究不会自动扩大 MCP 授权。",
                       "Account terms and quota apply. All text, filenames and prior research may be sent. Revocation cannot recall sent data. Focus does not limit access. Research never expands MCP access."))
        }
        .alert(app.t("撤下本地副本并回滚研究？", "Remove local copy and roll back research?"),
               isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } }), presenting: pending) { source in
            Button(app.t("撤下", "Remove"), role: .destructive) {
                reload(["revoke", project, source.id, String(source.revision)])
            }
            Button(app.t("取消", "Cancel"), role: .cancel) {}
        } message: { source in
            Text(source.title + "\n" + app.t("关闭共享并清除受影响的研究。独立记忆会在本地恢复，需重新提炼的资料将在下次确认研究后发送。",
                "Sharing stops and affected research is removed. Independent memories are restored locally. Reprocessing waits for your next confirmation."))
        }
    }

    private func accessNotice(_ mode: String) -> String {
        guard let data = library else { return "" }
        if mode == "private" { return app.t("关闭外部读取，旧会话将失效。", "Disable access and invalidate existing sessions.") }
        let rows = data.sources.filter { mode == "raw" || $0.published }
        let title = mode == "raw" ? app.t("仅共享当前原文", "Current originals only") : app.t("共享当前研究和该版所有原文（含未读部分）", "Current research and all its sources, including unread text")
        return "\(title) · \(rows.count)\n" + rows.map(\.title).joined(separator: " · ")
    }

    private func accessControls(_ data: ResearchCommand.Library) -> some View {
        HStack {
            Text("MCP · \(data.sharing)" + (data.shared_head > 0 ? " #\(data.shared_head)" : ""))
            Menu(app.t("更改授权", "Change access")) {
                Button(app.t("不共享", "Private")) { share = "private" }
                Button(app.t("仅当前原文", "Current originals only")) { share = "raw" }.disabled(data.sources.isEmpty || studying)
                Button(app.t("当前研究及其原文", "Current release and sources")) { share = "release" }.disabled(data.head == 0 || studying)
            }.fixedSize()
            Spacer()
            Button(app.t("复制 MCP 配置", "Copy MCP config")) { copyConfig() }.disabled(data.sharing=="private")
        }.disabled(busy)
    }

    private func focusToggle(_ ids: Set<String>, _ label: String) -> some View {
        Toggle(label, isOn: Binding(
            get: { ids.isSubset(of: focus) },
            set: { enabled in
                if enabled { focus.formUnion(ids) } else { focus.subtract(ids) }
            }
        )).toggleStyle(.checkbox).disabled(studying)
    }

    private func materials(_ data: ResearchCommand.Library) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(app.t("资料与阅读范围", "Materials and coverage")).font(.headline)
                Spacer()
                Button(app.t("导入", "Import")) { chooseFiles() }.disabled(studying)
            }
            HStack {
                TextField(app.t("飞书文档链接", "Feishu document URL"), text: $link)
                Button(app.t("导出文本", "Export text")) {
                    reload(["feishu", project], input: link)
                    link = ""
                }.disabled(link.isEmpty || link.utf8.count > 4000)
            }.disabled(studying)
            Text(app.t("仅保存本地副本。飞书权限变化不会自动删除副本。", "Local copies persist when Feishu access changes."))
                .font(.caption).foregroundStyle(.secondary)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    ForEach(data.sources) { row in
                        VStack(alignment: .leading) {
                            HStack {
                                Button { preview = row } label: {
                                    Label(row.title, systemImage: "doc.text").lineLimit(2)
                                }.buttonStyle(.link).help(row.title)
                                Spacer()
                                if row.shared { Image(systemName:"person.2").help("MCP") }
                                Button { chooseFiles(replacing: row.id) } label: { Image(systemName:"arrow.triangle.2.circlepath") }
                                    .buttonStyle(.borderless).disabled(studying).help(app.t("替换文件", "Replace file"))
                                Button(role: .destructive) { pending = row } label: {
                                    Image(systemName: "trash")
                                }.buttonStyle(.borderless).help(app.t("撤下资料", "Remove material"))
                            }
                            focusToggle(Set(row.segments.map(\.id)), app.t("重点研究此文件", "Focus on file"))
                            if row.historical {
                                Text(app.t("历史口径 · 已被新版取代", "Historical · superseded")).foregroundStyle(.orange)
                            }
                            if row.segments.count > 1 {
                                DisclosureGroup(app.t("按分段选择", "Select segments")) {
                                    ForEach(row.segments) { segment in
                                        focusToggle([segment.id], "[\(segment.number)] · \(segment.covered) / \(segment.chars)")
                                    }
                                }.font(.caption)
                            }
                            ProgressView(value: Double(row.covered), total: Double(row.chars))
                            if !row.missing.isEmpty {
                                Text(app.t("文字缺失页 ", "Missing text on pages ") + row.missing.map(String.init).joined(separator:", "))
                                    .font(.caption).foregroundStyle(.orange)
                            }
                            Text("[\(row.documents.map(String.init).joined(separator: ", "))]  ·  \(row.covered) / \(row.chars)  ·  v\(row.revision)" +
                                 (row.covered == 0 ? app.t("  未读", "  Unread") : ""))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }.disabled(busy)
    }

    private func publications(_ data: ResearchCommand.Library) -> some View {
        VStack(alignment: .leading) {
            Text(app.t("研究版本", "Publication") + " #\(data.head) · " + (data.model ?? "—")).font(.headline)
            if let engine = data.engine {
                Text([engine, data.provider, data.effort].compactMap { $0 }.joined(separator: " · ")).font(.caption)
            } else if data.provider == "openai" { Text("OpenAI · " + (data.effort ?? "high")).font(.caption) }
            if data.status == "partial" {
                Text(app.t("部分发布，仍有批次未完成", "Partial publication. Some batches did not finish.")).foregroundStyle(.orange)
            }
            if let count = data.repair_sources, count > 0 {
                Text(app.t("下次研究优先重整 \(count) 份资料", "Next study will prioritize \(count) sources for recovery.")).foregroundStyle(.orange)
            }
            if data.head > 0 {
                Text(app.t("本轮 \(data.seconds) 秒 · \(data.calls) 次调用 · 新增覆盖 \(data.gain) 字符",
                           "\(data.seconds)s · \(data.calls) calls · \(data.gain) new characters"))
                    .font(.caption).foregroundStyle(.secondary)
            }
            if data.entries.isEmpty {
                ContentUnavailableView(app.t("尚无研究成果", "No published entries"), systemImage: "book.closed")
            } else {
                Picker("", selection: $activeEntry) {
                    ForEach(data.entries) { entry in Text(entry.title).tag(entry.id) }
                }.labelsHidden().onChange(of: activeEntry) { _,_ in excerpt = nil }
                ScrollView {
                    if let entry = data.entries.first(where: { $0.id == activeEntry }) {
                        VStack(alignment: .leading, spacing: 12) {
                            WorkReply(source:entry.body,english:app.english)
                            ForEach(entry.links ?? [],id:\.self) { id in
                                if let linked = data.entries.first(where:{$0.id == id}) {
                                    Button(linked.title) { activeEntry=id }.buttonStyle(.link)
                                }
                            }
                            ForEach(entry.anchors ?? [],id:\.number) { hit in
                                if let chunk=hit.chunk, let offset=hit.offset {
                                    Button("\(hit.number) · \(offset)" + (hit.linked ? app.t(" · 关联页", " · Linked page") : "")) { read(chunk,epoch:data.epoch) }.buttonStyle(.link)
                                } else {
                                    Text(hit.number + app.t(" · 引用中未逐字找到", " · No literal match in citations")).foregroundStyle(.orange)
                                }
                            }
                            if let excerpt {
                                Text(excerpt).textSelection(.enabled).padding(10)
                                    .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
                            }
                            Divider()
                            Text(entry.kind == "note" ? app.t("本段依据", "Passage evidence") : app.t("本页依据", "Page evidence"))
                                .font(.headline)
                            ForEach(entry.evidence) { ref in
                                Button("\(ref.number.map { "[\($0)] " } ?? "")\(ref.title) · \(ref.location) [\(ref.start), \(ref.end))") {
                                    read(ref.id, epoch: data.epoch)
                                }.buttonStyle(.link).disabled(busy)
                            }
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }
                }.id(activeEntry)
            }
        }
    }

    private func chooseFiles(replacing target:String? = nil) {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = target == nil
        panel.allowedContentTypes = ["txt", "md", "csv", "pdf", "xlsx", "docx", "html", "eml", "json", "jsonl", "png"].compactMap { UTType(filenameExtension: $0) }
        if panel.runModal() == .OK { reload(["import", project] + panel.urls.map(\.path) + (target.map { ["--target",$0] } ?? [])) }
    }

    private func repeatImport(_ plan:ResearchCommand.Problem, _ choice:String) {
        guard let token = plan.confirmation else { return }
        reload(retry + ["--choice",choice,"--confirmation",token],input:retryInput)
        retryInput=""
    }

    private func reload(_ command: [String] = [], input: String = "") {
        busy = true
        if command.first != "import" && command.first != "feishu" { library = nil }
        excerpt = nil
        message = ""
        Task {
            defer { busy = false }
            do {
                if !command.isEmpty {
                    let receipt: ResearchCommand.Receipt = try await ResearchCommand.run(command, input: input)
                    if let id = receipt.id { project = id }
                }
                let rows: ResearchCommand.Projects = try await ResearchCommand.run(["projects"])
                projects = rows.projects
                let id = project.isEmpty ? (projects.first?.id ?? "") : project
                if !id.isEmpty {
                    project = id
                    let data: ResearchCommand.Library = try await ResearchCommand.run(["show", id])
                    focus.formIntersection(data.sources.flatMap { $0.segments.map(\.id) })
                    library = data
                    activeEntry = data.entries.first?.id ?? ""
                }
            } catch let problem as ResearchCommand.Problem where problem.error=="confirmation_required" {
                retry=command
                retryInput=input
                replacement=problem
            } catch let problem as ResearchCommand.Problem {
                message=app.t("操作失败，请刷新并检查权限或格式 · ", "Reload and check permissions or format · ")+problem.error
            } catch {
                message = app.t("操作失败。请刷新并检查文件格式或飞书导出权限。", "Operation failed. Reload and check file format or Feishu export access.")
            }
        }
    }

    private func preflight() {
        busy = true
        login = nil
        message = ""
        readiness = app.t("工具自检中", "Checking tools")
        Task {
            defer { busy = false }
            do {
                let _: ResearchCommand.Receipt = try await ResearchCommand.run(["selftest"])
                readiness = app.t("工具可用", "Tools ready")
                if provider == "codex" {
                    login = try await ResearchCommand.run(["ready"])
                    readiness += app.t(" · 已登录", " · Signed in")
                }
                confirm = true
            } catch {
                message = app.t("检查未通过 · ", "Check failed · ") + ((error as? ResearchCommand.Problem)?.error ?? "runtime")
            }
        }
    }

    private func study() {
        guard let data = library, !studying else { return }
        job.projectID = data.id
        job.running = true
        job.finished = ""
        job.status = app.t("正在启动", "Starting")
        var args = ["study",data.id,provider,"--expected",String(data.generation),String(data.head),"--progress"]
        if limited { args += ["--calls","20"] }
        if conflicts { args.append("--conflicts") }
        if provider == "ark" && !thinking { args.append("--no-thinking") }
        if !focus.isEmpty { args += ["--focus"] + focus.sorted() }
        if let login { args += ["--account", login.pin] }
        let secret = key
        key = ""
        let label = String(data.id.prefix(6))
        job.operation = Task {
            do {
                let receipt: ResearchCommand.Receipt = try await ResearchCommand.run(args,key:secret) { event in
                    job.update(event)
                }
                job.finished = label + (receipt.status == "partial" ? app.t(" · 仅部分发布", " · Partial publication") : app.t(" · 研究已发布到本地", " · Local study complete"))
            } catch {
                let code = (error as? ResearchCommand.Problem)?.error ?? "runtime"
                let detail = [
                    "unsafe_config":app.t("Codex 配置包含不兼容的端点、遥测或外部工具","Check Codex endpoints, telemetry and external tools"),
                    "quota":app.t("额度耗尽或请求限流","Quota or rate limit"),
                    "login_required":app.t("请重新登录","Sign in again"),
                    "ark_key":app.t("请输入有效的方舟密钥","Provide a valid Ark key"),
                    "install_codex":app.t("请先安装 Codex 并登录","Install and sign in to Codex"),
                    "no_memory":app.t("没有生成有依据的新记忆，原版本未变","No grounded memories were produced. Your previous publication is unchanged."),
                    "account_changed":app.t("账号已变更，请重新确认","Confirm changed account"),
                    "model_access":app.t("当前账号无此模型权限","Check model access"),
                    "project_changed":app.t("项目授权或版本已变更","Project version or permission changed"),
                    "context_limit":app.t("上下文超限","Context limit")
                ][code] ?? code
                job.finished = label + " · " + (Task.isCancelled ? app.t("已停止", "Stopped") : detail)
            }
            job.running = false
            job.operation = nil
        }
    }

    private func read(_ chunk: String, epoch: Int) {
        let target = activeEntry, id = project
        Task {
            do {
                let row: ResearchCommand.Excerpt = try await ResearchCommand.run(["evidence",id,chunk,String(epoch)])
                if project == id && target == activeEntry && library?.epoch == epoch { excerpt = row.text }
            } catch { reload() }
        }
    }

    private func copyConfig() {
        guard let binary = Bundle.main.executableURL else { return }
        let config = ["mcpServers": ["jarvis": ["command":binary.path,
                      "args":["--connector","dreaming","serve-mcp",project]] as [String:Any]]]
        guard let data = try? JSONSerialization.data(withJSONObject:config, options:.prettyPrinted) else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(String(decoding:data,as:UTF8.self),forType:.string)
    }
}

private struct ResearchPreview: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var app: JarvisStore
    let project: String
    let epoch: Int
    let source: ResearchCommand.Library.Source
    @State private var offset = 0
    @State private var page: ResearchCommand.Preview?

    var body: some View {
        VStack(alignment: .leading) {
            HStack {
                Text(source.title).font(.headline)
                Spacer()
                Button(app.t("关闭", "Close")) { dismiss() }.keyboardShortcut(.cancelAction)
            }
            if let page, page.start == offset {
                ScrollView {
                    Text(page.text).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                }.id(offset)
                HStack {
                    Text("\(page.location) · [\(page.start), \(page.end)) / \(source.chars)").foregroundStyle(.secondary)
                    Spacer()
                    Button(app.t("上一页", "Previous")) { offset -= 6000 }.disabled(offset == 0)
                    Button(app.t("下一页", "Next")) { offset = page.end }.disabled(page.end >= source.chars)
                }
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }.frame(width: 630, height: 420).padding()
        .task(id: offset) {
            do {
                page = try await ResearchCommand.run(["preview", project, source.id, String(epoch), String(offset)])
            } catch { dismiss() }
        }
    }
}
