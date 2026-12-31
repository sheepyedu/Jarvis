import SwiftUI

// Folders describe local navigation only. Keep `.work` for lossless decoding of legacy `desk-v1.json`.
struct ChatFolder: Codable, Identifiable, Equatable {
    enum Member: Codable, Hashable { case home(UUID), work(UUID) }
    var id = UUID()
    var name: String
    var members: Set<Member> = []
    // Older sidebar folders have no custom glyph.
    var icon: String?
    var symbol: String { icon ?? "folder" }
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

    @discardableResult func saveChatFolder(name: String, icon: String? = nil, id: UUID? = nil) -> UUID? {
        let title = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(56))
        var folders = desk.chatFolders ?? []
        guard !title.isEmpty, !folders.contains(where: { $0.id != id && $0.name.localizedCaseInsensitiveCompare(title) == .orderedSame })
        else { return nil }
        let key = id ?? UUID()
        let customIcon = icon == "folder" ? nil : icon
        if let id {
            guard let i = folders.firstIndex(where: { $0.id == id }) else { return nil }
            folders[i].name = title
            // A name-only edit preserves the icon. Picking the default explicitly clears it.
            if icon != nil { folders[i].icon = customIcon }
        } else {
            folders.append(ChatFolder(id: key, name: title, icon: customIcon))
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
            DeskMenu(indicator: true) {
                ForEach(folders) { folder in
                    let selected = folder.members.contains(member)
                    DeskMenuAction {
                        app.fileChat(member, in: folder.id)
                    } label: {
                        Label { Text(verbatim: folder.name) } icon: { FolderGlyph(name: folder.symbol) }
                        Spacer(minLength: 8)
                        if selected { Image(deskIcon: "checkmark").font(.system(size: 13)) }
                    }.accessibilityAddTraits(selected ? .isSelected : [])
                }
                if folders.contains(where: { $0.members.contains(member) }) {
                    DeskMenuSeparator()
                    DeskMenuAction(app.t("移出文件夹", "Remove from folder"), deskIcon: "minus.circle") {
                        app.fileChat(member, in: nil)
                    }
                }
            } label: {
                Label { Text(app.t("移至文件夹", "Move to folder")) } icon: { FolderGlyph(name: "folder") }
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
        let pinned = visible.filter(\.pinned).sorted {
            if $0.pinnedAt != $1.pinnedAt { return ($0.pinnedAt ?? .distantPast) > ($1.pinnedAt ?? .distantPast) }
            if $0.lastActive != $1.lastActive { return $0.lastActive > $1.lastActive }
            return $0.id.uuidString < $1.id.uuidString
        }
        let regular = visible.filter { !$0.pinned }.sorted {
            if $0.lastActive != $1.lastActive { return $0.lastActive > $1.lastActive }
            return $0.id.uuidString < $1.id.uuidString
        }
        return pinned + regular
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
    func renameChat(_ id: UUID, to name: String) {
        let value = name.components(separatedBy: .newlines).joined(separator: " ").trimmingCharacters(
            in: .whitespacesAndNewlines)
        changeChat(id) { $0.customTitle = value.isEmpty ? nil : String(value.prefix(100)) }
    }
    func archiveChat(_ id: UUID, _ value: Bool) {
        guard !value || (!isChatPending(id) && voice.activeChatID != id
            && agentHub.activeRuns(for: id).isEmpty && !voice.agentCallbacks.hasPending(for: id))
        else { return }
        if value && chatID == id { openChat() }
        changeChat(id) { chat in
            chat.archivedAt = value ? Date() : nil
            if value { chat.pinnedAt = nil }
        }
    }
}

/// Only the current profile owns this projection. Streaming tokens, hover, and
/// focus publish app updates without changing the conversation list.
/// Keep both modes lazy and invalidate both together.
@MainActor final class SidebarConversationIndex {
    struct Page {
        let chats: [ChatLog]
        let limit: Int
        let archivedCount: Int
        var filed = [UUID: [ChatLog]]()
    }

    private var regular: Page?
    private var chatFolders = [ChatFolder]()
    private var archive: Page?

    func invalidate() {
        regular = nil
        archive = nil
    }

    func page(chats: [ChatLog], archived: Bool,
              folders: [ChatFolder] = []) -> Page {
        if !archived && chatFolders != folders {
            regular = nil
            chatFolders = folders
        }
        if let hit = archived ? archive : regular { return hit }
        let matching = chats.filter { $0.archived == archived }
        // Sort compact precomputed keys so ChatLog payloads are not copied per comparison.
        struct SortKey {
            let index: Int
            let date: Date
            let pin: Date?
            let id: UUID
        }
        var keys = matching.enumerated().map { index, chat in
            SortKey(index: index, date: chat.archivedAt ?? chat.lastActive,
                    pin: archived ? nil : chat.pinnedAt, id: chat.id)
        }
        keys.sort { left, right in
            if left.pin != right.pin { return (left.pin ?? .distantPast) > (right.pin ?? .distantPast) }
            if left.date != right.date { return left.date > right.date }
            return left.id.uuidString < right.id.uuidString
        }
        let sorted = keys.map { matching[$0.index] }
        // Split the already sorted rows so pins stay first inside folders too.
        var owners = [UUID: UUID]()
        for folder in folders where !archived {
            for member in folder.members {
                if case .home(let id) = member { owners[id] = folder.id }
            }
        }
        var filed = [UUID: [ChatLog]]()
        let remaining = sorted.filter { chat in
            if let folder = owners[chat.id] {
                filed[folder, default: []].append(chat)
                return false
            }
            return true
        }
        let pinned = archived ? 0 : remaining.count { $0.pinned }
        let page = Page(chats: remaining, limit: max(12, pinned),
                        archivedCount: archived ? sorted.count : chats.count - sorted.count, filed: filed)
        if archived { archive = page } else { regular = page }
        return page
    }
}

// Keep the action slot in the layout so revealing it never shifts a title or count.
private struct LibraryAccessory: ViewModifier {
    var pinnedChat: UUID?
    var processing = false
    var unread = false
    @EnvironmentObject private var app: JarvisStore
    @Environment(\.railRowHovered) private var hovered
    @Environment(\.isFocused) private var labelFocused
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.accessibilityReduceMotion) private var reduced
    @FocusState private var actionFocused: Bool
    @FocusState private var pinFocused: Bool

    private func unpin() {
        guard let id = pinnedChat,
              app.desk.chats.contains(where: { $0.id == id && $0.pinned && !$0.archived }) else { return }
        app.togglePin(id)
    }

    private func pinButton(_ id: UUID) -> some View {
        let hint = app.t("取消置顶", "Unpin")
        return Button(action: unpin) {
            RailGlyph(symbol: "pin.fill", size: 14)
                .frame(width: 24, height: RailLayout.row)
        }
        .buttonStyle(DeskActionStyle(tintOnly: true))
        .focused($pinFocused)
        .accessibilityLabel(hint)
        .accessibilityIdentifier("recent.unpin." + id.uuidString)
        .deskTooltip(hint)
        .deskMenuOutsideAction(unpin)
    }

    func body(content: Content) -> some View {
        let visible = hovered || labelFocused || actionFocused || pinFocused || voiceOver
        HStack(spacing: 0) {
            if !processing, let pinnedChat {
                // Only an empty menu slot can be used by the pin at rest.
                pinButton(pinnedChat)
                    .offset(x: visible || unread ? 0 : 28)
                    .animation(reduced ? nil : .smooth(duration: 0.18), value: visible || unread)
            }
            content
                .focused($actionFocused)
                .allowsHitTesting(visible)
                .opacity(visible ? 1 : 0)
                .overlay {
                    if !visible {
                        Group {
                            if processing {
                                DeskLoader().foregroundStyle(.primary)
                            } else if unread {
                                Circle().fill(.blue).frame(width: 8, height: 8)
                            }
                        }
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                        .transition(.opacity)
                    }
                }
                .animation(reduced ? nil : .easeOut(duration: 0.1), value: visible)
            // While processing, keep the pin to the right of the shared loader/menu slot.
            if processing, let pinnedChat {
                pinButton(pinnedChat).padding(.trailing, 4)
            }
        }
    }
}

struct ChatLibraryView: View {
    @EnvironmentObject private var app: JarvisStore
    @ObservedObject private var inbox = ReplyInbox.shared
    @State private var expanded = false
    @State private var showFolders = true
    @State private var showRecent = true
    @State private var openFolders = Set<UUID>()
    @State private var editingFolder: ChatFolder?
    @State private var namingFolder = false
    @State private var deletingFolder: ChatFolder?
    @State private var editing: ChatLog?
    @State private var name = ""
    @Binding var delete: UUID?
    private let textInset = RailLayout.inset + (RailLayout.icon - 13) / 2
    private func t(_ cn: String, _ en: String) -> String { app.t(cn, en) }
    private func startRename(_ chat: ChatLog) {
        name = chat.title
        editing = chat
    }
    @ViewBuilder private func actions(_ chat: ChatLog) -> some View {
        if !chat.archived {
            DeskMenuAction(
                chat.pinned ? t("取消置顶", "Unpin") : t("置顶对话", "Pin chat"),
                deskIcon: chat.pinned ? "pin.slash" : "pin"
            ) {
                app.togglePin(chat.id)
            }
        }
        DeskMenuAction(t("重命名", "Rename"), deskIcon: "pencil") {
            startRename(chat)
        }
        ChatFolderMenu(member: .home(chat.id))
        DeskMenuSeparator()
        DeskMenuAction(t("删除", "Delete"), deskIcon: "trash", role: .destructive) { delete = chat.id }
    }

