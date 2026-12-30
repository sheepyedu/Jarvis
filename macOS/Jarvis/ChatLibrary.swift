import SwiftUI

// Folders describe local navigation only. Never change a collaboration group or workspace.
struct ChatFolder: Codable, Identifiable, Equatable {
    enum Member: Codable, Hashable { case home(UUID), work(UUID) }
    var id = UUID()
    var name: String
    var members: Set<Member> = []
}

extension RecentConversation {
    var member: ChatFolder.Member {
        switch self {
        case .home(let chat): .home(chat.id)
        case .work(let item): .work(item.id)
        }
    }
}

extension PersonalDesk {
    mutating func fileChat(_ member: ChatFolder.Member, in folder: UUID?) {
        guard var folders = chatFolders, folder == nil || folders.contains(where: { $0.id == folder }) else { return }
        for i in folders.indices {
            if folders[i].id == folder { folders[i].members.insert(member) }
            else { folders[i].members.remove(member) }
        }
        chatFolders = folders
    }
}

extension JarvisStore {
    func fileChat(_ member: ChatFolder.Member, in folder: UUID?) {
        desk.fileChat(member, in: folder)
    }

    @discardableResult func saveChatFolder(name: String, id: UUID? = nil) -> UUID? {
        let title = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(56))
        var folders = desk.chatFolders ?? []
        guard !title.isEmpty, !folders.contains(where: { $0.id != id && $0.name.localizedCaseInsensitiveCompare(title) == .orderedSame })
        else { return nil }
        let key = id ?? UUID()
        if let id {
            guard let i = folders.firstIndex(where: { $0.id == id }) else { return nil }
            folders[i].name = title
        } else {
            folders.append(ChatFolder(id: key, name: title))
        }
        desk.chatFolders = folders
        return key
    }

    func deleteChatFolder(_ id: UUID) {
        desk.chatFolders?.removeAll { $0.id == id }
        if draftFolderID == id { draftFolderID = nil }
    }
}

struct ChatFolderMenu: View {
    @EnvironmentObject private var app: JarvisStore
    let member: ChatFolder.Member

    var body: some View {
        if let folders = app.desk.chatFolders, !folders.isEmpty {
            Menu(app.t("移至文件夹", "Move to folder"), systemImage: "folder") {
                ForEach(folders) { folder in
                    Button { app.fileChat(member, in: folder.id) } label: {
                        Label(folder.name, systemImage: folder.members.contains(member) ? "checkmark" : "folder")
                    }
                }
                if folders.contains(where: { $0.members.contains(member) }) {
                    Divider()
                    Button(app.t("移出文件夹", "Remove from folder")) { app.fileChat(member, in: nil) }
                }
            }
        }
    }
}

extension ChatLog {
    var archived: Bool { archivedAt != nil }
    var pinned: Bool { pinnedAt != nil }
    var lastActive: Date { entries.last?.time ?? .distantPast }
}

