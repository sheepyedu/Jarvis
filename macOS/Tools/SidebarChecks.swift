import Foundation

@MainActor func checkSidebar(at test: URL) throws {
    let suite = "local.jarvis.sidebar.check." + UUID().uuidString
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    defaults.set(["work", "jarvis"], forKey: "jarvis.sidebar.items.v1")
    precondition(SidebarLayout.load(defaults).visible == [.page(.work), .page(.jarvis), .todos, .review])
    defaults.set(["work", "materials", "jarvis", "memory.life"], forKey: SidebarLayout.key)
    let migrated = SidebarLayout.load(defaults)
    precondition(migrated.visible == [.page(.work), .page(.memory), .page(.jarvis), .topic(.life)])
    precondition(defaults.stringArray(forKey: SidebarLayout.key) == ["work", "memory", "jarvis", "memory.life"])
    precondition(SidebarLayout.load(defaults) == migrated)
    defaults.set(["materials", "work", "jarvis", "memory"], forKey: SidebarLayout.key)
    precondition(SidebarLayout.load(defaults).visible == [.page(.work), .page(.jarvis), .page(.memory)])
    precondition(!SidebarLink.all.contains { $0.id == "materials" })
    defaults.removePersistentDomain(forName: suite)
    let main = JarvisStore(dataFolder: test, sidebarDefaults: defaults)
    let original = SidebarLayout()
    precondition(
        main.sidebar == original && original.visible == [.page(.jarvis), .page(.memory), .todos, .review, .page(.connectors), .page(.work)] && !original.visible.contains(.topic(.people)))
    precondition(SidebarLayout(ids: ["missing", "work"]) == original)
    precondition(
        SidebarLayout(ids: ["jarvis", "work", "work", "invalid"]).visible == [.page(.jarvis), .page(.work)])
    main.navigate(.todos)
    precondition(main.section == .jarvis && main.mode == .tasks && main.sidebarSelection == .todos)
    main.navigate(.review)
    precondition(main.mode == .review && main.sidebarSelection == .review)
    main.navigate(.page(.jarvis))
    precondition(main.mode == .chat && main.chatID == nil && main.composing)
    main.draft = "not yet sent"
    main.startNewChat()
    precondition(main.draft.isEmpty && main.unsentChats.count == 1)
    main.resumeUnsentChat(main.unsentChats[0].id)
    precondition(main.draft == "not yet sent" && main.unsentChats.isEmpty)
    main.draft = ""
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
    precondition(main.sidebar.visible.count == 11)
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
