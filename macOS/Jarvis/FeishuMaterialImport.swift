import SwiftUI
import Darwin

struct FeishuMaterialPayload: Sendable {
    let data: Data
    let title: String
    let format: String
    let account: String
    let kind: String
    let sourceID: String
    let revision: String
}

/// Keep the selection across a round trip through Connectors. Always fetch a new
/// preview after authorization, even if the previous request was an export.
@MainActor
final class FeishuMaterialSession: ObservableObject, Identifiable {
    let id = UUID()
    let kind: String
    @Published fileprivate var instance = "feishu"
    @Published fileprivate(set) var account = ""
    @Published fileprivate var input = ""
    @Published fileprivate var query = ""
    @Published fileprivate var target = ""
    @Published fileprivate var rows: [SetupRow]?
    @Published fileprivate var cursor = ""
    private var exportFormat: String?
    var cliPurpose: String {
        Self.purpose(kind: kind, target: target, exportFormat: exportFormat)
    }

    static func purpose(kind: String, target: String, exportFormat: String?) -> String {
        if target.isEmpty { return kind == "meeting" ? "meetings" : "documents" }
        if kind == "meeting" {
            if exportFormat == "md" { return "summaryExport" }
            return exportFormat == nil ? "meeting" : "meetingExport"
        }
        let wiki = URL(string: target)?.path.hasPrefix("/wiki/") == true
        if exportFormat == nil { return wiki ? "wiki" : "document" }
        return wiki ? "wikiExport" : "export"
    }

    fileprivate func preparing(exportFormat: String?) { self.exportFormat = exportFormat }

    init(kind: String) { self.kind = kind }

    fileprivate func select(_ instance: String) {
        self.instance = instance
        account = ""
        input = ""
        query = ""
        target = ""
        rows = nil
        cursor = ""
    }
}

private struct MaterialReply: Decodable, Sendable {
    let ok: Bool
    let error, account, accountName: String?
    let rows: [SetupRow]?
    let cursor, sourceID, title, body, revision, format: String?
    let data: Data?
}

private struct MaterialRequest: Encodable, Sendable {
    let source = "feishu"
    let operation = "materials"
    let action, kind, account: String
    var query = "", cursor = "", target = "", sourceID = "", revision = "", format = ""

    func run(instance: String) async throws -> MaterialReply {
        let process = Process()
        let worker = Task.detached(priority: .userInitiated) { try execute(process, instance: instance) }
        return try await withTaskCancellationHandler {
            try await worker.value
        } onCancel: {
            worker.cancel()
            if process.isRunning { process.terminate() }
        }
    }

    private func execute(_ process: Process, instance: String) throws -> MaterialReply {
        guard let url = Bundle.main.executableURL, ConnectorRuntime.installed,
              ConnectorAccount.provider(instance) == source else { throw MaterialIssue("runtime") }
        let bytes = try JSONEncoder().encode(self)
        guard bytes.count <= 2_097_152 else { throw MaterialIssue("too_large") }
        let input = Pipe(), output = Pipe()
        process.executableURL = url
        process.arguments = ConnectorAccount.arguments(instance, "--setup")
        process.currentDirectoryURL = FileManager.default.homeDirectoryForCurrentUser
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        let writer = input.fileHandleForWriting
        _ = fcntl(writer.fileDescriptor, F_SETNOSIGPIPE, 1)
        try Task.checkCancellation()
        try process.run()
        let stop = DispatchWorkItem { if process.isRunning { process.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + 180, execute: stop)
        defer {
            stop.cancel()
            try? writer.close()
            if process.isRunning { process.terminate() }
        }
        try Task.checkCancellation()
        try writer.write(contentsOf: bytes)
        try writer.close()
        let data = try output.fileHandleForReading.readToEnd() ?? Data()
        process.waitUntilExit()
        guard process.terminationReason != .uncaughtSignal else { throw MaterialIssue("timeout") }
        let reply = try JSONDecoder().decode(MaterialReply.self, from: data)
        guard process.terminationStatus == 0 || !reply.ok else { throw MaterialIssue("runtime") }
        return reply
    }
}

private struct MaterialIssue: Error {
    let code: String
    init(_ code: String) { self.code = code }
}

private struct MaterialPreview {
    let sourceID, title, body, revision, format: String

