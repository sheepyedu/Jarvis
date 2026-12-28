import Darwin
import SwiftUI
import UniformTypeIdentifiers

enum WeChatQuery {
    struct Hit: Decodable, Sendable {
        let time: Int
        let chat, sender, body: String
        let mine: Bool?
    }

    enum Failure: String, Error {
        case invalid_archive
        case invalid_query, not_installed, unsafe_reader, unavailable, permission_denied, stale_credentials
        case timeout, sync_failed, invalid_response, busy, storage_error

        func hint(_ en: Bool) -> String {
            switch self {
            case .invalid_archive:
                en
                    ? "Choose a readable WeChat ChatLab JSON file (up to 32 MiB). Check platform and timestamps in seconds."
                    : "请选择可读的微信 ChatLab JSON（最大 32 MiB），检查平台字段和秒级时间戳。"
            case .invalid_query:
                en ? "Enter 1–120 characters on one line." : "请在一行内输入 1 至 120 个字符。"
            case .not_installed:
                en ? "Check the local WeChat reader installation." : "请检查本机微信读取工具是否安装完整。"
            case .unsafe_reader:
                en ? "The reader did not pass the read-only check." : "读取工具未通过只读检查，已停止搜索。"
            case .permission_denied:
                if WeChatRefresh.installed {
                    en
                        ? "Only Oddot WeChat needs access. You can still search the existing snapshot."
                        : "请检查 Oddot WeChat 助手的读取权限。仍可搜索已有快照。"
                } else {
                    en ? "Check local file permissions before retrying." : "无法访问本机数据，请先检查读取权限。"
                }
            case .stale_credentials:
                en ? "The reader needs a new authorization. See the guide." : "本机读取授权已失效，请查看连接指南。"
            case .timeout:
                en ? "The search timed out. Please try again later." : "搜索超时，请稍后再试。"
            case .busy:
                en ? "Wait for the current sync to finish." : "微信正在同步，请稍后再试。"
            case .storage_error:
                en ? "Check available disk space and folder permissions." : "请检查磁盘空间和目录权限。"
            case .sync_failed:
                en ? "WeChat refresh failed. You can still search the existing snapshot." : "微信快照刷新失败，可搜索已有快照。"
            case .unavailable, .invalid_response:
                en ? "Local search failed. Check WeChat sync in Connectors." : "搜索失败，请在连接器里检查微信同步状态。"
            }
        }
    }

    private struct Archive: Decodable {
        struct Header: Decodable { let version: String }
        struct Meta: Decodable {
            let platform: String
            let name, ownerId: String?
        }
        struct Message: Decodable {
            let sender, accountName: String
            let timestamp, type: Int
            let content: String?
        }
        let chatlab: Header
        let meta: Meta
        let messages: [Message]
    }

    /// Offline mode never contacts an external reader, including on parse failure.
    static func searchArchive(_ file: URL, keyword term: String) throws -> [Hit] {
        guard let term = keyword(term) else { throw Failure.invalid_query }
        guard file.pathExtension.lowercased() == "json",
            let data = try? LocalConnector.read(file, max: 32 * 1024 * 1024),
            let archive = try? JSONDecoder().decode(Archive.self, from: data),
            !archive.chatlab.version.isEmpty, !archive.messages.isEmpty,
            ["wechat", "weixin", "微信"].contains(archive.meta.platform.lowercased())
        else { throw Failure.invalid_archive }
        var results: [Hit] = []
        for entry in archive.messages {
            try Task.checkCancellation()
            guard !entry.sender.isEmpty, (1..<10_000_000_000).contains(entry.timestamp) else {
                throw Failure.invalid_archive
            }
            guard results.count < 10, let text = entry.content,
                let match = text.range(of: term, options: .caseInsensitive)
            else { continue }
            let start = text.index(match.lowerBound, offsetBy: -60, limitedBy: text.startIndex) ?? text.startIndex
            let owner = archive.meta.ownerId ?? ""
            results.append(
                Hit(
                    time: entry.timestamp, chat: String((archive.meta.name ?? "").prefix(64)),
                    sender: String(entry.accountName.prefix(64)), body: String(text[start...].prefix(240)),
                    mine: owner.isEmpty ? nil : owner == entry.sender))
        }
        return results
    }

