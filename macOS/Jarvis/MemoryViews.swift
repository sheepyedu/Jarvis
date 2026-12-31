import SwiftUI

struct MemorySearch: View {
    @Binding var text: String
    var hint: String
    var body: some View {
        HStack(spacing: 7) {
            Image(deskIcon: "magnifyingglass").foregroundStyle(.secondary)
            TextField(hint, text: $text).textFieldStyle(.plain)
                .onExitCommand { text = "" }
            if !text.isEmpty {
                Button {
                    text = ""
                } label: {
                    Image(deskIcon: "xmark.circle.fill").foregroundStyle(.secondary)
                }
                .deskButtonCursors(.plain)
                .accessibilityLabel(JarvisLanguage.text("清除搜索", "Clear search"))
            }
        }
        .padding(.horizontal, 12).frame(height: 32)
        .background(.quaternary.opacity(0.55), in: Capsule())
        .overlay(Capsule().stroke(.primary.opacity(0.045)))
        .deskSearchRegion()
    }
}

struct MemoryPanel: ViewModifier {
    @Environment(\.colorScheme) var scheme
    var radius: CGFloat = 20
    var selected = false
    var color = Color.clear
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        content
            .background(.regularMaterial, in: shape)
            .background(Color.white.opacity(scheme == .dark ? 0.03 : 0.65), in: shape)
            .background(color.opacity(selected ? 0.3 : 0), in: shape)
            .overlay(shape.stroke(selected ? color.opacity(0.5) : Color.primary.opacity(0.065), lineWidth: 1))
            .shadow(color: Color.black.opacity(selected ? 0.055 : 0.023), radius: 6, x: 0, y: 3)
    }
}

struct MemoryAvatar: View {
    let row: MemoryRecord
    var size: CGFloat = 40
    var tint: Color? = nil
    var color: Color {
        if let tint { return tint }
        if row.category != .people { return row.category.color }
        let palette: [Color] = [
            Color(red: 0.47, green: 0.42, blue: 0.65), Color(red: 0.28, green: 0.55, blue: 0.52),
            Color(red: 0.42, green: 0.54, blue: 0.65), Color(red: 0.73, green: 0.50, blue: 0.32),
            Color(red: 0.60, green: 0.46, blue: 0.59), Color(red: 0.37, green: 0.60, blue: 0.65),
            Color(red: 0.73, green: 0.42, blue: 0.44), Color(red: 0.47, green: 0.57, blue: 0.39),
        ]
        let index = Int(row.id.uuid.15) % palette.count
        return palette[index]
    }
    var body: some View {
        ZStack {
            if row.hasPortrait {
                PersonPortrait(row: row, diameter: size)
                    .overlay(Circle().strokeBorder(.primary.opacity(0.10), lineWidth: 0.8))
            } else if row.category == .people {
                Circle().fill(color.gradient)
                Circle().stroke(.white.opacity(0.3), lineWidth: 1)
                PersonNameLabel(row: row, diameter: size).foregroundStyle(.white)
            } else {
                MemoryMotif(type: row.category).frame(width: size, height: size)
                    .shadow(color: row.category.illustrationTint.opacity(0.14), radius: 2, y: 2)
            }
        }.frame(width: size, height: size)
    }
}

struct MemoryChip: View {
    var title: String
    var color: Color = .secondary
    var icon: String? = nil
    var body: some View {
        HStack(spacing: 4) {
            if let icon { Image(deskIcon: icon).imageScale(.small) }
            Text(title).lineLimit(1)
        }
        .deskFont(.system(size: 11.5, weight: .medium)).foregroundStyle(color)
        .padding(.horizontal, 9).padding(.vertical, 4).background(color.opacity(0.105), in: Capsule())
    }
}

extension MemoryCategory {
    var displaysGraph: Bool { self == .people }
}

/// An inactive board keeps its native controls, but does not resize with the
/// visible chat. The outer SwiftUI layers still own the original crossfade.
private struct VisualBoard: NSViewRepresentable {
    let front: Bool
    let parked: Bool
    let traits: HomeTranscriptHost.Traits
    let reduce: Bool
    let content: AnyView
    class Container: NSView {
        var active = false
        var traits:HomeTranscriptHost.Traits?
        var parked = false
        var visibilityRevision = 0
        var host: NSHostingView<AnyView>?
        override func layout() {
            super.layout()
            if active, host?.frame != bounds { host?.frame = bounds }
        }
        override func accessibilityChildren() -> [Any]? {
            active ? super.accessibilityChildren() : []
        }
        override func hitTest(_ point: NSPoint) -> NSView? {
            active ? super.hitTest(point) : nil
        }
    }
    func makeNSView(context: Context) -> Container {
        let container = Container()
        let view = NSHostingView(rootView: content)
        view.sizingOptions = []
        container.traits = traits
        container.host = view
        container.addSubview(view)
        return container
    }
    func updateNSView(_ view: Container, context: Context) {
        if front != view.active || parked != view.parked {
            view.active = front
            view.parked = parked
            view.visibilityRevision &+= 1
            let ticket = view.visibilityRevision
            if front {
                if let host = view.host, host.superview == nil { view.addSubview(host) }
                view.host?.isHidden = false
                view.needsLayout = true
            } else {
                if let first = view.window?.firstResponder as? NSView, first.isDescendant(of:view) {
                    view.window?.makeFirstResponder(nil)
                }
                // SwiftUI can keep a represented view in the accessibility tree
                // after its opacity reaches zero. Hide it natively once the fade
                // settles. A rapid return invalidates that pending operation.
                DispatchQueue.main.asyncAfter(deadline: .now() + (reduce ? 0 : 0.28)) { [weak view] in
                    guard let view, !view.active, view.visibilityRevision == ticket else { return }
                    view.host?.isHidden = true
                }
            }
        }
        if front, view.traits != traits {
            view.traits = traits
            view.host?.rootView = content
        }
    }
}