extension JarvisStore {
    var recentChats: [ChatLog] {
        let visible = desk.chats.filter { !$0.archived }
        return visible.filter(\.pinned).sorted { ($0.pinnedAt ?? .distantPast) > ($1.pinnedAt ?? .distantPast) }
            + visible.filter { !$0.pinned }
    }
    var archivedChats: [ChatLog] {
        desk.chats.filter(\.archived).sorted { ($0.archivedAt ?? .distantPast) > ($1.archivedAt ?? .distantPast) }
    }
    func changeChat(_ id: UUID, _ edit: (inout ChatLog) -> Void) {
        guard let i = desk.chats.firstIndex(where: { $0.id == id }) else { return }
        var chat = desk.chats[i]
        edit(&chat)
        let old = desk.chats[i]
        let action: String
        if chat.archived != old.archived {
            action = chat.archived ? "归档对话" : "恢复对话"
        } else if chat.pinned != old.pinned {
            action = chat.pinned ? "固定对话" : "取消固定"
        } else if chat.customTitle != old.customTitle {
            action = "重命名对话"
        } else {
            return
        }
        var next = desk
        next.chats[i] = chat
        next.record([JarvisChange(target: id, area: "chat", action: action)])
        desk = next
    }
    func togglePin(_ id: UUID) {
        changeChat(id) { chat in
            chat.pinnedAt = chat.pinned ? nil : Date()
            chat.archivedAt = nil
        }
    }
    func renameRecent(_ entry:RecentConversation,to label:String) {
        let clean=String(label.components(separatedBy:.newlines).joined(separator:" ").trimmingCharacters(in:.whitespacesAndNewlines).prefix(100))
        switch entry {
        case .home(let chat):renameChat(chat.id,to:clean)
        case .work(let item):WorkHistory.shared.renameSession(item.id,to:clean,in:self)
        }
    }
    func renameChat(_ id: UUID, to name: String) {
        let value = name.components(separatedBy: .newlines).joined(separator: " ").trimmingCharacters(
            in: .whitespacesAndNewlines)
        changeChat(id) { $0.customTitle = value.isEmpty ? nil : String(value.prefix(100)) }
    }
    func archiveChat(_ id: UUID, _ value: Bool) {
        guard !value || pending != id else { return }
        if value && chatID == id { openChat() }
        if value, let endpoint = WorkTabs.shared.homeTeams[id], endpoint.memoryApp === self {
            endpoint.disconnect()
            WorkTabs.shared.homeTeams[id] = nil
        }
        changeChat(id) { chat in
            chat.archivedAt = value ? Date() : nil
            if value { chat.pinnedAt = nil }
        }
    }
}

/// Only the current profile owns this projection. Streaming tokens, hover, and
/// focus publish app updates without changing either conversation collection.
/// Keep both modes lazy and invalidate both together, including group edits.
@MainActor final class SidebarConversationIndex {
    struct Page {
        let branches: [RecentConversation.Branch]
        let limit: Int
        let archivedCount: Int
        var filed = [UUID: [RecentConversation]]()
    }

    private weak var history: WorkHistory?
    private var rowsRevision: UInt64 = 0
    private var regular: Page?
    private var liveWork = Set<UUID>()
    private var chatFolders = [ChatFolder]()
    private var archive: Page?

    func invalidate() {
        regular = nil
        archive = nil
    }

    func page(chats: [ChatLog], history: WorkHistory, archived: Bool,
              folders: [ChatFolder] = [], live: Set<UUID> = []) -> Page {
        if !archived && (liveWork != live || chatFolders != folders) {
            regular = nil
            liveWork = live
            chatFolders = folders
        }
        if self.history !== history || rowsRevision != history.rowsRevision {
            invalidate()
            self.history = history
            rowsRevision = history.rowsRevision
        }
        if let hit = archived ? archive : regular { return hit }
        // merged already sorts home and Work together, including pin order.
        let matching = chats.filter { $0.archived == archived }
        let merged = RecentConversation.merged(matching, history.rows, archived: archived)
        // Split the already sorted rows before grouping, keeping pins first inside folders too.
        var owners = [ChatFolder.Member: UUID]()
        for folder in folders where !archived {
            for member in folder.members { owners[member] = folder.id }
        }
        var filed = [UUID: [RecentConversation]]()
        let remaining = merged.filter { entry in
            if let folder = owners[entry.member] {
                filed[folder, default: []].append(entry)
                return false
            }
            if !archived, case .work(let work) = entry { return !live.contains(work.id) }
            return true
        }
        let branches = RecentConversation.branches(remaining)
        let pinned = archived ? 0 : branches.count { $0.items.first?.pin != nil }
        let total = chats.count + history.rows.count
        let page = Page(branches: branches, limit: max(12, pinned),
                        archivedCount: archived ? merged.count : total - merged.count, filed: filed)
        if archived { archive = page } else { regular = page }
        return page
    }
}