    private struct Reply: Decodable {
        let ok: Bool
        let rows: [Hit]?
        let error: String?
    }

    static func keyword(_ input: String) -> String? {
        let term = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...120).contains(term.unicodeScalars.count),
            !term.unicodeScalars.contains(where: { $0.properties.generalCategory == .control }),
            term.rangeOfCharacter(from: .newlines) == nil
        else { return nil }
        return term
    }

    static func decode(_ data: Data, status: Int32) throws -> [Hit] {
        guard let reply = try? JSONDecoder().decode(Reply.self, from: data) else { throw Failure.invalid_response }
        guard reply.ok, status == 0 else { throw Failure(rawValue: reply.error ?? "") ?? .unavailable }
        guard let rows = reply.rows, rows.count <= 10,
            rows.allSatisfy({
                (1..<10_000_000_000).contains($0.time) && $0.chat.unicodeScalars.count <= 64
                    && $0.sender.unicodeScalars.count <= 64 && (1...240).contains($0.body.unicodeScalars.count)
            })
        else { throw Failure.invalid_response }
        return rows
    }

    /// Only the Oddot bridge receives the keyword, via stdin. Never interpret reader output as markup or commands.
    static func configure(_ task: Process, operation: String, cached: Bool = false) -> Bool {
        guard ["search", "sync"].contains(operation),
            let adapter = Bundle.main.url(forResource: "wechat_local", withExtension: "py")
        else { return false }
        let home = FileManager.default.homeDirectoryForCurrentUser
        let env = ProcessInfo.processInfo.environment
        let candidates: [URL] = [
            env["ODDOT_WECHAT_PYTHON"].map { URL(fileURLWithPath: $0) },
            home.appendingPathComponent(".local/share/oddot-wechat-bridge/venv/bin/python"),
            home.appendingPathComponent(".local/bin/local-wx-core").resolvingSymlinksInPath()
                .deletingLastPathComponent().appendingPathComponent("python"),
            home.appendingPathComponent(".local/bin/wechat-mcp").resolvingSymlinksInPath()
                .deletingLastPathComponent().appendingPathComponent("python"),
        ].compactMap { $0 }
        let python =
            candidates.first { FileManager.default.isExecutableFile(atPath: $0.path) }
            ?? URL(fileURLWithPath: "/usr/bin/python3")
        task.currentDirectoryURL = home
        task.executableURL = python
        task.arguments = ["-I", "-B", "-S", adapter.path, operation] + (cached ? ["--cached"] : [])
        return true
    }

    static func search(_ input: String, project: URL, cached: Bool = false, timeout: Duration = .seconds(70))
        async throws -> [Hit]
    {
        try Task.checkCancellation()
        guard let query = keyword(input) else { throw Failure.invalid_query }
        var cached = cached
        if !cached && WeChatRefresh.installed {
            try await WeChatRefresh.sync()
            try Task.checkCancellation()
            cached = true
        }
        func searchSnapshot() async throws -> [Hit] {
            let worker = Task.detached(priority: .userInitiated) {
                try WeChatSnapshot.searchLocal(query, root: ConnectorBridge.home)
            }
            return try await withTaskCancellationHandler {
                try await worker.value
            } onCancel: {
                worker.cancel()
            }
        }
        if cached { return try await searchSnapshot() }
        let child = Process()
        // The reader limits global hits before returning them. When scoped,
        // refresh only and run the actual search against allowed tables.
        let scope = try WeChatImportScope.load(ConnectorBridge.home)
        let scoped = scope != WeChatImportScope()
        if !configure(child, operation: scoped ? "sync" : "search") {
            #if ODDOT_MEMORY_TEST || ODDOT_PREVIEW || DEBUG
            guard Bundle.main.bundleIdentifier != "local.oddot.desktop" else { throw Failure.not_installed }
            let directory = project.appendingPathComponent("connectors")
            child.currentDirectoryURL = directory
            child.executableURL = directory.appendingPathComponent(".venv/bin/oddot-connect")
            child.arguments = scoped ? ["wechat", "sync"] : ["wechat", "search", "--stdin", "--limit", "10"]
            #else
            throw Failure.not_installed
            #endif
        }
        child.environment = [
            "PATH": "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin", "LC_ALL": "en_US.UTF-8",
            "HOME": FileManager.default.homeDirectoryForCurrentUser.path,
        ]
        let stdin = Pipe()
        let stdout = Pipe()
        child.standardInput = stdin
        child.standardOutput = stdout
        child.standardError = FileHandle.nullDevice
        let writer = stdin.fileHandleForWriting
        let reader = stdout.fileHandleForReading
        defer {
            try? writer.close()
            try? reader.close()
            if child.isRunning { child.terminate() }
        }
        // Keep cancellation responsive even if a reader holds stdout open without writing.
        let fd = reader.fileDescriptor
        guard fcntl(writer.fileDescriptor, F_SETNOSIGPIPE, 1) == 0,
            fcntl(fd, F_SETFL, O_NONBLOCK) == 0
        else { throw Failure.unavailable }
        do { try child.run() } catch { throw Failure.not_installed }
        if !scoped { try writer.write(contentsOf: Data(query.utf8)) }
        try writer.close()
        let deadline = ContinuousClock.now + timeout
        var buffer = [UInt8](repeating: 0, count: 8192)
        var data = Data()
        while true {
            try Task.checkCancellation()
            guard ContinuousClock.now < deadline else { throw Failure.timeout }
            let count = read(fd, &buffer, buffer.count)
            if count > 0 {
                guard data.count + count <= 65_536 else { throw Failure.invalid_response }
                data.append(buffer, count: count)
            } else {
                if count == 0, !child.isRunning { break }
                if count < 0, errno != EAGAIN, errno != EINTR { throw Failure.unavailable }
                try await Task.sleep(for: .milliseconds(50))
            }
        }
        guard try WeChatImportScope.load(ConnectorBridge.home) == scope else { throw Failure.unavailable }
        if scoped {
            let reply = try JSONDecoder().decode(Reply.self, from: data)
            guard reply.ok, child.terminationStatus == 0 else {
                throw Failure(rawValue: reply.error ?? "") ?? .sync_failed
            }
            return try await searchSnapshot()
        }
        return try decode(data, status: child.terminationStatus)
    }
}