    private func row(_ chat: ChatLog, nested: Bool) -> some View {
        let current = app.chatID == chat.id && app.section == .jarvis && app.mode == .chat
        let processing = app.isChatPending(chat.id)
        let unread = inbox.unread(home: chat.id)
        let status = [
            chat.pinned ? t("已置顶", "Pinned") : nil,
            processing ? t("正在处理", "Processing") : nil,
            unread ? t("有未读回复", "Unread reply") : nil
        ].compactMap { $0 }.joined(separator: " · ")
        let title = chat.title.isEmpty ? t("新对话", "New chat") : chat.title
        return HStack(spacing: 0) {
            RecentChatButton(selected: current, open: { app.openChat(chat.id) }) {
                Text(verbatim: title).lineLimit(1)
                    .deskMeasure("会话标题", .label)
                    .deskFont(.system(size: 13, weight: current ? .medium : .regular))
                    .padding(.leading, nested ? RailLayout.inset + RailLayout.icon + RailLayout.gap : textInset)
                    .frame(maxWidth: .infinity, minHeight: RailLayout.row, alignment: .leading)
            }
            .help(title).accessibilityIdentifier("recent.home." + chat.id.uuidString)
            .accessibilityAction(named: Text(t("重命名", "Rename"))) { startRename(chat) }
            .accessibilityValue(status)
            DeskMenu(tintOnly: true) {
                actions(chat)
            } label: {
                RailGlyph(symbol: "ellipsis", size: 14).frame(width: 32, height: RailLayout.row)
                    .contentShape(Rectangle())
            }
            .fixedSize()
            .accessibilityLabel(t("对话选项", "Chat options"))
            .deskTooltip(t("对话选项", "Chat options"))
            .modifier(LibraryAccessory(pinnedChat: chat.pinned ? chat.id : nil, processing: processing, unread: unread))
        }
        .railSurface(selected: current)
        .deskMeasure(nested ? "文件夹内对话" : "最近对话", .control)
        .deskContextMenu { actions(chat) }
    }

