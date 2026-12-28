import SwiftUI

struct WeChatScopeControl: View {
    @EnvironmentObject private var app: OddotStore
    @State private var editing = false
    let root: URL
    let exportPath: String?
    let scope: WeChatImportScope?
    let save: (WeChatImportScope) throws -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label(app.t("导入范围", "Import scope"), systemImage: "line.3.horizontal.decrease.circle")
                    .font(.headline)
                Spacer()
                Text(scope?.summary(app.english) ?? app.t("范围损坏，已停止读取", "Invalid scope. Reading paused."))
                    .font(.callout).foregroundStyle(Aizuri.secondary)
                Button(app.t("选择会话", "Choose chats")) { editing = true }
                    .buttonStyle(QuietPill(compact: true)).disabled(exportPath == "")
                    .accessibilityIdentifier("wechat.scope.edit")
            }
            Text(exportPath == nil
                ? app.t("保存后，快照搜索、整理与复盘只读取范围内的会话。外部工具仍会更新原始快照，已有记忆保留。",
                        "Applies to snapshot search, Dreaming and review. The external reader still refreshes the full snapshot. Existing memories stay.")
                : app.t("选好文件后可调整范围。同步成功后替换本机缓存，定时同步沿用此范围。原文件和已有记忆保留。",
                        "Choose a file first. A successful sync replaces the cache and saves this scope for scheduled syncs. Source files and memories stay."))
                .font(.caption).foregroundStyle(Aizuri.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .sheetInset()
        .sheet(isPresented: $editing) {
            WeChatScopeSheet(root: root, exportPath: exportPath, initial: scope ?? .init(mode: .allow), save: save)
        }
    }
}

struct WeChatScopeSheet: View {
    @EnvironmentObject private var app: OddotStore
    @Environment(\.dismiss) private var dismiss
    let root: URL
    let exportPath: String?
    let save: (WeChatImportScope) throws -> Void
    @State private var draft: WeChatImportScope
    @State private var chats = [WeChatConversation]()
    @State private var unlisted = [String]()
    @State private var loading = true
    @State private var failed = false
    @State private var saveFailed = false
    @State private var query = ""
    @State private var selectedOnly = false
    @State private var lists = [WeChatImportScope.Mode: Set<String>]()

    init(root: URL, exportPath: String?, initial: WeChatImportScope, save: @escaping (WeChatImportScope) throws -> Void) {
        self.root = root
        self.exportPath = exportPath
        self.save = save
        _draft = State(initialValue: initial)
    }

    private func load() async {
        let task = Task.detached(priority: .userInitiated) { [root, exportPath] in
            let values: [WeChatConversation]
            if let exportPath {
                values = try ExtraSource.wechatConversations(path: exportPath)
            } else {
                values = try WeChatSnapshot.conversations(root: root)
            }
            return values.sorted {
                $0.name == $1.name ? $0.id < $1.id : $0.name.localizedStandardCompare($1.name) == .orderedAscending
            }
        }
        do {
            let values = try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
            guard !Task.isCancelled else { return }
            chats = values
            unlisted = draft.peers.subtracting(values.map(\.id)).sorted()
        } catch {
            failed = true
        }
        loading = false
    }

    private var mode: Binding<WeChatImportScope.Mode> {
        Binding(get: { draft.mode }, set: { next in
            lists[draft.mode] = draft.peers
            draft.mode = next
            draft.peers = lists[next] ?? []
            unlisted = draft.peers.subtracting(chats.map(\.id)).sorted()
            selectedOnly = false
        })
    }

    private var description: String {
        switch draft.mode {
        case .all: app.t("导入所选类型的全部会话，含以后新增的会话。", "Include all chats of the selected types, including new ones.")
        case .allow: app.t("只导入勾选的会话。白名单为空时不导入任何消息。", "Only include checked chats. An empty allowlist imports nothing.")
        case .deny: app.t("排除勾选的会话。所选类型的其他会话和新增会话都会导入。", "Exclude checked chats. Include all other chats of the selected types, including new ones.")
        }
    }