struct WeChatSearch: View {
    @EnvironmentObject private var app: OddotStore
    @Environment(\.dismiss) private var dismiss
    @FocusState private var focused: Bool
    @State private var query = ""
    @State private var cached = true
    @State private var archiveURL: URL?
    @ObservedObject private var hub = ConnectorHub.shared
    private var snapshotStamp: String {
        let state = hub.items.first { $0.id == "wechat" }
        let stamp = state?.lastSync?.formatted(date: .abbreviated, time: .shortened) ?? "—"
        if let latest = state?.wechatLatest, state?.wechatDreaming == true {
            return stamp + " · " + app.t("快照最新文字 ", "Latest text ")
                + latest.formatted(date: .abbreviated, time: .shortened)
        }
        return stamp
    }
    @State private var matches: [WeChatQuery.Hit]?
    @State private var problem: WeChatQuery.Failure?
    @State private var running: Task<Void, Never>?

    init() {}

    #if ODDOT_PREVIEW
        init(keyword: String, hits: [WeChatQuery.Hit]) {
            _query = State(initialValue: keyword)
            _matches = State(initialValue: hits)
        }
    #endif

    private var term: String? { WeChatQuery.keyword(query) }
    private var searchText: Binding<String> {
        Binding(
            get: { query },
            set: { value in
                guard running == nil, query != value else { return }
                query = value
                matches = nil
                problem = nil
            })
    }

