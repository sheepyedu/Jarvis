import SwiftUI

/// Semantic pairs keep native contrast in inspectors and in the parked boards'
/// separate NSHostingViews. Use SF Mono for quantities, system text for labels.
enum MemoryPalette {
    private static func pair(_ light: Int, _ dark: Int) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let value = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: CGFloat(value >> 16) / 255, green: CGFloat(value >> 8 & 255) / 255,
                           blue: CGFloat(value & 255) / 255, alpha: 1)
        })
    }

    static let ink = pair(0x1D1D20, 0xF1F1F4)
    static let muted = pair(0x67676F, 0xBDBDC7)
    static let paper = pair(0xFFFFFF, 0x222225)
    static let soft = pair(0xF7F7F9, 0x2C2C30)
    static let hover = pair(0xF2F3F6, 0x35353B)
    static let line = pair(0xE5E5E9, 0x45454D)
    static let link = pair(0x315483, 0xAACBF8)
    static let project = pair(0x45649C, 0xA4C1F8)
    static let person = pair(0x7762A2, 0xC3AEF2)
    static let task = pair(0x99511B, 0xF6BE81)
    static let knowledge = pair(0x20735A, 0x82D6BB)
    static let danger = pair(0xB43333, 0xFF9F9F)
    static let bar = pair(0x7486C9, 0x9FB2FC)
    static let past = pair(0xC6CFEB, 0x626F98)
}

extension Font {
    static func memoryNumber(_ size: CGFloat, weight: Weight = .regular) -> Font {
        .system(size: size, weight: weight, design: .monospaced)
    }
}

struct MemoryActionStyle: ButtonStyle {
    enum Kind { case primary, secondary, destructive }
    var kind: Kind = .secondary
    @Environment(\.isEnabled) private var enabled
    @State private var hover = false

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        let base: Color = switch kind {
        case .primary: MemoryPalette.ink
        case .destructive: MemoryPalette.danger
        case .secondary: hover && enabled ? MemoryPalette.hover : MemoryPalette.paper
        }
        let filled = kind != .secondary
        configuration.label
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(filled ? MemoryPalette.paper : MemoryPalette.ink)
            .padding(.horizontal, 11).frame(minHeight: 34)
            .background(base, in: shape)
            .overlay(shape.strokeBorder(kind == .secondary ? MemoryPalette.line : .clear))
            .contentShape(shape)
            .opacity(!enabled ? 0.44 : configuration.isPressed ? 0.68 : hover && filled ? 0.86 : 1)
            .onHover { hover = $0 }
    }
}

struct MemorySegment: View {
    let title: String
    let count: Int
    let selected: Bool
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)
        Button(action: action) {
            HStack(spacing: 6) {
                Text(title).font(.system(size: 13, weight: selected ? .semibold : .regular))
                    .foregroundStyle(selected || hovered ? MemoryPalette.ink : MemoryPalette.muted)
                Text(String(count)).font(.memoryNumber(11.5)).foregroundStyle(MemoryPalette.muted)
            }
            .padding(.horizontal, 11).frame(height: 28)
            .background(selected ? MemoryPalette.paper : hovered ? MemoryPalette.soft : .clear, in: shape)
            .overlay(shape.strokeBorder(selected ? MemoryPalette.line : .clear))
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .accessibilityLabel(title).accessibilityValue(String(count))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

struct MemorySearch: View {
    @Binding var text: String
    var hint: String
    @FocusState private var focused: Bool
    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        HStack(spacing: 7) {
            Image(systemName: "magnifyingglass").foregroundStyle(MemoryPalette.muted)
            TextField(hint, text: $text).textFieldStyle(.plain).focused($focused)
                .onExitCommand { if text.isEmpty { focused = false } else { text = "" } }
            if !text.isEmpty {
                Button {
                    text = ""
                    focused = true
                } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(MemoryPalette.muted)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(JarvisLanguage.text("清除搜索", "Clear search"))
            }
        }
        .font(.system(size: 13))
        .padding(.horizontal, 10).frame(height: 34)
        .background(MemoryPalette.paper, in: shape)
        .overlay(shape.strokeBorder(focused ? MemoryPalette.project : MemoryPalette.line))
        .overlay(shape.inset(by: -1).stroke(focused ? MemoryPalette.project.opacity(0.12) : .clear, lineWidth: 2))
    }
}

struct MemoryPanel: ViewModifier {
    var radius: CGFloat = 14
    var selected = false
    var color = Color.clear
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        content
            .background(selected ? MemoryPalette.soft : MemoryPalette.paper, in: shape)
            .overlay(shape.strokeBorder(selected ? color.opacity(0.65) : MemoryPalette.line).allowsHitTesting(false))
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
            if let icon { Image(systemName: icon).imageScale(.small) }
            Text(title).lineLimit(1)
        }
        .font(.system(size: 11.5, weight: .medium)).foregroundStyle(color)
        .padding(.horizontal, 8).padding(.vertical, 3).background(color.opacity(0.105), in: .rect(cornerRadius: 6))
    }
}