    private var visible: [WeChatConversation] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return chats.filter { row in
            (!selectedOnly || draft.peers.contains(row.id)) &&
            (term.isEmpty || row.name.localizedCaseInsensitiveContains(term) || row.id.localizedCaseInsensitiveContains(term))
        }
    }

    @ViewBuilder private func row(_ chat: WeChatConversation) -> some View {
        let checked = Binding(get: { draft.peers.contains(chat.id) }, set: { enabled in
            if enabled { draft.peers.insert(chat.id) } else { draft.peers.remove(chat.id) }
        })
        let type = switch chat.kind {
        case .direct: app.t("私聊", "Direct")
        case .group: app.t("群聊", "Group")
        case .unknown: app.t("类型未知", "Unknown")
        }
        let included = draft.includes(chat.id, kind: chat.kind)
        let label = HStack(spacing: 10) {
            Image(systemName: chat.kind == .group ? "person.2" : chat.kind == .direct ? "person" : "bubble.left")
                .frame(width: 20).foregroundStyle(Aizuri.secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: chat.name).lineLimit(1)
                let detail = chat.id.hasPrefix("name:") ? app.t("按名称匹配", "By name")
                    : String(chat.id.dropFirst(chat.id.hasPrefix("id:") ? 3 : 0))
                Text(verbatim: type + " · " + detail).font(.caption).foregroundStyle(Aizuri.secondary)
                    .lineLimit(1).truncationMode(.middle)
            }
            Spacer()
            Text(included ? app.t("导入", "Included") : app.t("跳过", "Skipped"))
                .font(.caption).foregroundStyle(included ? Aizuri.accent : Aizuri.secondary)
        }
        .padding(.vertical, 5).contentShape(Rectangle())
        if draft.mode == .all {
            label
        } else {
            Toggle(isOn: checked) { label }.toggleStyle(.checkbox)
        }
    }

    @ViewBuilder private var list: some View {
        if loading {
            ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if failed {
            Text(exportPath == nil
                 ? app.t("暂时读不到会话。可先保存空白名单，再同步快照并回来选择。", "No chat list available. Save an empty allowlist, sync the snapshot, then return to choose chats.")
                 : app.t("无法读取会话，请检查文件格式和读取权限。", "Could not list chats. Check file format and permissions."))
                .foregroundStyle(Aizuri.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            let rows = visible
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(rows) { chat in
                        row(chat)
                        Divider()
                    }
                }
            }
            .overlay {
                if rows.isEmpty {
                    Text(app.t("没有匹配的会话", "No matching chats")).foregroundStyle(Aizuri.secondary)
                }
            }
            .privacySensitive()
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SheetHeading(app.t("微信导入范围", "WeChat import scope"), "bubble.left.and.bubble.right")
            HStack(spacing: 16) {
                Toggle(app.t("私聊", "Direct"), isOn: $draft.direct)
                Toggle(app.t("群聊", "Groups"), isOn: $draft.group)
                Spacer()
                Picker(app.t("名单模式", "List mode"), selection: mode) {
                    Text(app.t("全部", "All")).tag(WeChatImportScope.Mode.all)
                    Text(app.t("白名单", "Allowlist")).tag(WeChatImportScope.Mode.allow)
                    Text(app.t("黑名单", "Blocklist")).tag(WeChatImportScope.Mode.deny)
                }.labelsHidden().pickerStyle(.segmented).frame(maxWidth: 300)
            }.toggleStyle(.checkbox)
            Text(description).font(.callout).foregroundStyle(Aizuri.secondary)
            HStack {
                TextField(app.t("搜索联系人、群名或 ID", "Find a contact, group or ID"), text: $query)
                    .insetField().privacySensitive()
                if draft.mode != .all {
                    Toggle(app.t("已选 \(draft.peers.count)", "Selected (\(draft.peers.count))"), isOn: $selectedOnly)
                        .toggleStyle(.checkbox)
                    Button(app.t("清空", "Clear")) {
                        draft.peers.removeAll()
                        unlisted = []
                        selectedOnly = false
                    }.disabled(draft.peers.isEmpty)
                }
            }
            list.sheetInset(10)
            if !unlisted.isEmpty {
                HStack {
                    Text(app.t("保留了 \(unlisted.count) 个本次未出现的会话。", "Keeping \(unlisted.count) chats missing from this source."))
                    Button(app.t("移除这些会话", "Remove missing")) {
                        draft.peers.subtract(unlisted)
                        unlisted = []
                    }
                }.font(.caption)
            }
            if exportPath != nil {
                Text(app.t("缺少 ID 时按名称匹配，同名会话一起处理。类型未知的会话仅在私聊、群聊都勾选时参与筛选。",
                           "Without IDs, identical names are treated as one chat. Unknown types require both Direct and Groups."))
                    .font(.caption).foregroundStyle(Aizuri.secondary).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                if saveFailed {
                    Text(app.t("保存失败，请检查目录权限。", "Could not save. Check permissions.")).foregroundStyle(.orange)
                } else if !loading && !failed {
                    let count = chats.filter { draft.includes($0.id, kind: $0.kind) }.count
                    Text(app.t("将导入 \(count) / \(chats.count) 个会话", "Including \(count) of \(chats.count) chats"))
                        .monospacedDigit().font(.callout)
                }
                Spacer()
                Button(app.t("取消", "Cancel")) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(exportPath == nil ? app.t("保存范围", "Save scope") : app.t("使用此范围", "Use scope")) {
                    do {
                        try save(draft)
                        dismiss()
                    } catch { saveFailed = true }
                }.buttonStyle(SheetPrimary()).keyboardShortcut(.defaultAction)
                    .disabled(loading || (failed && exportPath != nil) || (!draft.direct && !draft.group))
            }.sheetControls()
        }.padding(22).sheetBounds(width: 630, height: 575).sheetTint()
            .task { await load() }
    }
}
