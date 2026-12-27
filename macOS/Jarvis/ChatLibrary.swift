import SwiftUI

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
    }

    private weak var history: WorkHistory?
    private var rowsRevision: UInt64 = 0
    private var regular: Page?
    private var archive: Page?

    func invalidate() {
        regular = nil
        archive = nil
    }

    func page(chats: [ChatLog], history: WorkHistory, archived: Bool) -> Page {
        if self.history !== history || rowsRevision != history.rowsRevision {
            invalidate()
            self.history = history
            rowsRevision = history.rowsRevision
        }
        if let hit = archived ? archive : regular { return hit }
        // merged already sorts home and Work together, including pin order.
        let matching = chats.filter { $0.archived == archived }
        let merged = RecentConversation.merged(matching, history.rows, archived: archived)
        let branches = RecentConversation.branches(merged)
        let pinned = archived ? 0 : branches.count { $0.items.first?.pin != nil }
        let total = chats.count + history.rows.count
        let page = Page(branches: branches, limit: max(12, pinned),
                        archivedCount: archived ? merged.count : total - merged.count)
        if archived { archive = page } else { regular = page }
        return page
    }
}

struct ChatLibraryView: View {
    @EnvironmentObject private var app: JarvisStore
    @ObservedObject private var workHistory=WorkHistory.shared
    @ObservedObject private var dispatches = WorkSession.shared
    @State private var editingGroup: WorkPeerGroup?
    @State private var archived = false
    @State private var expanded = false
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
                chat.pinned ? t("取消固定", "Unpin") : t("固定对话", "Pin chat"),
                systemImage: chat.pinned ? "pin.slash" : "pin"
            ) {
                app.togglePin(chat.id)
            }
        }
        Button(t("重命名", "Rename"), systemImage: "pencil") {
            startRename(.home(chat))
        }
        Button(
            chat.archived ? t("移回最近对话", "Unarchive") : t("归档对话", "Archive chat"),
            systemImage: chat.archived ? "tray.and.arrow.up" : "archivebox"
        ) {
            app.archiveChat(chat.id, !chat.archived)
            if archived && !app.desk.chats.contains(where: \.archived) && !workHistory.rows.contains(where: { $0.archived == true }) { archived = false }
        }.disabled(app.pending == chat.id)
        Divider()
        Button(t("删除对话", "Delete chat"), systemImage: "trash", role: .destructive) { delete = chat.id }
    }

    private func row(_ chat: ChatLog) -> some View {
        let current = app.chatID == chat.id && app.section == .jarvis && app.mode == .chat
        return HStack(spacing: 3) {
            Button {
                app.openChat(chat.id)
            } label: {
                HStack(spacing: 8) {
                    Prism().frame(width:16,height:16).accessibilityLabel(app.t("奇异点", "Oddot"))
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
            .foregroundStyle(Aizuri.secondary).opacity(hovered == chat.id || current ? 1 : 0.4)
            .accessibilityLabel(t("对话选项", "Chat options")).padding(.trailing, 7)
        }.background(current ? Aizuri.selected : hovered == chat.id ? Aizuri.field : Color.clear, in: .rect(cornerRadius: 6))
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
    var body: some View {
        let page = app.sidebarConversations.page(chats: app.desk.chats, history: workHistory, archived: archived)
        let list = page.branches
        let limit = page.limit
        let archiveCount = page.archivedCount
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Text(archived ? t("已归档", "Archived") : t("最近对话", "Recent chats")).font(
                    .system(size: 12, weight: .medium)
                ).foregroundStyle(Aizuri.secondary)
                Spacer()
                Button {
                    archived.toggle()
                    expanded = false
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: archived ? "chevron.left" : "archivebox")
                        Text(archived ? t("返回", "Back") : t("归档", "Archive"))
                        if !archived && archiveCount>0 {
                            Text(String(archiveCount)).monospacedDigit()
                        }
                    }.font(.caption)
                }.buttonStyle(.plain).foregroundStyle(Aizuri.secondary).accessibilityIdentifier("chat.archive")
            }.padding(.horizontal, 13)
            LazyVStack(spacing: 3) {
                if list.isEmpty {
                    Text(archived ? t("暂无归档对话", "No archived chats") : t("还没有对话", "No chats yet")).font(.callout)
                        .foregroundStyle(Aizuri.caption)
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
                    .buttonStyle(.plain).font(.callout).foregroundStyle(Aizuri.secondary).padding(.top, 7)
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
                        Text(String(count)).font(.caption.monospacedDigit()).foregroundStyle(Aizuri.secondary)
                    }.frame(height:32).contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityIdentifier("recent.team."+group.id.uuidString)
                Button(action:rename) { Image(systemName:"pencil").frame(width:22,height:26) }
                    .buttonStyle(.plain).foregroundStyle(Aizuri.secondary).help(app.t("重命名","Rename"))
            }.padding(.horizontal,9)
            if !folded {
                VStack(spacing:1) { rows() }.padding(.leading,7)
                    .overlay(alignment:.leading) { Rectangle().fill(Aizuri.outline).frame(width:1) }
                    .padding(.leading,14)
            }
        }
    }
}