    private func groupTitle(_ title: String, showing: Binding<Bool>, count: Int? = nil) -> some View {
        Button {
            showing.wrappedValue.toggle()
        } label: {
            HStack(spacing: 5) {
                Text(title).deskFont(.system(size: 12, weight: .medium)).lineLimit(1)
                    .deskMeasure("分组标题", .label)
                Image(deskIcon: "chevron.right")
                    .font(.system(size: 11, weight: .medium))
                    .rotationEffect(.degrees(showing.wrappedValue ? 90 : 0))
                    .frame(width: 12, height: 12)
                    .modifier(LibraryAccessory())
                    .accessibilityHidden(true)
                Spacer(minLength: 0)
                if let count, count > 0 {
                    Text(count, format: .number).deskFont(.system(size: 11)).monospacedDigit()
                        .padding(.trailing, 12)
                }
            }
            .foregroundStyle(.secondary)
            // Align the text with the visible leading edge of the 13 pt row glyphs.
            .padding(.leading, textInset)
            .frame(height: 27).contentShape(Rectangle())
        }
        .deskButtonCursors(.plain)
        .accessibilityLabel(title)
        .accessibilityValue(showing.wrappedValue ? t("已展开", "Expanded") : t("已收起", "Collapsed"))
    }

    private func nameFolder(_ folder: ChatFolder? = nil) {
        editingFolder = folder
        namingFolder = true
    }