struct MemoryView: View {
    @Environment(\.scenePhase) private var boardPhase
    @Environment(\.controlActiveState) private var boardActivity
    @EnvironmentObject private var app: JarvisStore
    @Environment(\.accessibilityReduceMotion) private var reduce
    @State private var sample: Bool
    let active: Bool

    init(sample: Bool = false, active: Bool = true) {
        self.active = active
        _sample = State(initialValue: sample)
    }

    // Retain at most the two most recently visited visual boards while
    // alternating between them. Editors, overview and text search use the
    // regular route. Never prefetch data or run a hidden animation clock.
    @State private var visited: Set<MemoryCategory> = []
    @Environment(\.deskDimming) private var dimming
    @EnvironmentObject private var store: MemoryStore
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        // focusedTopic intentionally becomes nil outside Memory. Retain the
        // original shortcut layout while the board is parked behind a chat.
        let shortcut = app.memoryShortcut.map { app.memoryCategory == $0 && app.sidebar.visible.contains(.topic($0)) } ?? false
        let topic = shortcut ? app.memoryCategory : nil
        let warm = app.memoryCategory == .people || app.memoryCategory == .projects
        let current = warm ? app.memoryCategory : nil
        ZStack {
            if let current {
                ForEach([MemoryCategory.people, .projects].filter { $0 == current || visited.contains($0) }, id:\.self) { board in
                    let front = active && board == current
                    VisualBoard(front: front, parked: !active, traits: .init(scheme:scheme, locale:app.locale, phase:boardPhase, activity:boardActivity), reduce: reduce, content: AnyView(
                        MemoryPage(topic: shortcut ? board : nil, sample: $sample, fixedCategory: board)
                            .deskButtonCursors()
                            .deskMeasurementLayer(embedded: true)
                            .deskTypography()
                            .environment(\.deskDimming, dimming)
                            .padding(.horizontal, DeskInsets.side)
                            .environmentObject(app).environmentObject(store)
                            .environment(\.colorScheme,scheme).environment(\.locale,app.locale)
                            .environment(\.scenePhase,boardPhase).environment(\.controlActiveState,boardActivity)
                            .accessibilityHidden(!front)
                    ))
                        // The native host must include the gutters for hit testing.
                        .padding(.horizontal, -DeskInsets.side)
                        .id(shortcut)
                        .allowsHitTesting(front)
                        .accessibilityHidden(!front)
                        .opacity(board == current ? 1 : 0)
                }
            } else {
                MemoryPage(topic: topic, sample: $sample).id(topic).transition(.opacity)
            }
        }
        .task(id: active && !sample && !shortcut) {
            // The count is visible before the first visit to the Materials card.
            if active && !sample && !shortcut { await app.materials.reload(english: app.english) }
        }
        .onChange(of: active) { _, shown in
            if !shown { sample = false }
        }
        .onChange(of: current, initial: true) { _, next in
            if let next {
                if !visited.contains(next) { visited.insert(next) }
            } else if !visited.isEmpty { visited.removeAll() }
        }
        .animation(reduce ? nil : .smooth(duration: 0.25), value: current)
        .animation(reduce ? nil : .easeInOut(duration: 0.19), value: topic)
    }
}

private struct MemoryDreamSummary: View {
    @EnvironmentObject private var app: JarvisStore
    @ObservedObject private var runtime = DreamRuntime.shared

    var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { context in
            let today = DreamDaySummary(history: runtime.history, day: context.date)
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Label(app.t("今日脉络", "Today at a glance"), deskIcon: "moon.stars").deskFont(.headline)
                    Spacer()
                    if runtime.running != nil { ProgressView().controlSize(.small) }
                    Button(app.t("整理", "Dreaming")) { open(0) }.buttonStyle(QuietPill(compact: true))
                }
                Text(verbatim: today.digest ?? today.review ?? app.t("今天还没有整理记录。", "No summary yet today."))
                    .lineLimit(4).frame(maxWidth: .infinity, alignment: .leading)
                HStack(spacing: 15) {
                    Button(app.t("\(today.events) 条记录 · \(today.sources.count) 个来源",
                                 "\(today.events) events · \(today.sources.count) sources")) { open(1) }
                    Spacer()
                    Button(app.t("待回应", "Inbox")) { open(2) }
                    Button(app.t("运行记录", "Run history")) { open(3) }
                }.deskButtonCursors(.link).deskFont(.callout)
            }.padding(16).modifier(MemoryPanel(radius: 16))
                .deskMeasure("今日脉络", .region)
        }
    }

    private func open(_ page: Int) {
        app.dreamDay = Calendar.current.startOfDay(for: Date())
        app.dreamStartPage = page
        app.mode = .dream
        app.section = .jarvis
    }
}