struct ChatLibraryView: View {
    @EnvironmentObject private var app: JarvisStore
    @ObservedObject private var workHistory=WorkHistory.shared
    @ObservedObject private var tabs = WorkTabs.shared
    @ObservedObject private var dispatches = WorkSession.shared
    @State private var editingGroup: WorkPeerGroup?
    @State private var expanded = false
    @State private var openFolders = Set<UUID>()
    @State private var folderName = ""
    @State private var editingFolder: UUID?
    @State private var namingFolder = false
    @State private var deletingFolder: ChatFolder?
    @State private var editing: RecentConversation?
    @State private var name = ""
    @Binding var delete: UUID?
    @State private var hovered: UUID?
    private func t(_ cn: String, _ en: String) -> String { app.t(cn, en) }
    private func startRename(_ entry:RecentConversation) {
        switch entry {
        case .home(let chat):name=chat.title
        case .work(let work):name=work.displayTitle
        }
        editing=entry
    }
    @ViewBuilder private func actions(_ chat: ChatLog) -> some View {
        if !chat.archived {
            Button(
                chat.pinned ? t("取消置顶", "Unpin") : t("置顶对话", "Pin chat"),
                systemImage: chat.pinned ? "pin.slash" : "pin"
            ) {
                app.togglePin(chat.id)
            }
        }
        Button(t("重命名", "Rename"), systemImage: "pencil") {
            startRename(.home(chat))
        }
        ChatFolderMenu(member: .home(chat.id))
        Divider()
        Button(t("删除", "Delete"), systemImage: "trash", role: .destructive) { delete = chat.id }
    }