    private func folderRow(_ folder: ChatFolder, open: Bool, selected: Bool) -> some View {
        HStack(spacing: 0) {
            Button {
                if open { openFolders.remove(folder.id) } else { openFolders.insert(folder.id) }
            } label: {
                HStack(spacing: RailLayout.gap) {
                    FolderGlyph(name: folder.symbol, size: 15)
                        .deskMeasure("文件夹图标", .glyph)
                        .frame(width: RailLayout.icon).foregroundStyle(open ? .primary : .secondary)
                    Text(verbatim: folder.name).lineLimit(1)
                        .deskMeasure("文件夹名称", .label)
                    Spacer(minLength: 0)
                }
                .deskFont(.system(size: 13))
                .padding(.leading, RailLayout.inset)
                .frame(height: RailLayout.row).contentShape(Rectangle())
            }
            .accessibilityValue(open ? t("已展开", "Expanded") : t("已收起", "Collapsed"))
            Button {
                openFolders.insert(folder.id)
                app.startNewChat(in: folder.id)
            } label: {
                RailGlyph(symbol: "plus.bubble", size: 15)
                    .frame(width: 32, height: RailLayout.row)
            }
            .buttonStyle(DeskActionStyle(tintOnly: true))
            .deskMeasure("图标按钮", .control)
            .deskTooltip(t("在文件夹中新建对话", "New chat in folder"))
            .accessibilityLabel(t("在文件夹中新建对话", "New chat in folder"))
            .accessibilityIdentifier("rail.folder.newChat." + folder.id.uuidString)
            .modifier(LibraryAccessory())
        }
        .deskButtonCursors(.plain)
        .railSurface(selected: selected)
        .deskMeasure("文件夹行", .control)
        .deskContextMenu {
            DeskMenuAction(t("编辑文件夹", "Edit folder"), deskIcon: "pencil") { nameFolder(folder) }
            DeskMenuAction(t("删除文件夹", "Delete folder"), deskIcon: "trash", role: .destructive) {
                deletingFolder = folder
            }
        }
    }