private struct MemoryPage: View {
    @EnvironmentObject var app: JarvisStore
    @EnvironmentObject var store: MemoryStore
    @Environment(\.accessibilityReduceMotion) private var reduce
    let topic: MemoryCategory?
    let fixedCategory: MemoryCategory?
    private var foreground: Bool {
        guard let fixedCategory else { return true }
        return app.section == .memory && app.memoryCategory == fixedCategory
    }
    @Binding private var preview: Bool
    @State private var search = ""
    private var term: String { search.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var category: MemoryCategory? {
        get { fixedCategory ?? topic ?? app.memoryCategory }
        nonmutating set { app.filterLibrary(newValue) }
    }
    @State private var showPrivate = false
    @State private var stateFilter: Int?
    @State private var refinement = TopicRefinement()
    @State private var rankedOrder: TopicOrder = .priority
    @State private var standardOrder: TopicOrder = .recent
    @State private var grid = false
    @State private var compactTopic = false
    @State private var compactCards = false
    @State private var selected: MemoryRecord?
    @State private var jump: TaskDestination?
    @State private var highlighted: UUID?
    @State private var create: MemoryRecord?
    init(topic: MemoryCategory?, sample: Binding<Bool>, fixedCategory: MemoryCategory? = nil) {
        self.topic = topic
        self.fixedCategory = fixedCategory
        _preview = sample
    }

    private var library: [MemoryRecord] {
        preview ? MemoryPreview.records(app.english) : store.records
    }
    private var ranked: Bool { category == .tasks || category == .knowledge }
    private func filtered(_ library: [MemoryRecord]) -> [MemoryRecord] {
        let key = term
        let category = self.category
        let english = app.english
        let index = category == .tasks && refinement.project != .unchanged ? TopicIndex(library) : nil
        return library.filter {
            ($0.category == category || category == nil)
                && (key.isEmpty || $0.searchText(english).localizedCaseInsensitiveContains(key))
                && (!showPrivate || $0.isPrivate)
                && (category == nil || (refinement.matches($0) && refinement.includes($0, index: index)))
        }.sorted(by: (ranked ? rankedOrder : standardOrder).precedes)
    }
    private func newMemory() {
        let type = category ?? .knowledge
        var parent: MemoryRecord?
        if type == .tasks, case .project(let id) = refinement.project {
            parent = library.first { $0.id == id && $0.category == .projects }
        }
        create = refinement.applying(to: TopicActions.draft(type, state: stateFilter, linkedTo: parent))
    }
    private var board: MemoryCategory? {
        guard let category, category != .people else { return nil }
        return category
    }
    private func clearFilters() {
        search = ""
        stateFilter = nil
        showPrivate = false
        refinement = TopicRefinement()
    }
    private func reset() {
        clearFilters()
        if topic == nil { category = nil }
    }
    var body: some View {
        Group {
            if topic == .people {
                // This is the entire pane, without an outer scroll view or a second list.
                PeopleView(
                    librarySample: preview, query: term, resetSearch: { search = "" }, standaloneSearch: $search, managedVisibility: fixedCategory != nil)
            } else {
                libraryPage
            }
        }
        .task(id: app.searchMemoryID) {
            guard foreground, let id = app.searchMemoryID else { return }
            preview = false
            clearFilters()
            guard category != .people else { return }
            guard let row = store.records.first(where: { $0.id == id && !$0.isPrivate && !$0.isFrozen && $0.category == category }) else { return }
            selected = row
            app.searchMemoryID = nil
        }
        .deskAlert(app.t("暂时无法读写记忆文件", "Could not read or write memories"), isPresented: Binding(get: { store.error && foreground }, set: { if foreground { store.error = $0 } })) {
            DeskAlertButton(app.t("知道了", "OK"), isDefault: true) {}
        } message: {
            Text(
                app.t(
                    "请确认本机文件权限与可用空间。原有记录未被覆盖。",
                    "Check local permissions and disk space. Existing entries were preserved."))
        }
    }
    private var libraryPage: some View {
        let pool = library
        let materials = topic == nil && fixedCategory == nil && !preview && app.showingMaterials
        let results = materials || category == .people ? [] : filtered(pool)
        let matches = stateFilter.map { state in results.filter { $0.topicFilterState == state } } ?? results
        let summary = MemorySummary.index(pool, includeLinks: !materials && category != .people && (board == nil || compactTopic))
        return VStack(spacing: 14) {
            if topic == nil {
                let faces = Array(pool.lazy.filter(\.hasPortrait).prefix(2))
                let minimumWidth: CGFloat = app.english ? 780 : 638
                HStack(spacing: 8) {
                    LibraryTile(count: pool.count, active: !materials && category == nil,
                                english: app.english, compact: compactCards, choose: reset)
                    ForEach(MemoryCategory.allCases) { type in
                        CategoryTile(
                            type: type, count: summary.counts[type] ?? 0,
                            portraits: type == .people ? faces : [],
                            active: category == type, pinned: app.sidebar.visible.contains(.topic(type)),
                            english: app.english, compact: compactCards,
                            choose: {
                                if category == type {
                                    reset()
                                } else {
                                    category = type
                                }
                            }, pin: { app.toggleShortcut(.topic(type)) })
                    }
                    if !preview {
                        MaterialsTile(library: app.materials, active: materials,
                                      english: app.english, compact: compactCards) {
                            if materials { reset() } else { app.openMaterials() }
                        }
                    }
                }
                .onGeometryChange(for: Bool.self) { $0.size.width < minimumWidth } action: { compactCards = $0 }
                .deskMeasure("记忆分类栏", .region)
                .padding(.top, 1)
            }
            if materials {
                MaterialsView(library: app.materials)
            } else if category == .people {
                PeopleView(
                    librarySample: preview, query: term, resetSearch: { search = "" }, standaloneSearch: $search, managedVisibility: fixedCategory != nil
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity).id("memory-people")
            } else {
                toolbar(results).deskMeasure("记忆工具栏", .region).padding(.horizontal, 1)
                if board == .projects {
                    Picker(app.t("项目类型", "Project type"), selection: $refinement.projectType) {
                        Text(app.t("全部", "All")).tag(ProjectType?.none)
                        ForEach(ProjectType.allCases, id: \.self) { type in
                            Text(type.label(app.english)).tag(Optional(type))
                        }
                    }
                    .deskPageTabs().frame(maxWidth: 390)
                    .deskMeasure("项目分类分页", .control)
                }
                if let board, ranked, !results.isEmpty || refinement.active {
                    TopicRefinementBar(type: board, selection: $refinement,
                        projects: board == .tasks ? pool.filter { $0.category == .projects }.sorted(by: TopicOrder.title.precedes) : [],
                        count: matches.count)
                }
                GeometryReader { viewport in
                    ScrollViewReader { reader in
                        DeskScrollView {
                            LazyVStack(alignment: .leading, spacing: 14) {
                                if category == nil && !preview {
                                    MemoryDreamSummary()
                                    MemoryChat().deskMeasure("记忆对话框", .region).padding(.horizontal, 4)
                                }
                                if matches.isEmpty && term.isEmpty && !showPrivate && !preview && stateFilter == nil
                                    && !refinement.active
                                {
                                    empty.frame(maxWidth: .infinity, minHeight: max(280, viewport.size.height - 12))
                                } else if matches.isEmpty {
                                    ContentUnavailableView {
                                        Label(
                                            app.t("没有匹配的记忆", "No matching memories"), deskIcon: "magnifyingglass")
                                    } actions: {
                                        Button(app.t("清除筛选", "Clear filters")) { clearFilters() }
                                    }.frame(maxWidth: .infinity, minHeight: 175)
                                } else if let board, !compactTopic || board == .projects || board == .tasks {
                                    MemoryTopicBoard(
                                        type: board, items: matches, results: results, library: pool,
                                        state: $stateFilter,
                                        actions: TopicActions(
                                            preview: preview, open: { selected = $0 },
                                            add: { create = refinement.applying(to: $0) }),
                                        compact: compactTopic, searching: !term.isEmpty, highlighted: highlighted, membership: refinement.project
                                    )
                                    .padding(4)
                                    .id(board)
                                } else {
                                    LazyVGrid(
                                        columns: board == nil && grid
                                            ? [GridItem(.adaptive(minimum: 235), spacing: 14)]
                                            : [GridItem(.flexible())],
                                        spacing: board == nil && grid ? 14 : 8
                                    ) {
                                        ForEach(matches) { item in
                                            MemoryTile(
                                                item: item, grid: board == nil && grid,
                                                links: summary.links[item.id] ?? 0,
                                                focused: board != nil
                                            ) {
                                                selected = item
                                            }
                                        }
                                    }.padding(4)
                                }
                            }.padding(.horizontal, 1).id("memory-content")
                        }
                        .deskScrollGutters()
                        .scrollBounceBehavior(.basedOnSize)
                        .task(id: app.taskDestination?.id) {
                            guard category == .tasks, let target = app.taskDestination else { return }
                            preview = target.sample
                            clearFilters()
                            compactTopic = false
                            highlighted = target.task
                            try? await Task.sleep(for: .milliseconds(170))
                            guard !Task.isCancelled, app.taskDestination?.id == target.id else { return }
                            if let row = library.first(where: { $0.id == target.task && $0.category == .tasks }) {
                                reader.scrollTo(row.id, anchor: .center)
                                selected = row
                            }
                            app.taskDestination = nil
                        }
                        .onChange(of: category) { _, _ in reader.scrollTo("memory-content", anchor: .top) }
                        .onChange(of: term) { _, _ in reader.scrollTo("memory-content", anchor: .top) }
                        .onChange(of: stateFilter) { _, _ in reader.scrollTo("memory-content", anchor: .top) }
                        .onChange(of: refinement) { _, _ in reader.scrollTo("memory-content", anchor: .top) }
                        .onChange(of: ranked ? rankedOrder : standardOrder) { _, _ in
                            reader.scrollTo("memory-content", anchor: .top)
                        }
                    }
                }
            }
        }
        .animation(reduce ? nil : .smooth(duration: 0.25), value: category)
        .animation(reduce ? nil : .smooth(duration: 0.27), value: grid)
        .animation(reduce ? nil : .smooth(duration: 0.28), value: preview)
        .onChange(of: category) { _, _ in
            clearFilters()
            compactTopic = false
        }
        .onDisappear {
            if fixedCategory != nil {
                if !search.isEmpty || stateFilter != nil || showPrivate || refinement.active { clearFilters() }
                if compactTopic { compactTopic = false }
            }
        }
        .onChange(of: preview) { _, _ in clearFilters() }
        .deskSheet(item: $create) { item in
            MemoryEditor(initial: item, fixedTopic: board != nil) { saved in
                if let board, saved.category != board { return }
                if saved.category != topic { category = saved.category }
                search = ""
                showPrivate = false
                if saved.state != stateFilter { stateFilter = nil }
                if !refinement.matches(saved) { refinement = TopicRefinement() }
            }
        }
        .deskSheet(
            item: $selected,
            onDismiss: {
                if let target = jump {
                    jump = nil
                    app.taskDestination = target
                    app.navigate(.topic(.tasks))
                } else {
                    highlighted = nil
                }
            }
        ) { item in
            MemoryDetail(
                initial: item, preview: preview,
                onTask: { row in
                    jump = TaskDestination(task: row.id, sample: preview)
                })
        }
    }

    private var searchHint: String {
        switch category {
        case .people: app.t("搜索人物", "Search people")
        case .projects: app.t("搜索项目", "Search projects")
        case .tasks: app.t("搜索任务", "Search tasks")
        case .knowledge: app.t("搜索知识", "Search knowledge")
        case .life: app.t("搜索生活记录", "Search life entries")
        case nil: app.t("搜索记忆", "Search memories")
        }
    }

    private func toolbar(_ results: [MemoryRecord]) -> some View {
        HStack(spacing: 10) {
            if preview {
                Button {
                    preview = false
                    reset()
                } label: {
                    Label(app.t("退出示例", "Exit preview"), deskIcon: "xmark.circle.fill")
                }.buttonStyle(QuietPill(compact: true))
            } else if topic == nil {
                Text(
                    category == .people
                        ? app.t("人物记忆", "People notes")
                        : (category?.name(app.english) ?? app.t("记忆更新", "Memory updates"))
                ).deskFont(
                    .system(size: 17, weight: .semibold))
                Text(String(results.count)).foregroundStyle(.secondary).monospacedDigit()
                if category == nil, let days = DreamRuntime.shared.history.baselineDays {
                    MemoryChip(
                        title: app.t("时间线 \(days) 天", "\(days)-day timeline"), color: .indigo,
                        icon: "clock.arrow.circlepath")
                }
                if category != nil {
                    Button {
                        reset()
                    } label: {
                        Image(deskIcon: "xmark.circle.fill")
                    }.deskButtonCursors(.plain).foregroundStyle(.secondary)
                        .accessibilityLabel(app.t("清除分类", "Clear category"))
                }
            }
            if let board, !results.isEmpty || stateFilter != nil || board == .knowledge {
                TopicFilters(type: board, results: results, selection: $stateFilter, english: app.english)
            }
            Spacer(minLength: 4)
            MemorySearch(text: $search, hint: searchHint).frame(
                minWidth: 125, idealWidth: 210, maxWidth: 250)
                .deskMeasure("记忆搜索框", .control)
            let toList = board == nil ? grid : !compactTopic
            DeskBarGroup {
                DeskMenu(bar: true) {
                    if board != .life || compactTopic {
                        let order = ranked ? $rankedOrder : $standardOrder
                        if ranked {
                            DeskMenuChoice(app.t("重要优先", "By importance"), icon: "flag",
                                           selected: order.wrappedValue == .priority) { order.wrappedValue = .priority }
                        }
                        DeskMenuChoice(app.t("最近更新", "Recently updated"), icon: "clock.arrow.circlepath",
                                       selected: order.wrappedValue == .recent) { order.wrappedValue = .recent }
                        DeskMenuChoice(app.t("按名称", "By title"), icon: "list.bullet",
                                       selected: order.wrappedValue == .title) { order.wrappedValue = .title }
                        DeskMenuSeparator()
                    }
                    DeskMenuToggle(isOn: $showPrivate) { Label(app.t("仅私密", "Private only"), deskIcon: "lock") }
                    DeskMenuSeparator()
                    DeskMenuToggle(isOn: $preview) { Label(app.t("查看示例", "Sample library"), deskIcon: "square.stack.3d.up") }
                } label: {
                    Image(deskIcon: showPrivate ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease")
                }
                .deskTooltip(app.t("排序与筛选", "Sort and filter"))
                .accessibilityIdentifier("memory.sortFilter")
                DeskBarButton(toList ? "list.bullet" : "square.grid.2x2",
                              toList ? app.t("列表视图", "List view") : app.t("分类视图", "Category view")) {
                    if board != nil { compactTopic.toggle() } else { grid.toggle() }
                }
            }
            if !preview {
                if board == .projects || board == .tasks { AutoArchiveButton() }
                Button(action: newMemory) { Label(app.t("新建", "New"), deskIcon: "plus") }
                    .buttonStyle(QuietPill(compact: true))
                    .deskMeasure("新建记忆", .control)
            }
        }
    }

    private var emptyCopy: (String, String, String) {
        switch category {
        case .people:
            return (
                app.t("记下一个人", "Remember someone"),
                app.t(
                    "记录你们的关系、共同经历和值得跟进的约定。", "Capture your relationship, shared moments and promises to follow up on."
                ),
                app.t("添加人物", "Add person")
            )
        case .projects:
            return (
                app.t("创建第一个项目", "Start your first project"),
                app.t("从目标开始，记录分工、里程碑和下一步。", "Keep track of goals, ownership, milestones and next steps."),
                app.t("添加项目", "Add project")
            )
        case .tasks:
            return (
                app.t("记下待办与承诺", "Keep track of commitments"),
                app.t("记录要做什么、由谁负责、何时交付。", "Capture what needs doing, who owns it and when it’s due."),
                app.t("添加任务", "Add task")
            )
        case .knowledge:
            return (
                app.t("留下第一条笔记", "Capture an idea"),
                app.t("保存一个发现，也记下得出结论的依据。", "Keep a discovery and the evidence behind it together."),
                app.t("添加笔记", "Add note")
            )
        case .life:
            return (
                app.t("记录生活里的片刻", "Keep a moment from your day"),
                app.t(
                    "写下习惯、计划或重要日期，生活记忆默认私密。",
                    "Save habits, plans or important dates. Life entries are private by default."),
                app.t("添加记录", "Add entry")
            )
        case nil:
            return (
                app.t("从第一条记忆开始", "Create your first memory"),
                app.t("记下一个人、一项决定，或今天不想忘记的事。", "Keep a person, a decision or a moment you want to remember."),
                app.t("添加记忆", "Add memory")
            )
        }
    }

    private var empty: some View {
        let copy = emptyCopy
        return VStack(spacing: 0) {
            MemoryIllustration(category: category)
                .padding(.bottom, 15)
            Text(copy.0)
                .deskFont(.system(size: 20, weight: .semibold))
            Text(copy.1)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 9)
            HStack(spacing: 12) {
                Button(app.t("查看示例", "Explore sample")) { preview = true }
                    .buttonStyle(QuietPill())
                Button(action: newMemory) {
                    Label(copy.2, deskIcon: "plus")
                        .fontWeight(.medium)
                }.buttonStyle(QuietPill())
            }.controlSize(.large).padding(.top, 22)
        }
        .padding(.horizontal, 24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Each page offers only the statuses that exist in the current result set.
/// Keep the selection visible even if a text search temporarily has no matches.
private struct TopicFilters: View {
    let type: MemoryCategory
    let results: [MemoryRecord]
    @Binding var selection: Int?
    let english: Bool

    var body: some View {
        let states = type.states
        let counts = results.reduce(into: [Int: Int]()) { $0[$1.topicFilterState, default: 0] += 1 }
        let choices: [Int?] = [nil] + states.indices.filter { counts[$0] != nil || selection == $0 }.map { $0 }
        let title: (Int?) -> String = { index in
            guard let index, states.indices.contains(index) else {
                if type == .knowledge { return english ? "All knowledge" : "全部知识" }
                return english ? "All" : "全部"
            }
            if type == .projects && index == 4 { return english ? "Inactive" : "归档与搁置" }
            return english ? states[index].1 : states[index].0
        }
        let count: (Int?) -> Int = { i in i.map { counts[$0] ?? 0 } ?? results.count }
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 3) {
                ForEach(choices, id: \.self) { state in
                    let current = state == selection
                    Button {
                        selection = state
                    } label: {
                        HStack(spacing: 6) {
                            Text(title(state)).deskFont(.system(size: 13, weight: current ? .semibold : .regular))
                            Text(String(count(state))).deskFont(.caption).monospacedDigit().foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, 11).frame(height: 29)
                        .foregroundStyle(current ? Color.primary : Color.secondary)
                        .background(type.illustrationTint.opacity(current ? 0.16 : 0), in: Capsule())
                        .contentShape(Capsule())
                    }
                    .deskButtonCursors(.plain)
                    .accessibilityAddTraits(current ? .isSelected : [])
                }
            }
            .padding(3).background(.regularMaterial, in: Capsule())
            .overlay(Capsule().strokeBorder(.primary.opacity(0.06))).fixedSize()
            DeskMenu(indicator: true) {
                ForEach(choices, id: \.self) { state in
                    DeskMenuAction {
                        selection = state
                    } label: {
                        let name = title(state) + "  " + String(count(state))
                        if state == selection { Label(name, deskIcon: "checkmark") } else { Text(name) }
                    }
                }
            } label: {
                Text(title(selection) + "  " + String(count(selection)))
            }.fixedSize()
                .padding(.horizontal, 11).frame(height: 30)
                .background(type.illustrationTint.opacity(0.13), in: Capsule())
        }
    }
}

struct MemoryTile: View {
    @EnvironmentObject var app: JarvisStore
    @Environment(\.accessibilityReduceMotion) var reduce
    @Environment(\.colorScheme) private var scheme
    let item: MemoryRecord
    let grid: Bool
    let links: Int
    let focused: Bool
    var topicPreview = false
    let action: () -> Void
    @State private var hovered = false
    private var accent: Color {
        if item.category == .projects { return item.topicInk }
        guard focused else { return item.category.color }
        let tint = item.category.illustrationTint
        return scheme == .dark ? tint.mix(with: .white, by: 0.24) : tint.mix(with: .black, by: 0.29)
    }
    private var stateLabel: some View {
        MemoryChip(
            title: item.topicStatus(app.english), color: accent,
            icon: item.category == .projects ? item.projectSymbol : nil)
    }
    private var context: (icon: String, text: String)? {
        guard focused else { return nil }
        let detail: (String, String?)
        switch item.category {
        case .projects: detail = ("arrow.right.circle", item.fields["3"] ?? item.fields["2"])
        case .tasks: detail = ("calendar", item.fields["3"])
        case .knowledge: detail = ("bookmark", item.source.isEmpty ? item.fields["0"] : item.source)
        case .life: detail = ("mappin.and.ellipse", item.fields["2"])
        case .people: return nil
        }
        guard let text = detail.1, !text.isEmpty else { return nil }
        return (detail.0, text)
    }
    private func caption(_ context: (icon: String, text: String)) -> some View {
        HStack(spacing: 6) {
            Image(deskIcon: context.icon)
            Text(context.text).lineLimit(1)
        }.deskFont(.subheadline).foregroundStyle(.secondary)
    }
    var body: some View {
        let showsChat = focused && !grid && (item.category == .projects || item.category == .tasks)
        Button(action: action) {
            Group {
                if grid {
                    VStack(alignment: .leading, spacing: 7) {
                        HStack(spacing: 8) {
                            MemoryAvatar(row: item, size: 30)
                            if let context {
                                caption(context)
                            } else {
                                Text(item.category.name(app.english)).foregroundStyle(.secondary).deskFont(.subheadline)
                            }
                            Spacer()
                            flags
                        }
                        Text(item.title).deskFont(.system(size: 16, weight: .semibold)).lineLimit(1)
                        Text(item.previewText.isEmpty ? item.stateName(app.english) : item.previewText)
                            .lineLimit(2, reservesSpace: true).lineSpacing(3).multilineTextAlignment(.leading)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Spacer(minLength: 0)
                        HStack(spacing: 9) {
                            stateLabel
                            Spacer()
                            if links > 0 { Label(String(links), deskIcon: "link") }
                            Text(item.formattedDate(app.english))
                        }.deskFont(.caption).foregroundStyle(.secondary)
                    }.frame(maxWidth: .infinity, minHeight: 146, maxHeight: 146, alignment: .topLeading)
                } else {
                    HStack(spacing: 14) {
                        MemoryAvatar(row: item, size: 36)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(item.title).deskFont(.system(size: 14, weight: .medium)).lineLimit(1)
                            Text(item.previewText.isEmpty ? item.category.name(app.english) : item.previewText)
                                .lineLimit(1).foregroundStyle(.secondary)
                            if let context { caption(context) }
                        }
                        Spacer()
                        flags
                        if item.category == .projects { ProjectTypeBadge(row: item) }
                        if focused && item.category == .tasks { TopicDomainLabel(area: item.topicArea) }
                        if focused && (item.category == .tasks || item.category == .knowledge) {
                            TopicRankBadge(rank: item.topicRank)
                        }
                        stateLabel
                        Text(item.formattedDate(app.english)).foregroundStyle(.secondary).frame(
                            width: 64, alignment: .trailing)
                    }
                }
            }.padding(.trailing, showsChat ? 34 : 0)
                .padding(grid ? 16 : 13)
                .modifier(MemoryPanel(radius: grid ? 19 : 15, selected: hovered, color: accent))
                .deskMeasure("记忆条目", .region)
                .contentShape(Rectangle())
        }
        .deskButtonCursors(.plain)
        .onHover { on in withAnimation(reduce ? nil : .easeOut(duration: 0.15)) { hovered = on } }
        .overlay(alignment: .bottomTrailing) {
            if showsChat {
                TopicChatButton(row: item, preview: topicPreview).padding(.trailing, 11).padding(.bottom, 9)
            }
        }
    }
    @ViewBuilder var flags: some View {
        if item.isPrivate { Image(deskIcon: "lock.fill").foregroundStyle(.secondary).imageScale(.small) }
        if item.pinned {
            Image(deskIcon: "pin.fill").foregroundStyle(app.accent).imageScale(.small).rotationEffect(.degrees(30))
        }
    }
}

/// Count each related record once even if linked from both ends.
/// No scanning or sorting the entire collection for each tile or hover.
struct MemorySummary {
    var counts: [MemoryCategory: Int] = [:]
    var links: [UUID: Int] = [:]
    static func index(_ rows: [MemoryRecord], includeLinks: Bool = true) -> Self {
        var result = Self()
        if !includeLinks {
            for row in rows { result.counts[row.category, default: 0] += 1 }
            return result
        }
        let valid = Set(rows.map(\.id))
        var pairs = [UUID: Set<UUID>]()
        for row in rows {
            result.counts[row.category, default: 0] += 1
            for other in row.links where valid.contains(other) {
                pairs[row.id, default: []].insert(other)
                pairs[other, default: []].insert(row.id)
            }
        }
        result.links = pairs.mapValues(\.count)
        return result
    }
}

private struct MaterialsTile: View {
    @ObservedObject var library: MaterialLibrary
    let active, english, compact: Bool
    let choose: () -> Void