    private func row(_ chat: ChatLog) -> some View {
        let current = app.chatID == chat.id && app.section == .jarvis && app.mode == .chat
        return HStack(spacing: 3) {
            Button {
                app.openChat(chat.id)
            } label: {
                HStack(spacing: 8) {
                    Prism().frame(width:16,height:16).accessibilityLabel("Jarvis")
                    if chat.pinned { Image(systemName:"pin.fill").font(.caption2).foregroundStyle(app.accent) }
                    Text(verbatim: chat.title.isEmpty ? t("新对话","New chat") : chat.title).lineLimit(1)
                    Spacer(minLength: 0)
                    ReplyDot(home:chat.id)
                }.font(.callout).padding(.leading, 11).frame(height: 32).contentShape(Rectangle())
            }.buttonStyle(RecentChatStyle(rename:{startRename(.home(chat))},renameLabel:t("重命名","Rename")))
             .help(chat.title).accessibilityIdentifier("recent.home."+chat.id.uuidString)
            Menu {
                actions(chat)
            } label: {
                Image(systemName: "ellipsis").frame(width: 22, height: 27)
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .foregroundStyle(.secondary).opacity(hovered == chat.id || current ? 1 : 0.4)
            .accessibilityLabel(t("对话选项", "Chat options")).padding(.trailing, 7)
        }.background(.primary.opacity(current ? 0.075 : hovered == chat.id ? 0.04 : 0), in: .rect(cornerRadius: 10))
            .contentShape(Rectangle()).contextMenu { actions(chat) }
            .onHover { if $0 { hovered = chat.id } else if hovered == chat.id { hovered = nil } }
    }

    @ViewBuilder private func entryRow(_ entry: RecentConversation) -> some View {
        switch entry {
        case .home(let chat): row(chat)
        case .work(let work):
            RecentWorkRow(item: work, dispatch: work.fromJarvis == true
                ? dispatches.launches.first { $0.id == work.id && $0.profile == WorkLaunch.profileID(app.home) } : nil,
                rename: { startRename(entry) })
        }
    }
    private func nameFolder(_ folder: ChatFolder? = nil) {
        editingFolder = folder?.id
        folderName = folder?.name ?? ""
        namingFolder = true
    }

    private func folders(_ entries: [UUID: [RecentConversation]]) -> some View {
        VStack(spacing: 4) {
            HStack {
                Text(t("文件夹", "Folders")).font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
                Spacer()
                Button { nameFolder() } label: { Image(systemName: "folder.badge.plus") }
                    .accessibilityLabel(t("新建文件夹", "New folder")).help(t("新建文件夹", "New folder"))
            }.buttonStyle(.plain).padding(.horizontal, 13).padding(.bottom, 3)
            ForEach(app.desk.chatFolders ?? []) { folder in
                let open = openFolders.contains(folder.id)
                HStack(spacing: 6) {
                    Button {
                        if open { openFolders.remove(folder.id) } else { openFolders.insert(folder.id) }
                    } label: {
                        HStack(spacing: 7) {
                            Image(systemName: open ? "folder.fill" : "folder").foregroundStyle(app.accent)
                            Text(verbatim: folder.name).lineLimit(1)
                            Spacer(minLength: 2)
                        }.contentShape(Rectangle())
                    }
                    Button {
                        openFolders.insert(folder.id)
                        app.startNewChat(in: folder.id)
                    } label: { Image(systemName: "plus").frame(width: 23, height: 27) }
                        .help(t("在文件夹中新建对话", "New chat in folder"))
                        .accessibilityLabel(t("在文件夹中新建对话", "New chat in folder"))
                }.font(.callout).padding(.horizontal, 11).buttonStyle(.plain)
                    .contextMenu {
                        Button(t("重命名", "Rename")) { nameFolder(folder) }
                        Button(t("删除文件夹", "Delete folder"), role: .destructive) { deletingFolder = folder }
                    }
                if open {
                    let children = entries[folder.id] ?? []
                    if children.isEmpty {
                        Text(t("暂无对话", "No chats")).font(.caption).foregroundStyle(.tertiary)
                    }
                    ForEach(children, id: \.member) { entry in entryRow(entry).padding(.leading, 10) }
                }
            }
        }
        .alert(editingFolder == nil ? t("新建文件夹", "New folder") : t("重命名文件夹", "Rename folder"),
               isPresented: $namingFolder) {
            TextField(t("文件夹名称", "Folder name"), text: $folderName)
            Button(t("取消", "Cancel"), role: .cancel) {}
            Button(t("保存", "Save")) {
                if let key = app.saveChatFolder(name: folderName, id: editingFolder) {
                    openFolders.insert(key)
                } else { app.flash(t("请输入不重复的文件夹名称", "Enter a unique folder name")) }
            }.keyboardShortcut(.defaultAction)
        }
        .alert(t("删除文件夹？", "Delete folder?"),
               isPresented: Binding(get: { deletingFolder != nil }, set: { if !$0 { deletingFolder = nil } }),
               presenting: deletingFolder) { folder in
            Button(t("删除", "Delete"), role: .destructive) { app.deleteChatFolder(folder.id) }
            Button(t("取消", "Cancel"), role: .cancel) {}
        } message: { _ in Text(t("其中的对话会保留。", "The conversations will be kept.")) }
    }

    var body: some View {
        let page = app.sidebarConversations.page(chats: app.desk.chats, history: workHistory, archived: false,
                                                 folders: app.desk.chatFolders ?? [], live: Set(tabs.visible.map(\.address)))
        let list = page.branches
        let limit = page.limit
        VStack(alignment: .leading, spacing: 9) {
            folders(page.filed).padding(.bottom, 5)
            Text(t("最近对话", "Recent chats")).font(.system(size: 12, weight: .medium))
                .foregroundStyle(.secondary).padding(.horizontal, 13)
            ForEach(app.unsentChats) { draft in
                Button { app.resumeUnsentChat(draft.id) } label: {
                    Label(draft.input.text.isEmpty ? t("未发送草稿", "Unsent draft") : draft.input.text,
                          systemImage: "pencil.line").font(.callout).lineLimit(1)
                }.buttonStyle(.plain).padding(.horizontal, 12)
            }
            OpenWorkSessions { startRename(.work($0)) }
            LazyVStack(spacing: 3) {
                if page.branches.isEmpty && page.filed.isEmpty && app.unsentChats.isEmpty && app.workDraft.isEmpty && tabs.other.isEmpty {
                    Text(t("还没有对话", "No chats yet")).font(.callout)
                        .foregroundStyle(.tertiary)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 14).padding(.top, 6)
                }
                ForEach(list.prefix(expanded ? list.count : limit)) { branch in
                    if let group = branch.group {
                        SidebarGroup(group:group,count:branch.items.count,rename:{
                            name = group.name
                            editingGroup = group
                        }) {
                            ForEach(branch.items) { entry in entryRow(entry) }
                        }
                    } else if let entry = branch.items.first {
                        entryRow(entry)
                    }
                }
                if list.count > limit {
                    Button(expanded ? t("收起", "Show less") : t("查看全部 \(list.count) 条", "Show all \(list.count)")) {
                        expanded.toggle()
                    }
                    .buttonStyle(.plain).font(.callout).foregroundStyle(.secondary).padding(.top, 7)
                }
            }
        }
        .alert(t("命名协作组","Name group"),isPresented:Binding(get:{editingGroup != nil},set:{if !$0 {editingGroup=nil}}),
               presenting:editingGroup) { group in
            TextField(t("协作组名称","Group name"),text:$name)
            Button(t("取消","Cancel"),role:.cancel) {}
            Button(t("保存","Save")) {
                var value = group
                value.name = String(name.trimmingCharacters(in:.whitespacesAndNewlines).prefix(56))
                workHistory.rename(value,in:app)
            }.keyboardShortcut(.defaultAction)
        }
        .alert(
            t("重命名对话", "Rename chat"),
            isPresented: Binding(get: { editing != nil }, set: { if !$0 { editing = nil } }), presenting: editing
        ) { entry in
            TextField(t("对话标题", "Chat title"), text: $name)
            Button(t("取消", "Cancel"), role: .cancel) {}
            Button(t("保存", "Save")) { app.renameRecent(entry,to:name) }.keyboardShortcut(.defaultAction)
        } message: { _ in
            Text(t("留空恢复自动标题，最多 100 个字符。", "Clear to restore the automatic title. Up to 100 characters."))
        }
    }
}