extension MemoryCategory {
    var memoryTint: Color {
        switch self {
        case .projects: MemoryPalette.project
        case .people: MemoryPalette.person
        case .tasks: MemoryPalette.task
        case .knowledge: MemoryPalette.knowledge
        case .life: .teal
        }
    }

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
        var traits: HomeTranscriptHost.Traits?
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
                if let first = view.window?.firstResponder as? NSView, first.isDescendant(of: view) {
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
                ForEach([MemoryCategory.people, .projects].filter { $0 == current || visited.contains($0) }, id: \.self) { board in
                    let front = active && board == current
                    VisualBoard(front: front, parked: !active, traits: .init(scheme: scheme, locale: app.locale, phase: boardPhase, activity: boardActivity), reduce: reduce, content: AnyView(
                        MemoryPage(topic: shortcut ? board : nil, sample: $sample, fixedCategory: board)
                            .environmentObject(app).environmentObject(store)
                            .environment(\.colorScheme, scheme).environment(\.locale, app.locale)
                            .environment(\.scenePhase, boardPhase).environment(\.controlActiveState, boardActivity)
                            .accessibilityHidden(!front)
                    ))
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
            // The count is visible before the first visit to Materials.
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

private enum OverviewSubpage: Equatable {
    case weeklyHistory
    case fullStats
    case allRecent
}

struct DemoMemoryPage: View {
    @EnvironmentObject private var app: JarvisStore

    var body: some View {
        MemoryPage(topic: nil, sample: .constant(false))
            .overlay(alignment: .bottom) {
                if let text = app.notify {
                    Text(text).padding(12).background(.regularMaterial, in: Capsule()).allowsHitTesting(false)
                }
            }
    }
}

private struct MemoryPage: View {
    @EnvironmentObject var app: JarvisStore
    @EnvironmentObject var store: MemoryStore
    @Environment(\.accessibilityReduceMotion) private var reduce
    @Environment(\.colorScheme) private var scheme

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
    @State private var showLifeTab = false
    @State private var stateFilter: Int?
    @State private var refinement = TopicRefinement()
    @State private var rankedOrder: TopicOrder = .priority
    @State private var standardOrder: TopicOrder = .recent
    @State private var compactTopic = false
    @State private var compactHeader = false
    @State private var overviewSubpage: OverviewSubpage?
    @State private var showArchiveSheet = false
    @State private var showDemo = false
    @State private var selected: MemoryRecord?
    @State private var selectedProject: MemoryRecord?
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
        let index = ranked && refinement.project != .unchanged ? TopicIndex(library) : nil
        return library.filter {
            ($0.category == category || category == nil)
                && (key.isEmpty || $0.searchText(english).localizedCaseInsensitiveContains(key))
                && (!showPrivate || $0.isPrivate)
                && (category == nil || (refinement.matches($0) && refinement.includes($0, index: index)))
        }.sorted(by: (ranked ? rankedOrder : standardOrder).precedes)
    }

    private func openRecord(_ item: MemoryRecord) {
        if item.category == .projects {
            withAnimation(reduce ? nil : .smooth(duration: 0.24)) {
                selectedProject = item
            }
        } else {
            selected = item
        }
    }

    private func closeProjectDrawer() {
        withAnimation(reduce ? nil : .smooth(duration: 0.22)) {
            selectedProject = nil
        }
    }

    private func newMemory(categoryID: String? = nil, sector: String? = nil) {
        let type = category ?? .knowledge
        var parent: MemoryRecord?
        if ranked, case .project(let id) = refinement.project {
            parent = library.first { $0.id == id && $0.category == .projects }
        }
        var draft = refinement.applying(to: TopicActions.draft(type, state: stateFilter, linkedTo: parent))
        if type == .projects {
            if let categoryID { draft.selectProjectCategory(categoryID, manual: true) }
            if let sector { draft.selectSector(sector, manual: true) }
        }
        create = draft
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
        overviewSubpage = nil
        if topic == nil { category = nil }
    }

    var body: some View {
        Group {
            if topic == .people {
                // Dedicated sidebar shortcut pane without outer memory header.
                PeopleView(
                    librarySample: preview, query: term, resetSearch: { search = "" }, standaloneSearch: $search, managedVisibility: fixedCategory != nil)
            } else {
                libraryPage
            }
        }
        .overlay {
            if let project = selectedProject {
                GeometryReader { geo in
                    ZStack(alignment: .trailing) {
                        Color.black.opacity(scheme == .dark ? 0.42 : 0.22)
                            .ignoresSafeArea()
                            .contentShape(Rectangle())
                            .onTapGesture { closeProjectDrawer() }
                            .transition(.opacity)

                        let idealWidth = min(540, max(420, geo.size.width * 0.48))
                        let clampedWidth = min(idealWidth, max(320, geo.size.width - 24))
                        MemoryProjectDetailDrawer(
                            initial: project,
                            preview: preview,
                            onOpenLinked: { linked in
                                if linked.category == .projects {
                                    openRecord(linked)
                                } else {
                                    closeProjectDrawer()
                                    openRecord(linked)
                                }
                            },
                            onClose: { closeProjectDrawer() }
                        )
                        .id(project.id)
                        .frame(width: clampedWidth)
                        .frame(maxHeight: .infinity)
                        .background(MemoryPalette.paper)
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .strokeBorder(Color.primary.opacity(scheme == .dark ? 0.14 : 0.10), lineWidth: 1)
                        )
                        .shadow(color: Color.black.opacity(scheme == .dark ? 0.32 : 0.11), radius: 16, x: -3, y: 0)
                        .padding(.vertical, 4)
                        .padding(.trailing, 4)
                        .transition(reduce ? .opacity : .move(edge: .trailing).combined(with: .opacity))
                    }
                }
                .zIndex(50)
            }
        }
        .environmentObject(app.memoryRuntime)
        .sheet(isPresented: $showDemo) { DemoLibrarySheet() }
        .onExitCommand {
            if selectedProject != nil { closeProjectDrawer() }
        }
        .onChange(of: foreground) { _, active in
            if !active && selectedProject != nil { selectedProject = nil }
        }
        .onChange(of: app.section) { _, nextSection in
            if nextSection != .memory && selectedProject != nil { selectedProject = nil }
        }
        .onChange(of: app.showingMaterials) { _, showing in
            if showing && selectedProject != nil { selectedProject = nil }
        }
        .animation(reduce ? nil : .smooth(duration: 0.24), value: selectedProject?.id)
        .task(id: app.searchMemoryID) {
            guard foreground, let id = app.searchMemoryID else { return }
            preview = false
            clearFilters()
            guard category != .people else { return }
            guard let row = store.records.first(where: { $0.id == id && !$0.isPrivate && !$0.isFrozen && $0.category == category }) else { return }
            openRecord(row)
            app.searchMemoryID = nil
        }
        .alert(app.t("暂时无法读写记忆文件", "Could not read or write memories"), isPresented: Binding(get: { store.error && foreground }, set: { if foreground { store.error = $0 } })) {
            Button(app.t("知道了", "OK")) {}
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
        let hasLife = showLifeTab || category == .life || pool.contains { $0.category == .life }

        return VStack(spacing: 16) {
            if topic == nil {
                topHeaderBar(materials: materials, hasLife: hasLife)
                subTabBar(materials: materials, hasLife: hasLife)
            }

            if materials {
                MaterialsView(library: app.materials)
            } else if category == .people {
                PeopleView(
                    librarySample: preview,
                    query: term,
                    resetSearch: { search = "" },
                    standaloneSearch: topic == nil ? nil : $search,
                    managedVisibility: fixedCategory != nil, privateOnly: showPrivate
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .id("memory-people")
            } else if category == nil {
                overviewRoute(pool: pool, searchResults: results)
            } else if category == .projects {
                if topic != nil {
                    pinnedTopicToolbar(results: results)
                }
                ScrollView {
                    MemoryProjectsView(
                        items: results,
                        allLibrary: showPrivate ? pool.filter(\.isPrivate) : pool,
                        preview: preview,
                        searching: !term.isEmpty,
                        onOpenProject: { openRecord($0) },
                        onOpenRecord: { openRecord($0) },
                        onNewProject: { categoryID, sector in
                            newMemory(categoryID: categoryID, sector: sector)
                        }
                    )
                    .padding(.vertical, 4)
                    .padding(.horizontal, 1)
                }
                .scrollBounceBehavior(.basedOnSize)
            } else {
                // Existing Jarvis UX for Tasks, Knowledge, and Life
                if topic != nil {
                    pinnedTopicToolbar(results: results)
                } else {
                    topicSubToolbar(results: results)
                }
                if let board, ranked, !results.isEmpty || refinement.active {
                    TopicRefinementBar(
                        type: board, selection: $refinement,
                        projects: pool.filter { $0.category == .projects }.sorted(by: TopicOrder.title.precedes),
                        count: matches.count
                    )
                }
                topicBoardScroll(pool: pool, results: results, matches: matches)
            }
        }
        .animation(reduce ? nil : .smooth(duration: 0.22), value: category)
        .animation(reduce ? nil : .smooth(duration: 0.22), value: overviewSubpage)
        .animation(reduce ? nil : .smooth(duration: 0.24), value: preview)
        .onChange(of: category) { _, _ in
            clearFilters()
            overviewSubpage = nil
            compactTopic = false
            selectedProject = nil
        }
        .onChange(of: term) { _, newTerm in
            if !newTerm.isEmpty && overviewSubpage != nil {
                overviewSubpage = nil
            }
        }
        .onDisappear {
            if fixedCategory != nil {
                if !search.isEmpty || stateFilter != nil || showPrivate || refinement.active { clearFilters() }
                if compactTopic { compactTopic = false }
                if selectedProject != nil { selectedProject = nil }
            }
        }
        .onChange(of: preview) { _, _ in clearFilters() }
        .sheet(isPresented: $showArchiveSheet) {
            MemoryArchiveSheet()
                .environmentObject(app)
                .environmentObject(store)
        }
        .sheet(item: $create) { item in
            MemoryEditor(initial: item, fixedTopic: board != nil) { saved in
                if let board, saved.category != board { return }
                if category != nil && saved.category != category && saved.category != topic {
                    category = saved.category
                }
                search = ""
                showPrivate = false
                if saved.state != stateFilter { stateFilter = nil }
                if !refinement.matches(saved) { refinement = TopicRefinement() }
            }
        }
        .sheet(
            item: $selected,
            onDismiss: {
                if let target = jump {
                    jump = nil
                    app.taskDestination = target
                    if app.isDemo { app.filterLibrary(.tasks) }
                    else { app.navigate(.topic(.tasks)) }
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

    // MARK: - Top Header Bar & Sub-Tabs (`img-001` & `img-011`)

    private func topHeaderBar(materials: Bool, hasLife: Bool) -> some View {
        let frozenCount = preview ? 0 : store.allRecords.filter { $0.isFrozen && $0.source != "[revoked]" }.count
        let materialCount = app.materials.records.count
        let headerThreshold: CGFloat = app.english ? 760 : 700

        return HStack(spacing: compactHeader ? 6 : 9) {
            Text(materials ? app.t("资料库", "Materials") : app.t("记忆", "Memory"))
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(MemoryPalette.ink)
                .accessibilityAddTraits(.isHeader)
                .lineLimit(1)

            if preview {
                Button {
                    preview = false
                    reset()
                } label: {
                    Label(app.t("退出示例", "Exit preview"), systemImage: "xmark.circle.fill")
                        .font(.caption.weight(.medium))
                }
                .buttonStyle(QuietPill(compact: true))
                .fixedSize()
            } else if !app.isDemo && !materials && category == nil {
                demoButton
            }

            Spacer(minLength: 4)

            Group {
                if materials {
                    MaterialNameSearch(library: app.materials)
                } else {
                    MemorySearch(text: $search, hint: searchHint)
                }
            }
            .frame(minWidth: 115, idealWidth: compactHeader ? 160 : 210, maxWidth: 240)

            if !preview {
                Button { showArchiveSheet = true } label: {
                    libraryLabel("archivebox", title: app.t("归档库", "Archive"), count: frozenCount)
                }
                .buttonStyle(MemoryActionStyle()).fixedSize()
                .help(app.t("打开归档库", "Open archived memories"))
                .accessibilityLabel(app.t("归档库", "Archive"))

                Button {
                    if materials {
                        reset()
                    } else {
                        overviewSubpage = nil
                        app.openMaterials()
                    }
                } label: {
                    libraryLabel(materials ? "chevron.left" : "folder",
                                 title: materials ? app.t("返回记忆", "Memory") : app.t("资料", "Materials"),
                                 count: materials ? 0 : materialCount)
                }
                .buttonStyle(MemoryActionStyle()).fixedSize()
                .help(materials ? app.t("返回记忆", "Back to memory") : app.t("资料库", "Materials"))
                .accessibilityIdentifier("memory.materials")
                .accessibilityLabel(materials ? app.t("返回记忆", "Back to memory") : app.t("资料", "Materials"))
                .accessibilityValue(String(materialCount))
                .accessibilityAddTraits(materials ? .isSelected : [])
            }

            if !materials {
                // Filter & Options Menu
                Menu {
                    if let board, board != .projects {
                        if board != .life || compactTopic {
                            Picker(app.t("排序", "Sort"), selection: ranked ? $rankedOrder : $standardOrder) {
                                if ranked { Text(app.t("重要优先", "By importance")).tag(TopicOrder.priority) }
                                Text(app.t("最近更新", "Recently updated")).tag(TopicOrder.recent)
                                Text(app.t("按名称", "By title")).tag(TopicOrder.title)
                            }
                            Divider()
                        }
                    }
                    Toggle(app.t("仅私密", "Private only"), isOn: $showPrivate)
                    if !app.isDemo {
                        if category != nil { demoButton }
                        Toggle(app.t("查看示例", "Sample library"), isOn: $preview)
                    }
                    if hasLife || store.records.contains(where: { $0.category == .life }) {
                        Divider()
                        Toggle(app.t("显示生活记忆", "Show Life tab"), isOn: $showLifeTab)
                    }
                } label: {
                    Image(systemName: "slider.horizontal.3")
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundStyle(showPrivate ? app.accent : .secondary)
                        .frame(width: 34, height: 34)
                        .background(
                            showPrivate ? app.accent.opacity(0.12) : Color.primary.opacity(0.035),
                            in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
                        )
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help(app.t("筛选与选项", "Filter and options"))
                .accessibilityLabel(app.t("筛选与选项", "Filter and options"))

                if !preview {
                    Button { newMemory() } label: {
                        Label(compactHeader ? app.t("新建", "New") : app.t("新建记忆", "New Memory"), systemImage: "plus")
                    }
                    .buttonStyle(MemoryActionStyle(kind: .primary))
                    .fixedSize()
                }
            }
        }
        .padding(.horizontal, 2)
        .onGeometryChange(for: Bool.self) { $0.size.width < headerThreshold } action: { compactHeader = $0 }
    }

    private func libraryLabel(_ icon: String, title: String, count: Int) -> some View {
        HStack(spacing: 6) {
            Image(systemName: icon)
            if !compactHeader { Text(title) }
            if count > 0 {
                Text(String(count)).font(.memoryNumber(11))
                    .foregroundStyle(MemoryPalette.muted)
                    .padding(.horizontal, 5).padding(.vertical, 2)
                    .background(MemoryPalette.hover, in: .rect(cornerRadius: 5))
            }
        }
    }

    private func subTabBar(materials: Bool, hasLife: Bool) -> some View {
        let categories: [MemoryCategory] = hasLife
            ? [.projects, .people, .tasks, .knowledge, .life]
            : [.projects, .people, .tasks, .knowledge]

        return VStack(spacing: 0) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: compactHeader ? 12 : 24) {
                    subTabButton(
                        title: app.t("总览", "Overview"),
                        icon: "square.grid.2x2",
                        active: !materials && category == nil,
                        accessibilityID: "memory.overview"
                    ) {
                        overviewSubpage = nil
                        clearFilters()
                        category = nil
                    }

                    ForEach(categories) { type in
                        let active = !materials && category == type
                        let pinned = app.sidebar.visible.contains(.topic(type))
                        subTabButton(
                            title: subTabTitle(type),
                            icon: subTabIcon(type),
                            active: active,
                            accessibilityID: nil
                        ) {
                            overviewSubpage = nil
                            category = type
                        }
                        .contextMenu {
                            Button {
                                app.toggleShortcut(.topic(type))
                            } label: {
                                Label(
                                    pinned
                                        ? app.t("从侧边栏移除「\(type.name(false))」", "Remove \(type.name(true)) from sidebar")
                                        : app.t("固定「\(type.name(false))」到侧边栏", "Pin \(type.name(true)) to sidebar"),
                                    systemImage: pinned ? "pin.slash" : "pin"
                                )
                            }
                        }
                    }
                }
                .padding(.horizontal, 2)
            }

            Rectangle()
                .fill(MemoryPalette.line)
                .frame(height: 1)
        }
    }

    private func subTabButton(
        title: String,
        icon: String,
        active: Bool,
        accessibilityID: String?,
        action: @escaping () -> Void
    ) -> some View {
        let button = Button(action: action) {
            VStack(spacing: 10) {
                HStack(spacing: 7) {
                    Image(systemName: icon)
                        .font(.system(size: 12.5, weight: active ? .semibold : .regular))
                    Text(title)
                        .font(.system(size: 13.5, weight: active ? .semibold : .regular))
                        .lineLimit(1)
                }
                .foregroundStyle(active ? MemoryPalette.ink : MemoryPalette.muted)
                .padding(.horizontal, 3)
                .padding(.top, 3)

                Rectangle()
                    .fill(active ? Color.primary : Color.clear)
                    .frame(height: 2)
            }
            .fixedSize(horizontal: true, vertical: false)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityAddTraits(active ? .isSelected : [])

        return Group {
            if let accessibilityID {
                button.accessibilityIdentifier(accessibilityID)
            } else {
                button
            }
        }
    }

    private func subTabTitle(_ type: MemoryCategory) -> String {
        if type == .tasks { return app.t("待办任务", "Tasks") }
        return type.name(app.english)
    }

    private func subTabIcon(_ type: MemoryCategory) -> String {
        switch type {
        case .projects: return "folder"
        case .people: return "person.2"
        case .tasks: return "checkmark.circle"
        case .knowledge: return "book.closed"
        case .life: return "leaf"
        }
    }

    // MARK: - Overview Route & Sub-Views

    @ViewBuilder
    private func overviewRoute(pool: [MemoryRecord], searchResults: [MemoryRecord]) -> some View {
        let overviewPool = showPrivate ? pool.filter(\.isPrivate) : pool
        if !term.isEmpty {
            MemoryGlobalSearchResults(
                query: term,
                results: searchResults,
                library: pool,
                onClear: { search = "" },
                onOpen: openRecord
            )
        } else {
            VStack(alignment: .leading, spacing: 10) {
                if showPrivate {
                    HStack(spacing: 8) {
                        Image(systemName: "lock.fill")
                            .font(.caption)
                            .foregroundStyle(app.accent)
                        Text(
                            app.t(
                                "仅显示私密记忆 · \(overviewPool.count) 条",
                                "Showing private memories only · \(overviewPool.count)"
                            )
                        )
                        .font(.callout.weight(.medium))
                        .foregroundStyle(.secondary)
                        Spacer()
                        Button(app.t("显示全部", "Show all")) {
                            showPrivate = false
                        }
                        .buttonStyle(.plain)
                        .font(.callout)
                        .foregroundStyle(app.accent)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(app.accent.opacity(0.08), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .padding(.horizontal, 2)
                }

                if overviewSubpage == .weeklyHistory {
                    MemoryWeeklyHistoryView(records: overviewPool) {
                        overviewSubpage = nil
                    }
                } else if overviewSubpage == .fullStats {
                    MemoryFullStatsView(
                        records: overviewPool,
                        preview: preview,
                        onBack: { overviewSubpage = nil },
                        onSelectCategory: { target in
                            overviewSubpage = nil
                            category = target
                        },
                        onOpenRecord: openRecord
                    )
                } else if overviewSubpage == .allRecent {
                    MemoryAllRecentView(
                        records: overviewPool,
                        preview: preview,
                        onBack: { overviewSubpage = nil },
                        onOpen: openRecord
                    )
                } else {
                    ScrollView {
                        MemoryOverviewView(
                            records: overviewPool,
                            preview: preview,
                            onOpenRecord: openRecord,
                            onJumpToTodos: { clearFilters(); category = .tasks },
                            onJumpToProjects: { category = .projects },
                            onOpenAllRecent: { overviewSubpage = .allRecent },
                            privateOnly: showPrivate,
                            onSelectCategory: { category = $0 },
                            onOpenFullStats: { overviewSubpage = .fullStats },
                            onOpenWeeklyHistory: { overviewSubpage = .weeklyHistory }
                        )
                        .padding(.horizontal, 2)
                        .padding(.top, 2)
                    }
                    .scrollBounceBehavior(.basedOnSize)
                }
            }
        }
    }

    // MARK: - Topic Boards (Tasks / Knowledge / Life) & Toolbars

    private var demoButton: some View {
        Button { showDemo = true } label: {
            Label(app.t("体验测试库", "Try demo"), systemImage: "testtube.2")
        }
        .buttonStyle(QuietPill(compact: true)).fixedSize()
        .accessibilityIdentifier("memory.demo")
        .help(app.t("在独立的临时库里体验虚构数据，退出时清空。", "Explore fictional data in a temporary library cleared on exit."))
    }

    private func topicSubToolbar(results: [MemoryRecord]) -> some View {
        HStack(spacing: 10) {
            if let board, !results.isEmpty || stateFilter != nil || board == .knowledge {
                TopicFilters(type: board, results: results, selection: $stateFilter, english: app.english)
            }
            Spacer(minLength: 4)
            let toList = !compactTopic
            Button {
                compactTopic.toggle()
            } label: {
                Image(systemName: toList ? "list.bullet" : "square.grid.2x2")
                    .frame(width: 24, height: 24)
            }
            .buttonStyle(.plain)
            .help(app.t("切换视图", "Switch view"))
            .accessibilityLabel(toList ? app.t("列表视图", "List view") : app.t("分类视图", "Category view"))
            if !preview && board == .tasks {
                AutoArchiveButton()
            }
        }
        .padding(.horizontal, 2)
    }

    private func pinnedTopicToolbar(results: [MemoryRecord]) -> some View {
        HStack(spacing: 10) {
            if preview {
                Button {
                    preview = false
                    reset()
                } label: {
                    Label(app.t("退出示例", "Exit preview"), systemImage: "xmark.circle.fill")
                }
                .buttonStyle(QuietPill(compact: true))
            }
            if let board, board != .projects, !results.isEmpty || stateFilter != nil || board == .knowledge {
                TopicFilters(type: board, results: results, selection: $stateFilter, english: app.english)
            }
            Spacer(minLength: 4)
            MemorySearch(text: $search, hint: searchHint)
                .frame(minWidth: 125, idealWidth: 210, maxWidth: 250)
            Menu {
                if board != .life || compactTopic {
                    Picker(app.t("排序", "Sort"), selection: ranked ? $rankedOrder : $standardOrder) {
                        if ranked { Text(app.t("重要优先", "By importance")).tag(TopicOrder.priority) }
                        Text(app.t("最近更新", "Recently updated")).tag(TopicOrder.recent)
                        Text(app.t("按名称", "By title")).tag(TopicOrder.title)
                    }
                    Divider()
                }
                Toggle(app.t("仅私密", "Private only"), isOn: $showPrivate)
                Divider()
                Toggle(app.t("查看示例", "Sample library"), isOn: $preview)
            } label: {
                Image(systemName: showPrivate ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease")
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .help(app.t("排序与筛选", "Sort and filter"))
            .accessibilityLabel(app.t("排序与筛选", "Sort and filter"))
            if board != .projects {
                let toList = !compactTopic
                Button {
                    compactTopic.toggle()
                } label: {
                    Image(systemName: toList ? "list.bullet" : "square.grid.2x2").frame(width: 22, height: 24)
                }
                .buttonStyle(.plain).help(app.t("切换视图", "Switch view"))
                .accessibilityLabel(toList ? app.t("列表视图", "List view") : app.t("分类视图", "Category view"))
            }
            if !preview {
                if board == .tasks { AutoArchiveButton() }
                Button {
                    newMemory()
                } label: {
                    Label(app.t("新建", "New"), systemImage: "plus")
                }
                .buttonStyle(QuietPill(compact: true))
            }
        }
        .padding(.horizontal, 1)
    }

    private func topicBoardScroll(pool: [MemoryRecord], results: [MemoryRecord], matches: [MemoryRecord]) -> some View {
        let summary = MemorySummary.index(pool, includeLinks: compactTopic)
        return GeometryReader { viewport in
            ScrollViewReader { reader in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 14) {
                        if matches.isEmpty && term.isEmpty && !showPrivate && !preview && stateFilter == nil && !refinement.active {
                            empty.frame(maxWidth: .infinity, minHeight: max(280, viewport.size.height - 12))
                        } else if matches.isEmpty {
                            ContentUnavailableView {
                                Label(app.t("没有匹配的记忆", "No matching memories"), systemImage: "magnifyingglass")
                            } actions: {
                                Button(app.t("清除筛选", "Clear filters")) { clearFilters() }
                            }
                            .frame(maxWidth: .infinity, minHeight: 175)
                        } else if let board, !compactTopic || board == .tasks {
                            MemoryTopicBoard(
                                type: board, items: matches, results: results, library: pool,
                                state: $stateFilter,
                                actions: TopicActions(
                                    preview: preview, open: { openRecord($0) },
                                    add: { create = refinement.applying(to: $0) }
                                ),
                                compact: compactTopic, searching: !term.isEmpty, highlighted: highlighted, membership: refinement.project
                            )
                            .padding(4)
                            .id(board)
                        } else {
                            LazyVGrid(columns: [GridItem(.flexible())], spacing: 8) {
                                ForEach(matches) { item in
                                    MemoryTile(
                                        item: item, grid: false,
                                        links: summary.links[item.id] ?? 0,
                                        focused: board != nil
                                    ) {
                                        openRecord(item)
                                    }
                                }
                            }
                            .padding(4)
                        }
                    }
                    .padding(.horizontal, 1)
                    .id("memory-content")
                }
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
                        openRecord(row)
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

    private var searchHint: String {
        switch category {
        case .people: app.t("搜索人物", "Search people")
        case .projects: app.t("搜索项目", "Search projects")
        case .tasks: app.t("搜索任务", "Search tasks")
        case .knowledge: app.t("搜索知识", "Search knowledge")
        case .life: app.t("搜索生活记录", "Search life entries")
        case nil: app.t("搜索全部记忆", "Search all memories")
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
                .font(.system(size: 20, weight: .semibold))
            Text(copy.1)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 9)
            HStack(spacing: 12) {
                if !app.isDemo { demoButton }
                Button {
                    newMemory()
                } label: {
                    Label(copy.2, systemImage: "plus")
                        .fontWeight(.medium)
                }
                .buttonStyle(QuietPill())
            }
            .controlSize(.large)
            .padding(.top, 22)
        }
        .padding(.horizontal, 24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - Global Search Results & All Recent Timeline

private struct MemoryGlobalSearchResults: View {
    @EnvironmentObject private var app: JarvisStore
    @Environment(\.colorScheme) private var scheme

    let query: String
    let results: [MemoryRecord]
    let library: [MemoryRecord]
    let onClear: () -> Void
    let onOpen: (MemoryRecord) -> Void

    var body: some View {
        let topicIndex = TopicIndex(library)
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(
                    app.t(
                        "搜索「\(query)」· 共 \(results.count) 条结果",
                        "“\(query)” · \(results.count) results"
                    )
                )
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.secondary)
                Spacer()
                Button(app.t("清除搜索", "Clear search"), action: onClear)
                    .buttonStyle(.plain)
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 2)

            if results.isEmpty {
                ContentUnavailableView {
                    Label(app.t("没有匹配的记忆", "No matching memories"), systemImage: "magnifyingglass")
                } actions: {
                    Button(app.t("清除搜索", "Clear search"), action: onClear)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 8) {
                        ForEach(results) { item in
                            searchResultRow(item, linkedProjects: topicIndex[item].filter { $0.category == .projects })
                        }
                    }
                    .padding(.vertical, 2)
                    .padding(.horizontal, 1)
                }
                .scrollBounceBehavior(.basedOnSize)
            }
        }
    }

    private func searchResultRow(_ item: MemoryRecord, linkedProjects: [MemoryRecord]) -> some View {
        let shape = RoundedRectangle(cornerRadius: 13, style: .continuous)
        let sourceName = MemoryStore.sourceDisplayName(item.source, english: app.english)
        return Button {
            onOpen(item)
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Text(item.title)
                        .font(.system(size: 14.5, weight: .semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    if item.isPrivate {
                        Image(systemName: "lock.fill")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 6)
                    Text(item.formattedDate(app.english))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }

                if !item.previewText.isEmpty {
                    Text(item.previewText)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                }

                HStack(spacing: 7) {
                    MemoryChip(
                        title: item.category == .tasks ? app.t("待办任务", "Tasks") : item.category.name(app.english),
                        color: item.category.memoryTint,
                        icon: item.category.icon
                    )
                    if !sourceName.isEmpty {
                        Text(sourceName)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    if let epistemic = item.resolvedEpistemicKind {
                        Text("·").foregroundStyle(.tertiary)
                        Text(epistemic.label(app.english))
                            .font(.caption.weight(.medium))
                            .foregroundStyle(epistemic.color)
                    }
                    if !linkedProjects.isEmpty {
                        Text("·").foregroundStyle(.tertiary)
                        Text(linkedProjects.map(\.title).joined(separator: app.english ? ", " : "、"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                scheme == .dark ? Color.white.opacity(0.045) : Color.white.opacity(0.92),
                in: shape
            )
            .overlay(shape.strokeBorder(Color.primary.opacity(scheme == .dark ? 0.10 : 0.08), lineWidth: 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

private struct MemoryAllRecentView: View {
    @EnvironmentObject private var app: JarvisStore
    @EnvironmentObject private var store: MemoryStore
    @Environment(\.colorScheme) private var scheme

    let records: [MemoryRecord]
    let preview: Bool
    let onBack: () -> Void
    let onOpen: (MemoryRecord) -> Void

    @State private var categoryFilter: MemoryCategory?

    private var filtered: [MemoryRecord] {
        records
            .filter { categoryFilter == nil || $0.category == categoryFilter }
            .sorted { lhs, rhs in
                if lhs.effectiveCreatedAt != rhs.effectiveCreatedAt {
                    return lhs.effectiveCreatedAt > rhs.effectiveCreatedAt
                }
                return lhs.id.uuidString < rhs.id.uuidString
            }
    }

    var body: some View {
        let items = filtered
        let cal = Calendar.current
        let groupedMap = Dictionary(grouping: items) { cal.startOfDay(for: $0.effectiveCreatedAt) }
        let groups = groupedMap.keys.sorted(by: >).map { (day: $0, rows: groupedMap[$0] ?? []) }
        let topicIndex = TopicIndex(records)
        let now = Date()

        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                Button(action: onBack) {
                    HStack(spacing: 5) {
                        Image(systemName: "arrow.left")
                            .font(.system(size: 12, weight: .medium))
                        Text(app.t("总览", "Overview"))
                            .font(.system(size: 13.5, weight: .medium))
                    }
                    .foregroundStyle(.secondary)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Image(systemName: "chevron.right")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(.tertiary)

                Text(app.t("全部记忆", "All Memories"))
                    .font(.system(size: 18, weight: .semibold))

                Text("\(items.count)")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()

                Spacer(minLength: 8)

                Menu {
                    Button {
                        categoryFilter = nil
                    } label: {
                        if categoryFilter == nil {
                            Label(app.t("全部分类", "All categories"), systemImage: "checkmark")
                        } else {
                            Text(app.t("全部分类", "All categories"))
                        }
                    }
                    Divider()
                    ForEach(MemoryCategory.allCases) { type in
                        let title = type == .tasks ? app.t("待办任务", "Tasks") : type.name(app.english)
                        Button {
                            categoryFilter = type
                        } label: {
                            if categoryFilter == type {
                                Label(title, systemImage: "checkmark")
                            } else {
                                Text(title)
                            }
                        }
                    }
                } label: {
                    Label(
                        categoryFilter.map { $0 == .tasks ? app.t("待办任务", "Tasks") : $0.name(app.english) }
                            ?? app.t("全部分类", "All categories"),
                        systemImage: "line.3.horizontal.decrease.circle"
                    )
                    .font(.callout)
                }
                .fixedSize()
            }
            .padding(.horizontal, 2)

            if groups.isEmpty {
                ContentUnavailableView {
                    Label(app.t("暂无记忆", "No memories"), systemImage: "clock")
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 18) {
                        ForEach(groups, id: \.day) { group in
                            VStack(alignment: .leading, spacing: 8) {
                                HStack(spacing: 8) {
                                    Text(dayLabel(group.day, now: now))
                                        .font(.system(size: 13.5, weight: .semibold))
                                        .foregroundStyle(.secondary)
                                    Text("\(group.rows.count)")
                                        .font(.caption)
                                        .foregroundStyle(.tertiary)
                                        .monospacedDigit()
                                }
                                .padding(.horizontal, 4)

                                VStack(alignment: .leading, spacing: 0) {
                                    ForEach(Array(group.rows.enumerated()), id: \.element.id) { idx, row in
                                        timelineRow(
                                            row: row,
                                            linkedProjects: topicIndex[row].filter { $0.category == .projects },
                                            isLast: idx == group.rows.count - 1
                                        )
                                    }
                                }
                                .padding(16)
                                .background(
                                    scheme == .dark ? Color.white.opacity(0.045) : Color.white.opacity(0.92),
                                    in: RoundedRectangle(cornerRadius: 16, style: .continuous)
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                                        .strokeBorder(Color.primary.opacity(scheme == .dark ? 0.10 : 0.08), lineWidth: 1)
                                )
                            }
                        }
                    }
                    .padding(.vertical, 2)
                    .padding(.horizontal, 1)
                }
                .scrollBounceBehavior(.basedOnSize)
            }
        }
    }

    private func timelineRow(row: MemoryRecord, linkedProjects: [MemoryRecord], isLast: Bool) -> some View {
        let dotColor = row.category.memoryTint
        let isPending = !preview && store.isPendingDream(row.id)
        let sourceName = MemoryStore.sourceDisplayName(row.source, english: app.english)
        let projectNames = linkedProjects.map(\.title).joined(separator: app.english ? ", " : "、")

        return Button {
            onOpen(row)
        } label: {
            HStack(alignment: .top, spacing: 12) {
                Text(row.effectiveCreatedAt, format: .dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits))
                    .font(.system(size: 12, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .frame(width: 38, alignment: .leading)
                    .padding(.top, 2)

                VStack(spacing: 0) {
                    Circle()
                        .fill(scheme == .dark ? Color(nsColor: .windowBackgroundColor) : Color.white)
                        .frame(width: 9, height: 9)
                        .overlay(Circle().stroke(dotColor, lineWidth: 2.2))
                        .padding(.top, 5)
                    if !isLast {
                        Rectangle()
                            .fill(Color.primary.opacity(scheme == .dark ? 0.12 : 0.09))
                            .frame(width: 1.5)
                            .frame(minHeight: 28, maxHeight: .infinity)
                            .padding(.top, 4)
                    }
                }
                .frame(width: 12)

                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 7) {
                        Text(row.title)
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                        if isPending {
                            Text(app.t("待整理", "Pending"))
                                .font(.system(size: 10.5, weight: .medium))
                                .foregroundStyle(.orange)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.orange.opacity(0.14), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                        }
                    }

                    HStack(spacing: 6) {
                        MemoryChip(
                            title: row.category == .tasks ? app.t("待办任务", "Tasks") : row.category.name(app.english),
                            color: dotColor,
                            icon: row.category.icon
                        )
                        if !sourceName.isEmpty {
                            Text("·").foregroundStyle(.tertiary)
                            Text(sourceName)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        if !projectNames.isEmpty {
                            Text("·").foregroundStyle(.tertiary)
                            Text(projectNames)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        if let epistemic = row.resolvedEpistemicKind {
                            Text("·").foregroundStyle(.tertiary)
                            Text(epistemic.label(app.english))
                                .font(.caption.weight(.medium))
                                .foregroundStyle(epistemic.color)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.bottom, isLast ? 4 : 14)
            }
            .fixedSize(horizontal: false, vertical: true)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func dayLabel(_ day: Date, now: Date) -> String {
        let cal = Calendar.current
        if cal.isDate(day, inSameDayAs: now) { return app.t("今天", "Today") }
        if let yesterday = cal.date(byAdding: .day, value: -1, to: now), cal.isDate(day, inSameDayAs: yesterday) {
            return app.t("昨天", "Yesterday")
        }
        return day.formatted(Date.FormatStyle().year().month().day().locale(app.locale))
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
                    MemorySegment(title: title(state), count: count(state), selected: state == selection) {
                        selection = state
                    }
                }
            }
            .padding(3).background(MemoryPalette.hover, in: .rect(cornerRadius: 10)).fixedSize()
            Menu {
                ForEach(choices, id: \.self) { state in
                    Button {
                        selection = state
                    } label: {
                        let name = title(state) + "  " + String(count(state))
                        if state == selection { Label(name, systemImage: "checkmark") } else { Text(name) }
                    }
                }
            } label: {
                Text(title(selection) + "  " + String(count(selection)))
            }.menuStyle(.borderlessButton).menuIndicator(.visible).fixedSize()
                .padding(.horizontal, 11).frame(height: 30)
                .background(type.memoryTint.opacity(0.11), in: .rect(cornerRadius: 7))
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
        let tint = item.category.memoryTint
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
            Image(systemName: context.icon)
            Text(context.text).lineLimit(1)
        }.font(.subheadline).foregroundStyle(.secondary)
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
                                Text(item.category.name(app.english)).foregroundStyle(.secondary).font(.subheadline)
                            }
                            Spacer()
                            flags
                        }
                        Text(item.title).font(.system(size: 16, weight: .semibold)).lineLimit(1)
                        Text(item.previewText.isEmpty ? item.stateName(app.english) : item.previewText)
                            .lineLimit(2, reservesSpace: true).lineSpacing(3).multilineTextAlignment(.leading)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Spacer(minLength: 0)
                        HStack(spacing: 9) {
                            stateLabel
                            Spacer()
                            if links > 0 { Label(String(links), systemImage: "link") }
                            Text(item.formattedDate(app.english))
                        }.font(.caption).foregroundStyle(.secondary)
                    }.frame(maxWidth: .infinity, minHeight: 146, maxHeight: 146, alignment: .topLeading)
                } else {
                    HStack(spacing: 14) {
                        MemoryAvatar(row: item, size: 36)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(item.title).font(.system(size: 14, weight: .medium)).lineLimit(1)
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
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { on in withAnimation(reduce ? nil : .easeOut(duration: 0.15)) { hovered = on } }
        .overlay(alignment: .bottomTrailing) {
            if showsChat {
                TopicChatButton(row: item, preview: topicPreview).padding(.trailing, 11).padding(.bottom, 9)
            }
        }
    }
    @ViewBuilder var flags: some View {
        if item.isPrivate { Image(systemName: "lock.fill").foregroundStyle(.secondary).imageScale(.small) }
        if item.pinned {
            Image(systemName: "pin.fill").foregroundStyle(app.accent).imageScale(.small).rotationEffect(.degrees(30))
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