    var body: some View {
        LibraryTile(count: library.records.count, active: active, english: english,
                    compact: compact, materials: true, choose: choose)
    }
}

private struct LibraryTile: View {
    let count: Int
    let active, english, compact: Bool
    var materials = false
    let choose: () -> Void
    @EnvironmentObject private var app: JarvisStore
    @State private var over = false
    var body: some View {
        let title = materials ? app.t("资料", "Materials") : app.t("总览", "Overview")
        let color = app.accent
        let shape = RoundedRectangle(cornerRadius: 19, style: .continuous)
        Button(action: choose) {
            VStack(alignment: compact ? .center : .leading, spacing: 0) {
                HStack(spacing: english ? 4 : 7) {
                    if !compact {
                        Image(deskIcon: materials ? "folder.fill" : "square.grid.2x2.fill")
                            .font(.system(size: english ? 19 : 21, weight: .medium)).symbolRenderingMode(.hierarchical)
                            .foregroundStyle(color).frame(width: english ? 25 : 31, height: 33)
                    }
                    VStack(alignment: compact ? .center : .leading, spacing: 2) {
                        Text(title).deskFont(.system(size: english ? 12.5 : 14, weight: .semibold)).lineLimit(1)
                            .minimumScaleFactor(0.8)
                        Text(String(count)).deskFont(.system(size: 11.5, weight: .medium, design: .rounded))
                            .monospacedDigit().foregroundStyle(.secondary)
                    }
                    if !compact { Spacer(minLength: 0) }
                }.frame(height: 33).padding(.horizontal, compact ? 4 : 8).padding(.top, 9).padding(.bottom, 1)
                HStack(spacing: 6) {
                    Rectangle().fill(color.opacity(0.14)).frame(height: 1)
                    Image(deskIcon: materials ? "doc.on.doc" : "clock.arrow.circlepath").font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(color)
                    Rectangle().fill(color.opacity(0.14)).frame(height: 1)
                }.padding(.horizontal, 13).frame(height: 25).padding(.bottom, 5)
            }.frame(maxWidth: .infinity).contentShape(shape)
        }.deskButtonCursors(.plain)
            .background(shape.fill(color.opacity(active ? 0.13 : (over ? 0.09 : 0.035))))
            .overlay(
                shape.strokeBorder(
                    active ? color.opacity(0.75) : Color.primary.opacity(0.1), lineWidth: active ? 1.4 : 1)
            )
            .onHover { over = $0 }
            .accessibilityIdentifier(materials ? "memory.materials" : "memory.overview").accessibilityLabel(title).accessibilityValue(String(count))
            .accessibilityAddTraits(active ? .isSelected : [])
    }
}

private struct CategoryTile: View {
    let type: MemoryCategory
    let count: Int
    let portraits: [MemoryRecord]
    let active, pinned, english, compact: Bool
    let choose, pin: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduce
    @Environment(\.colorScheme) private var scheme
    @State private var over = false
    @State private var pinOver = false
    var body: some View {
        let tone = type.illustrationTint
        let shape = RoundedRectangle(cornerRadius: 19, style: .continuous)
        let dark = scheme == .dark
        let pinLabel =
            english
            ? (pinned ? "Remove \(type.name(true)) from sidebar" : "Add \(type.name(true)) to sidebar")
            : (pinned ? "从侧边栏移除\(type.name(false))" : "将\(type.name(false))添加到侧边栏")
        return VStack(spacing: 0) {
            Button(action: choose) {
                HStack(spacing: english ? 4 : 7) {
                    if !compact {
                        Group {
                            if portraits.isEmpty {
                                MemoryMotif(type: type)
                            } else {
                                ZStack {
                                    ForEach(Array(portraits.enumerated()), id: \.element.id) { i, person in
                                        PersonPortrait(row: person, diameter: portraits.count == 1 ? 30 : 24)
                                            .overlay(
                                                Circle().strokeBorder((dark ? Color(white: 0.19) : .white), lineWidth: 1)
                                            )
                                            .offset(
                                                x: portraits.count == 1 ? 0 : i == 0 ? 5 : -5,
                                                y: portraits.count == 1 ? 0 : i == 0 ? -3 : 3)
                                    }
                                }
                            }
                        }
                        .frame(width: english ? 25 : 31, height: 33)
                        .shadow(color: tone.opacity(active || over ? 0.24 : 0.1), radius: 3, y: 2)
                        .scaleEffect(over && !reduce ? 1.06 : 1)
                    }
                    VStack(alignment: compact ? .center : .leading, spacing: 2) {
                        Text(type.name(english)).deskFont(.system(size: english ? 12.5 : 14, weight: .semibold))
                            .lineLimit(1).minimumScaleFactor(0.77)
                        Text(String(count)).deskFont(.system(size: 11.5, weight: .medium, design: .rounded))
                            .monospacedDigit().foregroundStyle(.secondary)
                    }
                    if !compact { Spacer(minLength: 0) }
                }.frame(height: 33).padding(.horizontal, compact ? 4 : 8).padding(.top, 9).padding(.bottom, 1)
                    .frame(maxWidth: .infinity)
                    .contentShape(shape)
            }
            .deskButtonCursors(.plain)
            .accessibilityLabel(type.name(english))
            .accessibilityValue(String(count))
            .accessibilityAddTraits(active ? .isSelected : [])
            .onHover { over = $0 }
            Button(action: pin) {
                HStack(spacing: 6) {
                    Rectangle().fill(tone.opacity(0.16)).frame(height: 1)
                    Image(deskIcon: pinned ? "checkmark" : "plus")
                        .font(.system(size: 10.5, weight: .bold))
                        .foregroundStyle(pinned ? .white : tone)
                        .contentTransition(.symbolEffect(.replace))
                        .frame(width: 20, height: 20)
                        .background(tone.opacity(pinned ? 1 : pinOver ? 0.26 : 0.135), in: Circle())
                        .scaleEffect(pinOver && !reduce ? 1.12 : 1)
                    Rectangle().fill(tone.opacity(0.16)).frame(height: 1)
                }.frame(height: 25).padding(.horizontal, 13).padding(.bottom, 5).contentShape(Rectangle())
            }.deskButtonCursors(.plain)
                .onHover { pinOver = $0 }
                .help(pinLabel).accessibilityLabel(pinLabel)
        }
        .background {
            shape.fill(Color.white.opacity(dark ? 0.04 : 0.56))
                .overlay(
                    shape.fill(
                        LinearGradient(
                            colors: [
                                tone.opacity(active ? 0.22 : over ? 0.145 : 0.062),
                                tone.opacity(active ? 0.08 : 0.01),
                            ],
                            startPoint: .topLeading, endPoint: .bottomTrailing))
                )
                .overlay(
                    shape.strokeBorder(
                        active ? tone.opacity(0.85) : over ? tone.opacity(0.37) : .primary.opacity(0.08),
                        lineWidth: active ? 1.4 : 0.85)
                )
                .shadow(color: tone.opacity(active ? 0.12 : 0.04), radius: 6, y: 3)
        }
        .animation(reduce ? nil : .smooth(duration: 0.16), value: over)
        .animation(reduce ? nil : .smooth(duration: 0.16), value: pinOver)
        .animation(reduce ? nil : .smooth(duration: 0.20), value: pinned)
    }
}