    private func folders(_ entries: [UUID: [ChatLog]]) -> some View {
        VStack(spacing: 1) {
            HStack(spacing: 0) {
                groupTitle(t("文件夹", "Folders"), showing: $showFolders)
                Button { nameFolder() } label: {
                    Image(deskIcon: "plus")
                }
                .deskBarControl(side: 26).frame(width: 32, height: 27)
                .accessibilityLabel(t("新建文件夹", "New folder"))
                .accessibilityIdentifier("rail.newFolder")
                .deskTooltip(t("新建文件夹", "New folder"))
                .modifier(LibraryAccessory())
            }
            .railSurface()
            if showFolders {
                ForEach(app.desk.chatFolders ?? []) { folder in
                    let open = openFolders.contains(folder.id)
                    let selected = !open && app.section == .jarvis && app.mode == .chat
                        && app.chatID.map { folder.members.contains(.home($0)) } == true
                    folderRow(folder, open: open, selected: selected)
                    if open {
                        let children = entries[folder.id] ?? []
                        if children.isEmpty {
                            Text(t("暂无对话", "No chats")).deskFont(.caption).foregroundStyle(.tertiary)
                                .padding(.leading, RailLayout.inset + RailLayout.icon + RailLayout.gap)
                                .frame(maxWidth: .infinity, minHeight: 24, alignment: .leading)
                        }
                        ForEach(children) { chat in row(chat, nested: true) }
                    }
                }
            }
        }
        .deskSheet(isPresented: $namingFolder) {
            ChatFolderEditor(folder: editingFolder) { title, icon in
                guard let key = app.saveChatFolder(name: title, icon: icon, id: editingFolder?.id) else {
                    return false
                }
                showFolders = true
                openFolders.insert(key)
                return true
            }
        }
        .deskAlert(t("删除文件夹？", "Delete folder?"),
               isPresented: Binding(get: { deletingFolder != nil }, set: { if !$0 { deletingFolder = nil } }),
               presenting: deletingFolder) { folder in
            DeskAlertButton(t("删除", "Delete"), role: .destructive) { app.deleteChatFolder(folder.id) }
            DeskAlertButton(t("取消", "Cancel"), role: .cancel) {}
        } message: { _ in Text(t("其中的对话会保留。", "The conversations will be kept.")) }
    }

    private func recent(_ page: SidebarConversationIndex.Page) -> some View {
        let list = page.chats
        return VStack(spacing: 1) {
            groupTitle(t("最近对话", "Recent chats"), showing: $showRecent, count: list.count + app.unsentChats.count)
                .railSurface()
            if showRecent {
                ForEach(app.unsentChats) { draft in
                    Button { app.resumeUnsentChat(draft.id) } label: {
                        HStack(spacing: RailLayout.gap) {
                            let summary = TranscriptQuote.Draft(draft.input.text).summary(english: app.english)
                            Text(verbatim: summary.isEmpty ? t("未发送草稿", "Unsent draft") : summary).lineLimit(1)
                            Spacer(minLength: 0)
                            Text(t("草稿", "Draft")).deskFont(.caption).foregroundStyle(.secondary)
                        }
                        .deskFont(.system(size: 13)).padding(.horizontal, textInset)
                        .frame(height: RailLayout.row).railSurface()
                    }
                    .deskButtonCursors(.plain)
                }
                LazyVStack(spacing: 1) {
                    if list.isEmpty && app.unsentChats.isEmpty {
                        Text(t("还没有对话", "No chats yet")).deskFont(.callout).foregroundStyle(.tertiary)
                            .padding(.leading, textInset)
                            .frame(maxWidth: .infinity, minHeight: 26, alignment: .leading)
                    }
                    ForEach(list.prefix(expanded ? list.count : page.limit)) { chat in
                        row(chat, nested: false)
                    }
                    if list.count > page.limit {
                        Button {
                            expanded.toggle()
                        } label: {
                            Text(expanded ? t("收起", "Show less") : t("查看全部 \(list.count) 条", "Show all \(list.count)"))
                                .deskFont(.callout).foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, minHeight: RailLayout.row).railSurface()
                        }
                        .deskButtonCursors(.plain)
                    }
                }
            }
        }
    }

    var body: some View {
        let page = app.sidebarConversations.page(chats: app.desk.chats, archived: false, folders: app.desk.chatFolders ?? [])
        VStack(alignment: .leading, spacing: 12) {
            folders(page.filed)
            recent(page)
        }
        .deskAlert(
            t("重命名对话", "Rename chat"),
            isPresented: Binding(get: { editing != nil }, set: { if !$0 { editing = nil } }), presenting: editing,
            input: (t("对话标题", "Chat title"), $name)
        ) { entry in
            DeskAlertButton(t("取消", "Cancel"), role: .cancel) {}
            DeskAlertButton(t("保存", "Save"), isDefault: true) { app.renameChat(entry.id, to: name) }
        } message: { _ in
            Text(t("留空恢复自动标题，最多 100 个字符。", "Clear to restore the automatic title. Up to 100 characters."))
        }
    }
}
