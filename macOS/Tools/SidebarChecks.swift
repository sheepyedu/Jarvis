import Foundation

@MainActor func checkSidebar(at test: URL) throws {
    let draft = MemoryRecord.remember("  收款安排\n下周五确认  ")
    precondition(draft.title == "收款安排" && draft.body == "收款安排\n下周五确认")
    precondition(draft.category == .knowledge && draft.pinned && !draft.isPrivate)
    precondition(MemoryRecord.remember("  ").title.isEmpty)
    precondition(Entry(user: false, text: "普通回复\n第二段").foldableReply)
    for rich in ["\u{60}\u{60}\u{60}swift\nprint(1)", "| A | B |", "# Heading", "[link](url)", "    code"] {
        precondition(!Entry(user: false, text: rich).foldableReply)
    }
    precondition(!Entry(user: false, text: "receipt", agentReceipts: [UUID()]).foldableReply)
    print("PASS remember draft and completed plain reply eligibility")

    let suite = "local.jarvis.sidebar.check." + UUID().uuidString
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    defaults.set(["work", "jarvis"], forKey: "jarvis.sidebar.items.v1")
    precondition(SidebarLayout.load(defaults).visible == [.page(.jarvis), .todos])
    defaults.removeObject(forKey: SidebarLayout.key)
    defaults.set(["jarvis", "memory", "memory.life", "connectors", "work"], forKey: "jarvis.sidebar.items.v2")
    precondition(SidebarLayout.load(defaults).visible == [
        .page(.jarvis), .page(.memory), .todos, .page(.connectors)
    ])
    defaults.removeObject(forKey: SidebarLayout.key)
    // A v3 user can have reordered shortcuts and explicitly hidden both Todos and Review.
    defaults.set(["memory.life", "work", "connectors", "jarvis"], forKey: "jarvis.sidebar.items.v3")
    let custom = SidebarLayout.load(defaults)
    precondition(custom.visible == [.page(.connectors), .page(.jarvis)])
    precondition(defaults.stringArray(forKey: SidebarLayout.key) == ["connectors", "jarvis"])
    precondition(SidebarLayout.load(defaults) == custom)
    print("PASS v1–v3 migration, custom order and hidden shortcuts")

    defaults.set(["work", "materials", "review", "jarvis", "memory.life"], forKey: SidebarLayout.key)
    let migrated = SidebarLayout.load(defaults)
    precondition(migrated.visible == [.page(.memory), .page(.jarvis)])
    precondition(defaults.stringArray(forKey: SidebarLayout.key) == ["memory", "jarvis"])
    precondition(SidebarLayout.load(defaults) == migrated)
    defaults.set(["materials", "work", "jarvis", "memory"], forKey: SidebarLayout.key)
    precondition(SidebarLayout.load(defaults).visible == [.page(.jarvis), .page(.memory)])
    precondition(!SidebarLink.all.contains { $0.id == "materials" })
    defaults.removePersistentDomain(forName: suite)
    let main = JarvisStore(dataFolder: test, sidebarDefaults: defaults)
    let original = SidebarLayout()
    precondition(original.visible == [.page(.jarvis), .page(.memory), .todos, .page(.connectors)])
    precondition(main.sidebar == original && SidebarLayout.load(nil) == original)
    precondition(SidebarLayout(ids: ["missing", "work"]) == original)
    precondition(
        SidebarLayout(ids: ["jarvis", "work", "work", "invalid"]).visible == [.page(.jarvis)])

    precondition(SectionID(rawValue: "work") == nil)
    precondition(!SidebarLink.all.contains { $0.id == "work" })
    precondition(main.section == .jarvis && main.sidebar == original)
    precondition(!ReplyDestination(kind: .work, id: UUID()).reveal(in: main))
    print("PASS retired Work route, editor, legacy preferences and notifications")

    main.navigate(.todos)
    precondition(main.section == .jarvis && main.mode == .tasks && main.sidebarSelection == .todos)
    precondition(DeskMode(rawValue: "review") == nil && !SidebarLink.all.contains { $0.id == "review" })
    main.navigate(.page(.jarvis))
    precondition(main.mode == .chat && main.chatID == nil && main.composing)
    main.draft = "not yet sent"
    main.quoteCode("let original = true", language: "swift")
    let reference = main.composer.references[0].id
    let address = main.chatInput.address
    main.startNewChat()
    precondition(main.draft.isEmpty && main.unsentChats.count == 1)
    main.resumeUnsentChat(main.unsentChats[0].id)
    precondition(main.composer.text == "not yet sent" && main.unsentChats.isEmpty)
    precondition(main.composer.references.map(\.id) == [reference] && main.chatInput.address == address)
    main.draft = ""

    let folderRoot = test.appendingPathComponent("folders/desktop")
    let folders = JarvisStore(dataFolder: folderRoot)
    precondition(folders.desk.chatFolders == nil)
    let first = folders.saveChatFolder(name: " One ")!
    let second = folders.saveChatFolder(name: "Two", icon: "kanban")!
    precondition(folders.saveChatFolder(name: "one") == nil && folders.saveChatFolder(name: " ") == nil)
    folders.startNewChat(in: first)
    let chat = ChatLog(id: folders.chatInput.address, entries: [Entry(user: true, text: "filed chat")])
    folders.desk.chats.insert(chat, at: 0)
    folders.chatID = chat.id
    precondition(folders.desk.chatFolders?.first?.members == [.home(chat.id)])
    folders.fileChat(.work(chat.id), in: first)
    folders.fileChat(.home(chat.id), in: second)
    precondition(folders.saveChatFolder(name: "Two renamed", id: second) == second)
    let reopened = JarvisStore(dataFolder: folderRoot)
    precondition(reopened.desk.chatFolders?.first?.symbol == "folder")
    precondition(reopened.desk.chatFolders?.last?.symbol == "kanban")
    precondition(reopened.desk.chatFolders?.first?.members == [.work(chat.id)])
    precondition(reopened.desk.chatFolders?.last?.name == "Two renamed")
    precondition(reopened.desk.chatFolders?.last?.members == [.home(chat.id)])
    precondition(reopened.saveChatFolder(name: "Two renamed", icon: "folder", id: second) == second)
    precondition(reopened.desk.chatFolders?.last?.icon == nil)
    reopened.startNewChat(in: second)
    reopened.draft = "draft inside folder"
    reopened.openChat(chat.id)
    precondition(reopened.unsentChats.count == 1 && reopened.draft.isEmpty)
    reopened.resumeUnsentChat(reopened.unsentChats[0].id)
    precondition(reopened.draft == "draft inside folder" && reopened.draftFolderID == second)
    func filedChatIDs() -> [UUID] {
        (reopened.sidebarConversations.page(chats: reopened.desk.chats,
            archived: false, folders: reopened.desk.chatFolders ?? []).filed[second] ?? []).map(\.id)
    }
    let other = ChatLog(entries: [Entry(user: true, text: "newer")])
    reopened.desk.chats.append(other)
    reopened.fileChat(.home(other.id), in: second)
    reopened.togglePin(chat.id)
    precondition(filedChatIDs().first == chat.id)
    reopened.archiveChat(chat.id, true)
    precondition(filedChatIDs() == [other.id])
    reopened.archiveChat(chat.id, false)
    precondition(filedChatIDs().count == 2)
    reopened.deleteChatFolder(second)
    precondition(reopened.draftFolderID == nil && reopened.desk.chats.contains { $0.id == chat.id })
    precondition(reopened.desk.chatFolders?.first?.members == [.work(chat.id)])
    reopened.fileChat(.work(chat.id), in: nil)
    precondition(reopened.desk.chatFolders?.first?.members.isEmpty == true)
    reopened.startNewChat()
    precondition(reopened.draftFolderID == nil)
    print("PASS local chat folders, move, rename, persistence, unfile and delete")
    main.navigate(.topic(.people))
    precondition(
        main.section == .memory && main.memoryCategory == .people && main.sidebarSelection == .page(.memory)
            && main.memoryCategory?.displaysGraph == true && main.focusedTopic == nil)
    for type in MemoryCategory.allCases {
        main.filterLibrary(type)
        main.sidebar.toggle(.topic(type))
        precondition(main.focusedTopic == nil && main.sidebarSelection == .page(.memory))
        main.navigate(.topic(type))
        precondition(main.memoryCategory == type && main.focusedTopic == type && main.sidebarSelection == .topic(type))
        precondition(type.displaysGraph == (type == .people))
        main.openMaterials()
        precondition(main.showingMaterials && main.memoryCategory == nil && main.memoryShortcut == nil)
        precondition(main.sidebarSelection == .page(.memory) && main.tourSpace == nil)
        main.filterLibrary(nil)
        precondition(!main.showingMaterials && main.tourSpace == .memory)
        main.openMaterials()
        main.filterLibrary(type)
        precondition(!main.showingMaterials && main.memoryCategory == type)
    }
    precondition(main.sidebar.visible.count == original.visible.count + MemoryCategory.allCases.count)
    for type in MemoryCategory.allCases {
        main.navigate(.topic(type))
        precondition(main.focusedTopic == type)
        main.navigate(.page(.memory))
        precondition(main.focusedTopic == nil && main.memoryCategory == nil)
        main.filterLibrary(type)
        precondition(main.focusedTopic == nil && main.memoryCategory == type && main.sidebarSelection == .page(.memory))
        main.navigate(.topic(type))
        var layout = main.sidebar
        layout.toggle(.topic(type))
        main.applySidebar(layout)
        precondition(main.focusedTopic == nil && main.memoryCategory == type && main.sidebarSelection == .page(.memory))
        layout.toggle(.topic(type))
        main.applySidebar(layout)
        precondition(main.focusedTopic == nil)
    }
    main.sidebar.move(.topic(.knowledge), to: 0)
    main.sidebar.toggle(.page(.connectors))
    main.sidebar.toggle(.page(.jarvis))
    precondition(main.sidebar.visible.first == .topic(.knowledge) && main.sidebar.visible.contains(.page(.jarvis)))
    let loaded = JarvisStore(dataFolder: test, sidebarDefaults: defaults)
    precondition(main.sidebar == loaded.sidebar)
    loaded.sidebar = original
    precondition(JarvisStore(dataFolder: test, sidebarDefaults: defaults).sidebar == original)
    main.navigate(.page(.memory))
    precondition(main.memoryCategory == nil && main.sidebarSelection == .page(.memory))
    for en in [true, false] {
        let sample = MemoryPreview.records(en)
        let info = MemorySummary.index(sample)
        for row in sample {
            precondition((info.links[row.id] ?? 0) == row.related(in: sample).count)
            precondition(info.counts[row.category] == sample.filter { $0.category == row.category }.count)
        }
    }
    let sample = MemoryPreview.records(false)
    var pool: [MemoryRecord] = []
    for i in 0..<1200 {
        var row = sample[i % sample.count]
        row.id = UUID()
        row.links = Array(pool.suffix(4).map(\.id))
        pool.append(row)
    }
    let before = Date()
    let expected = pool.map { $0.related(in: pool).count }
    let start = Date()
    let info = MemorySummary.index(pool)
    let elapsed = Date().timeIntervalSince(start)
    precondition(pool.map { info.links[$0.id] ?? 0 } == expected)
    print(
        "Sidebar layout, routing, persistence, reset and counts passed. 1200 records, all link counts before/after (ms):",
        start.timeIntervalSince(before) * 1000, elapsed * 1000)
}