    init(_ reply: MaterialReply) throws {
        guard let sourceID = reply.sourceID, !sourceID.isEmpty,
              let title = reply.title, !title.isEmpty,
              let revision = reply.revision, !revision.isEmpty,
              let format = reply.format, ["docx", "pdf", "md"].contains(format),
              let body = reply.body, !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { throw MaterialIssue("unsupported") }
        self.sourceID = sourceID
        self.title = title
        self.body = body
        self.revision = revision
        self.format = format
    }
}

struct FeishuMaterialImport: View {
    @EnvironmentObject private var app: JarvisStore
    @Environment(\.deskDismiss) private var dismiss
    @ObservedObject private var hub = ConnectorHub.shared
    @ObservedObject private var session: FeishuMaterialSession
    private let authorize: (String) -> Void
    private let save: (FeishuMaterialPayload) async throws -> Void

    @State private var accountName = ""
    @State private var preview: MaterialPreview?
    @State private var problem = ""
    @State private var operation: Task<Void, Never>?
    @State private var exporting = false

    init(session: FeishuMaterialSession, authorize: @escaping (String) -> Void,
         save: @escaping (FeishuMaterialPayload) async throws -> Void) {
        self.session = session
        self.authorize = authorize
        self.save = save
    }

    private func t(_ zh: String, _ en: String) -> String { app.t(zh, en) }
    private var meetings: Bool { session.kind == "meeting" }
    private var busy: Bool { operation != nil }
    private var needsAccess: Bool { ["login_required", "missing_scope", "account_changed"].contains(problem) }
    private var accounts: [ConnectorInfo] {
        hub.items.filter { $0.provider == "feishu" && ($0.id == "feishu" || $0.connected || $0.awaitingSelection) }
    }
    private var input: String { session.input.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var isLink: Bool { input.contains("://") }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                ConnectorLogo(id: "feishu", size: 36)
                Text(meetings ? t("导入飞书会议纪要", "Import Feishu meeting notes")
                              : t("导入飞书文档", "Import Feishu document")).deskFont(.title2.bold())
                Spacer()
                DeskPicker(t("账号", "Account"), selection: Binding(get: { session.instance }, set: { id in
                    guard id != session.instance else { return }
                    session.select(id)
                    accountName = ""
                    run { try await resume() }
                })) {
                    ForEach(accounts) { account in Text(account.title(app.english)).tag(account.id) }
                    if !accounts.contains(where: { $0.id == session.instance }) {
                        Text(t("账号不可用", "Account unavailable")).tag(session.instance)
                    }
                }.labelsHidden().fixedSize().disabled(busy)
            }
            if !accountName.isEmpty {
                Label(accountName, deskIcon: "person.crop.circle").foregroundStyle(.secondary).lineLimit(1)
            }
            Divider()
            Group {
                if let preview { reader(preview) }
                else if !needsAccess || (!meetings && problem != "account_changed") { browser }
                else { Spacer() }
            }.disabled(busy)
            if !problem.isEmpty {
                HStack {
                    SheetNote(message, warning: true)
                    Spacer()
                    if needsAccess || (preview == nil && ["timeout", "request_failed"].contains(problem)) {
                        Button(t("连接飞书", "Connect Feishu")) { authorize(session.instance) }
                            .buttonStyle(.deskPrimary)
                    }
                    if !needsAccess && preview == nil {
                        Button(t("重新加载", "Reload")) { run { try await resume() } }
                    }
                }.sheetInset(12).disabled(busy)
            }
            if preview != nil {
                SheetNote(t("资料仅保存到本机。在资料库确认后才会发送给模型整理。",
                            "Imports stay local until you confirm a pass in Materials."))
            }
            Divider()
            HStack {
                Button(t("取消", "Cancel")) {
                    operation?.cancel()
                    dismiss()
                }.keyboardShortcut(.cancelAction).disabled(exporting)
                if preview != nil {
                    Button(t("返回列表", "Back to list")) {
                        preview = nil
                        session.target = ""
                        problem = ""
                        if session.rows == nil { run { try await list() } }
                    }.disabled(busy)
                }
                Spacer()
                if busy {
                    ProgressView().controlSize(.small)
                    Text(exporting ? t("正在导出并保存…", "Exporting and saving…")
                                   : t("正在读取…", "Loading…")).foregroundStyle(.secondary)
                }
                if let preview {
                    Button(t("确认导入", "Confirm import")) { run(export: true) { try await export(preview) } }
                        .buttonStyle(.deskPrimary).disabled(busy || needsAccess)
                }
            }.deskSheetFooter(outerInset: DeskSurfaceStyle.contentInset)
        }
        .padding(DeskSurfaceStyle.contentInset).sheetBounds(width: 690, height: 560)
        .interactiveDismissDisabled(exporting)
        .onAppear { run { try await resume() } }
        .onDisappear { operation?.cancel() }
    }

    private var browser: some View {
        VStack(alignment: .leading, spacing: 10) {
            if !meetings {
                HStack {
                    TextField(t("搜索文档或粘贴飞书 Docx / Wiki 链接", "Search documents or paste a Feishu Docx / Wiki link"),
                              text: $session.input).textFieldStyle(.desk).onSubmit(submit)
                        .deskSearchRegion()
                    Button(isLink ? t("预览", "Preview") : t("搜索", "Search"), action: submit)
                }
            }
            HStack {
                Text(meetings ? t("最近 7 天的会议", "Meetings in the last 7 days")
                     : session.query.isEmpty ? t("最近文档", "Recent documents")
                     : t("搜索结果 · ", "Results for ") + session.query).deskFont(.headline).lineLimit(1)
                Spacer()
                Button(meetings ? t("刷新", "Refresh") : t("查看最近文档", "Show recent")) {
                    session.input = ""
                    session.query = ""
                    run { try await list() }
                }.deskButtonCursors(.link)
            }
            DeskScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(session.rows ?? []) { row in
                        Button { open(row.id) } label: {
                            HStack(spacing: 10) {
                                Image(deskIcon: meetings ? "video" : "doc.text").foregroundStyle(.secondary)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(verbatim: row.title).lineLimit(2)
                                    if !row.detail.isEmpty {
                                        Text(verbatim: row.detail).deskFont(.caption).foregroundStyle(.secondary).lineLimit(1)
                                    }
                                }
                                Spacer()
                                Image(deskIcon: "chevron.right").foregroundStyle(.secondary)
                            }.padding(.vertical, 10).contentShape(Rectangle())
                        }.deskButtonCursors(.plain)
                        Divider()
                    }
                    if !session.cursor.isEmpty {
                        Button(t("加载更多", "Load more")) { run { try await list(more: true) } }.padding(.top, 12)
                    } else if session.rows?.isEmpty == true {
                        Text(meetings ? t("最近 7 天没有可用会议", "No meetings available in the last 7 days")
                             : t("没有找到文档，可直接粘贴链接预览", "No documents found. Paste a link to preview."))
                            .foregroundStyle(.secondary).padding()
                    }
                }
            }.deskScrollGutters(10).sheetInset(10)
        }
    }

    private func reader(_ item: MaterialPreview) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(verbatim: item.title).deskFont(.headline).lineLimit(2)
                Spacer()
                Text(item.format.uppercased()).deskFont(.caption.bold()).foregroundStyle(.secondary)
            }
            if meetings && item.format == "md" {
                SheetNote(t("这是会议摘要。导入后可能替换此前导入的同一场会议的完整纪要。",
                            "This is a summary. Importing it may replace the full notes previously imported for this meeting."),
                          warning: true)
            }
            DeskScrollView {
                Text(verbatim: item.body).lineSpacing(4).deskSelectableText()
                    .frame(maxWidth: .infinity, alignment: .leading)
            }.deskScrollGutters(14).sheetInset()
        }
    }

    private func submit() {
        if isLink { open(input) }
        else if input.unicodeScalars.count > 30 { problem = "query_too_long" }
        else {
            session.query = input
            run { try await list() }
        }
    }

    private func open(_ target: String) {
        session.target = target
        run { try await loadPreview() }
    }

    private func run(export: Bool = false, _ work: @escaping @MainActor () async throws -> Void) {
        guard !busy else { return }
        problem = ""
        exporting = export
        operation = Task { @MainActor in
            defer { exporting = false; operation = nil }
            do { try await work() }
            catch {
                guard !Task.isCancelled else { return }
                problem = (error as? MaterialIssue)?.code ?? "request_failed"
                if needsAccess || problem == "changed" { preview = nil }
                if problem == "account_changed" { accountName = ""; session.rows = nil; session.cursor = "" }
                if preview == nil && ["invalid_link", "no_notes", "unsupported", "permission_denied"].contains(problem) {
                    session.target = ""
                }
            }
        }
    }

    private func request(_ action: String, cursor: String = "", item: MaterialPreview? = nil) async throws -> MaterialReply {
        session.preparing(exportFormat: item?.format)
        let instance = session.instance
        let request = MaterialRequest(action: action, kind: session.kind, account: session.account,
                                      query: action == "documents" ? session.query : "", cursor: cursor,
                                      target: action == "preview" || action == "export" ? session.target : "",
                                      sourceID: item?.sourceID ?? "", revision: item?.revision ?? "", format: item?.format ?? "")
        let reply = try await request.run(instance: instance)
        try Task.checkCancellation()
        guard instance == session.instance else { throw MaterialIssue("account_changed") }
        if let identity = reply.account, !identity.isEmpty {
            guard session.account.isEmpty || session.account == identity else { throw MaterialIssue("account_changed") }
            session.account = identity
            if let name = reply.accountName, !name.isEmpty { accountName = name }
        } else if reply.ok { throw MaterialIssue("account_changed") }
        guard reply.ok else { throw MaterialIssue(reply.error ?? "request_failed") }
        return reply
    }

    private func resume() async throws {
        preview = nil
        _ = try await request("status")
        if session.target.isEmpty { try await list() }
        else { try await loadPreview() }
    }

    private func list(more: Bool = false) async throws {
        session.target = ""
        if !more { session.rows = nil; session.cursor = "" }
        let page = try await request(meetings ? "meetings" : "documents", cursor: session.cursor)
        var rows = session.rows ?? []
        var ids = Set(rows.map(\.id))
        rows.append(contentsOf: (page.rows ?? []).filter { !$0.id.isEmpty && ids.insert($0.id).inserted })
        session.rows = rows
        session.cursor = page.cursor == session.cursor ? "" : page.cursor ?? ""
    }

    private func loadPreview() async throws {
        preview = try MaterialPreview(await request("preview"))
    }

    private func export(_ item: MaterialPreview) async throws {
        let result = try await request("export", item: item)
        guard result.sourceID == item.sourceID, result.revision == item.revision, result.format == item.format,
              result.title == item.title else { throw MaterialIssue("changed") }
        guard let data = result.data, !data.isEmpty else { throw MaterialIssue("request_failed") }
        do {
            try await save(FeishuMaterialPayload(data: data, title: item.title, format: item.format,
                                                account: session.account, kind: session.kind,
                                                sourceID: item.sourceID, revision: item.revision))
            dismiss()
        } catch { throw MaterialIssue("save_failed") }
    }

    private var message: String {
        switch problem {
        case "login_required": return t("请在飞书连接器中登录。", "Sign in through the Feishu connector.")
        case "missing_scope": return t("请在飞书连接器中补充资料访问权限。", "Grant the missing permissions in the Feishu connector.")
        case "account_changed": return t("飞书账号已变更。请切回原账号，或关闭后重新导入。", "The account changed. Restore the original account or close and restart this import.")
        case "export_forbidden": return t("文档禁止导出，请向所有者申请导出权限。", "Export is restricted. Ask the owner for export permission.")
        case "permission_denied": return t("当前账号无权读取此内容，请向所有者申请访问。", "This account cannot read this content. Ask the owner for access.")
        case "changed": return t("内容已更新，请重新预览后再导入。", "The content changed. Reload the preview before importing.")
        case "invalid_link": return t("请粘贴有效的飞书 Docx 或 Wiki 链接。", "Paste a valid Feishu Docx or Wiki link.")
        case "query_too_long": return t("搜索词不能超过 30 个字符。", "Limit the search to 30 characters.")
        case "no_notes": return t("这场会议暂无可用纪要或摘要。", "No notes or summary are available for this meeting.")
        case "too_large": return t("内容超出导入大小限制。", "The content exceeds the import size limit.")
        case "unsupported": return t("暂不支持预览此内容。", "This content cannot be previewed.")
        case "timeout": return t("飞书请求超时，请重试。", "The Feishu request timed out. Try again.")
        case "rate_limited": return t("飞书请求过于频繁，请稍后重试。", "Too many requests. Try again later.")
        case "runtime": return t("飞书连接器运行环境不可用。", "The Feishu connector runtime is unavailable.")
        case "save_failed": return t("保存失败，请检查目标目录后重试。", "Could not save. Check the destination folder and try again.")
        default: return t("飞书请求失败，请稍后重试。", "Feishu request failed. Please try again.")
        }
    }
}