    private func chooseArchive() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.message = app.t(
            "选择 ChatLab 微信 JSON 文件。只在搜索时读取本机文件。",
            "Choose a WeChat ChatLab JSON file. Only read locally when you search.")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        stop()
        archiveURL = url
        cached = true
        focused = true
    }

    private func start() {
        guard let term, running == nil,
            hub.items.contains(where: { $0.id == "wechat" && $0.selected && $0.wechatPackage != nil })
        else { return }
        problem = nil
        matches = nil
        focused = false
        running = Task {
            do {
                let results: [WeChatQuery.Hit]
                if let file = archiveURL {
                    let worker = Task.detached(priority: .userInitiated) {
                        try WeChatQuery.searchArchive(file, keyword: term)
                    }
                    results = try await withTaskCancellationHandler {
                        try await worker.value
                    } onCancel: {
                        worker.cancel()
                    }
                } else {
                    results = try await WeChatQuery.search(term, project: app.projectRoot, cached: cached)
                }
                guard !Task.isCancelled else { return }
                guard hub.items.contains(where: { $0.id == "wechat" && $0.selected && $0.wechatPackage != nil })
                else {
                    stop()
                    return
                }
                matches = results
            } catch {
                guard !Task.isCancelled else { return }
                problem = error as? WeChatQuery.Failure ?? .unavailable
            }
            running = nil
            if archiveURL == nil { ConnectorHub.shared.refresh() }
        }
    }

    private func stop() {
        running?.cancel()
        running = nil
        matches = nil
        problem = nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                ConnectorLogo(id: "wechat", size: 40)
                VStack(alignment: .leading, spacing: 3) {
                    Text(app.t("搜索微信", "Search WeChat")).font(.system(size: 20, weight: .semibold))
                    Text(app.t("上次同步 \(snapshotStamp) · 最多 10 条", "Last sync \(snapshotStamp) · Up to 10 results"))
                        .font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                Button(app.t("选择归档", "Choose archive"), action: chooseArchive)
                    .buttonStyle(QuietPill(compact: true)).disabled(running != nil)
            }
            HStack {
                if let file = archiveURL {
                    Label(file.lastPathComponent, systemImage: "doc.text").lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Button(app.t("返回快照", "Use snapshot")) {
                        stop()
                        archiveURL = nil
                        cached = true
                    }.buttonStyle(QuietPill(compact: true))
                } else {
                    Picker(app.t("搜索方式", "Search mode"), selection: $cached) {
                        Text(app.t("已有快照", "Snapshot")).tag(true)
                        Text(app.t("刷新后搜索", "Refresh first")).tag(false)
                    }.labelsHidden().pickerStyle(.segmented).fixedSize()
                        .onChange(of: cached) { _, _ in
                            matches = nil
                            problem = nil
                        }
                    Spacer()
                }
            }.disabled(running != nil)
            HStack(spacing: 10) {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField(app.t("输入消息关键词", "Enter a message keyword"), text: searchText)
                        .textFieldStyle(.plain).focused($focused).autocorrectionDisabled().privacySensitive()
                        .onSubmit(start).disabled(running != nil)
                    if !query.isEmpty && running == nil {
                        Button {
                            searchText.wrappedValue = ""
                            focused = true
                        } label: {
                            Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                        }.buttonStyle(.plain).accessibilityLabel(app.t("清空搜索", "Clear search"))
                    }
                }.padding(.horizontal, 13).frame(height: 36)
                    .background(Aizuri.well, in: .rect(cornerRadius: Aizuri.smallRadius))
                if running != nil {
                    Button(app.t("取消", "Cancel"), action: stop).buttonStyle(QuietPill())
                } else {
                    Button(app.t("搜索", "Search"), action: start)
                        .buttonStyle(QuietPill()).disabled(term == nil)
                }
            }.controlSize(.large)
            content.frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider()
            HStack {
                Text(
                    app.t(
                        "奇异点不保存搜索记录或结果，也不会将其发送给 AI。",
                        "Oddot does not save searches or results or send them to AI.")
                )
                .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button(app.t("完成", "Done")) { dismiss() }.buttonStyle(QuietPill(compact: true))
                    .keyboardShortcut(.cancelAction)
            }
        }.padding(24).frame(width: 590, height: 510).tint(app.accent)
            .onAppear {
                focused = matches == nil
                if matches == nil, hub.items.first(where: { $0.id == "wechat" })?.issue == true { cached = true }
            }
            .onDisappear {
                stop()
                query = ""
                archiveURL = nil
            }
    }

    @ViewBuilder private var content: some View {
        if running != nil {
            VStack(spacing: 12) {
                ProgressView().controlSize(.small)
                Text(
                    archiveURL != nil
                        ? app.t("正在搜索所选文件…", "Searching file…")
                        : cached
                            ? app.t("正在搜索本机快照…", "Searching the snapshot…")
                            : app.t("正在同步并搜索…", "Syncing and searching…")
                ).foregroundStyle(.secondary)
            }
        } else if let problem {
            VStack(spacing: 16) {
                placeholder("exclamationmark.circle", problem.hint(app.english))
                if !cached && [.permission_denied, .sync_failed, .timeout, .stale_credentials].contains(problem) {
                    Button(app.t("改搜已有快照", "Search last snapshot")) {
                        cached = true
                        start()
                    }.buttonStyle(QuietPill())
                }
            }
        } else if let matches, !matches.isEmpty {
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(matches.indices, id: \.self) { index in
                        if index > 0 { Divider() }
                        result(matches[index])
                    }
                }.padding(.trailing, 8).textSelection(.enabled).privacySensitive()
            }
        } else if matches != nil {
            placeholder("magnifyingglass", app.t("未找到匹配消息，试试更短的关键词。", "No matches. Try a shorter keyword."))
        } else if !query.isEmpty && term == nil {
            placeholder("character.cursor.ibeam", WeChatQuery.Failure.invalid_query.hint(app.english))
        } else {
            placeholder(
                "bubble.left.and.text.bubble.right", app.t("在本机微信会话中搜索", "Search your local WeChat conversations"))
        }
    }

    private func placeholder(_ symbol: String, _ text: String) -> some View {
        VStack(spacing: 14) {
            Image(systemName: symbol).font(.system(size: 31, weight: .light))
            Text(text).multilineTextAlignment(.center)
        }.foregroundStyle(.secondary)
    }

    private func result(_ hit: WeChatQuery.Hit) -> some View {
        var text = AttributedString(hit.body)
        let chat = hit.chat.isEmpty ? app.t("未命名会话", "Unnamed chat") : hit.chat
        let sender = hit.sender.isEmpty ? app.t("未知发言人", "Unknown sender") : hit.sender
        if let term, let range = text.range(of: term, options: .caseInsensitive) {
            text[range].backgroundColor = app.accent.opacity(0.2)
        }
        return VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 7) {
                Text(verbatim: chat).font(.system(size: 13, weight: .semibold))
                if hit.mine == true || sender != chat {
                    Text("·").foregroundStyle(.tertiary)
                    Text(verbatim: hit.mine == true ? app.t("我", "Me") : sender).foregroundStyle(.secondary)
                }
                Spacer(minLength: 6)
                Text(
                    Date(timeIntervalSince1970: Double(hit.time)).formatted(
                        Date.FormatStyle().year().month(.abbreviated).day().hour().minute().locale(app.locale))
                )
                .font(.caption).monospacedDigit().foregroundStyle(.secondary).fixedSize()
            }.lineLimit(1)
            Text(text).lineSpacing(3).fixedSize(horizontal: false, vertical: true)
        }.padding(.vertical, 13)
    }
}