private struct SidebarGroup<Rows: View>: View {
    @EnvironmentObject private var app: JarvisStore
    let group: WorkPeerGroup
    let count: Int
    let rename: () -> Void
    @ViewBuilder let rows: () -> Rows
    @AppStorage private var folded: Bool

    init(group: WorkPeerGroup, count: Int, rename: @escaping () -> Void, @ViewBuilder rows: @escaping () -> Rows) {
        self.group = group
        self.count = count
        self.rename = rename
        self.rows = rows
        _folded = AppStorage(wrappedValue:false,"jarvis.sidebar.folded." + group.id.uuidString)
    }
    var body: some View {
        VStack(alignment:.leading,spacing:2) {
            HStack(spacing:5) {
                Button { folded.toggle() } label: {
                    HStack(spacing:6) {
                        Image(systemName:folded ? "chevron.right" : "chevron.down")
                            .font(.caption2).frame(width:10)
                        Image(systemName:"person.2.fill").foregroundStyle(app.accent)
                        Text(verbatim:group.title(app.english)).fontWeight(.medium).lineLimit(1)
                        Spacer(minLength:0)
                        Text(String(count)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    }.frame(height:32).contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityIdentifier("recent.team."+group.id.uuidString)
                Button(action:rename) { Image(systemName:"pencil").frame(width:22,height:26) }
                    .buttonStyle(.plain).foregroundStyle(.secondary).help(app.t("重命名","Rename"))
            }.padding(.horizontal,9)
            if !folded {
                VStack(spacing:1) { rows() }.padding(.leading,7)
                    .overlay(alignment:.leading) { Rectangle().fill(.quaternary).frame(width:1) }
                    .padding(.leading,14)
            }
        }
    }
}
