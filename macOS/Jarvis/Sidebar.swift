import SwiftUI

enum SidebarLink: Hashable, Identifiable {
    case page(SectionID)
    case topic(MemoryCategory)

    case todos, review

    static let defaultVisible: [Self] = [.page(.jarvis), .page(.memory), .todos, .review, .page(.connectors)]
    static let core = defaultVisible
    static let all = core + MemoryCategory.allCases.map(Self.topic)
    var id: String {
        switch self {
        case .todos: "todos"
        case .review: "review"
        case .page(let page): page.rawValue
        case .topic(let type): "memory." + type.rawValue
        }
    }
    var symbol: String {
        switch self {
        case .todos: DeskMode.tasks.icon
        case .review: "sun.horizon"
        case .page(.jarvis): "square.and.pencil"
        case .page(.memory): SectionID.memory.icon
        case .page(.connectors): "point.topleft.down.to.point.bottomright.curvepath"
        case .topic(let type): type.icon
        }
    }
    var memoryCategory: MemoryCategory? {
        if case .topic(let category) = self { return category }
        return nil
    }
    var tint: Color? { memoryCategory?.illustrationTint }
    func name(_ en: Bool) -> String {
        switch self {
        case .todos: DeskMode.tasks.name(en)
        case .review: DeskMode.review.name(en)
        case .page(.jarvis): en ? "New chat" : "新建对话"
        case .page(let page): page.title(en)
        case .topic(let type): type.name(en)
        }
    }
}

struct SidebarLayout: Equatable {
    static let key = "jarvis.sidebar.items.v4"

    static func load(_ defaults: UserDefaults?) -> Self {
        guard let defaults else { return Self() }
        let current = defaults.stringArray(forKey: key)
        let v3 = defaults.stringArray(forKey: "jarvis.sidebar.items.v3")
        guard let ids = current ?? v3 ?? defaults.stringArray(forKey: "jarvis.sidebar.items.v2")
            ?? defaults.stringArray(forKey: "jarvis.sidebar.items.v1") else { return Self() }
        var layout = Self(ids: ids)
        if current == nil && v3 == nil {
            let anchor = layout.visible.firstIndex(of: .page(.memory)) ?? layout.visible.firstIndex(of: .page(.jarvis)) ?? 0
            layout.visible.insert(contentsOf: [SidebarLink.todos, .review].filter { !layout.visible.contains($0) }, at: anchor + 1)
        }
        let normalized = layout.visible.map(\.id)
        if current != normalized { defaults.set(normalized, forKey: key) }
        return layout
    }
    private(set) var visible: [SidebarLink]
    var hidden: [SidebarLink] { SidebarLink.all.filter { !visible.contains($0) } }

    init(ids: [String]? = nil) {
        var used = Set<String>()
        // Preserve the original Memory position, or use the former Materials
        // slot if the user had hidden Memory.
        let hasMemory = ids?.contains(SectionID.memory.rawValue) == true
        let items = (ids ?? []).compactMap { id -> SidebarLink? in
            let key = id == "materials" && !hasMemory ? SectionID.memory.rawValue : id
            guard used.insert(key).inserted else { return nil }
            return SidebarLink.all.first { $0.id == key }
        }
        visible = items.contains(.page(.jarvis)) ? items : SidebarLink.defaultVisible
    }
    mutating func toggle(_ link: SidebarLink) {
        guard link != .page(.jarvis), SidebarLink.all.contains(link) else { return }
        if let index = visible.firstIndex(of: link) {
            visible.remove(at: index)
        } else if case .topic = link, let index = visible.lastIndex(where: { $0 == .page(.memory) || $0.tint != nil })
        {
            visible.insert(link, at: index + 1)
        } else {
            visible.append(link)
        }
    }
    mutating func move(_ link: SidebarLink, to destination: Int) {
        guard visible.indices.contains(destination), let source = visible.firstIndex(of: link), source != destination
        else { return }
        visible.remove(at: source)
        visible.insert(link, at: destination)
    }
}

extension JarvisStore {
    /// A category tile filters the library; a sidebar link opens a dedicated page.
    /// Pinning a tile in the library should never move the reader to another page.
    var focusedTopic: MemoryCategory? {
        guard section == .memory, let memoryShortcut, memoryCategory == memoryShortcut,
            sidebar.visible.contains(.topic(memoryShortcut)) else { return nil }
        return memoryShortcut
    }
    var sidebarSelection: SidebarLink {
        if section == .jarvis {
            switch mode {
            case .tasks: return .todos
            case .review: return .review
            case .dream: return .page(.memory)
            case .chat: break
            }
        }
        return focusedTopic.map(SidebarLink.topic) ?? .page(section)
    }
    func filterLibrary(_ type: MemoryCategory?) {
        if memoryShortcut != nil { memoryShortcut = nil }
        if memoryCategory != type || showingMaterials { memoryCategory = type }
    }
    func navigate(_ link: SidebarLink) {
        guard SidebarLink.all.contains(link) else { return }
        switch link {
        case .todos, .review:
            mode = link == .todos ? .tasks : .review
            section = .jarvis
        case .page(.jarvis):
            startNewChat()
        case .page(let page):
            filterLibrary(nil)
            section = page
        case .topic(let type):
            memoryShortcut = sidebar.visible.contains(link) ? type : nil
            memoryCategory = type
            if section != .memory { section = .memory }
        }
    }
    func applySidebar(_ layout: SidebarLayout) {
        if let memoryShortcut, !layout.visible.contains(.topic(memoryShortcut)) {
            self.memoryShortcut = nil
        }
        sidebar = layout
    }
    func toggleShortcut(_ link: SidebarLink) {
        var next = sidebar
        next.toggle(link)
        applySidebar(next)
        let name = link.name(english)
        flash(
            sidebar.visible.contains(link)
                ? t("已将「\(name)」添加到侧边栏", "Added \(name) to the sidebar")
                : t("已从侧边栏移除「\(name)」", "Removed \(name) from the sidebar"))
    }
}

struct SidebarEditor: View {
    @EnvironmentObject private var app: JarvisStore
    @Environment(\.deskDismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduce
    @State private var draft: SidebarLayout
    @State private var highlighted: SidebarLink?

    init(layout: SidebarLayout) { _draft = State(initialValue: layout) }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            SheetHeading(app.t("编辑侧边栏", "Edit sidebar"), "sidebar.left", tone: app.accent,
                         detail: app.t("拖动手柄或点箭头排序。移除入口会保留数据。",
                                       "Drag a handle or use the arrows. Hiding a link keeps your data."))
            DeskScrollView {
                VStack(alignment: .leading, spacing: 9) {
                    section(app.t("在侧边栏中", "In sidebar"), links: draft.visible)
                    if !draft.hidden.isEmpty {
                        section(app.t("可添加", "Available"), links: draft.hidden).padding(.top, 6)
                    }
                }.padding(.trailing, 4)
            }.deskSheetScroll()
            HStack(spacing: 10) {
                Button(app.t("恢复默认", "Restore defaults")) { draft = SidebarLayout() }
                    .disabled(draft == SidebarLayout())
                Spacer()
                Button(app.t("取消", "Cancel")) { dismiss() }.buttonStyle(QuietPill(compact: true)).keyboardShortcut(
                    .cancelAction)
                Button(app.t("完成", "Done")) {
                    app.applySidebar(draft)
                    dismiss()
                }
                .buttonStyle(DeskMonochromeStyle()).keyboardShortcut(.defaultAction)
            }.deskSheetFooter(outerInset: DeskSurfaceStyle.contentInset)
        }.padding(DeskSurfaceStyle.contentInset).sheetBounds(width: 448, height: 555)
            .animation(reduce ? nil : .smooth(duration: 0.18), value: draft)
    }

    private func section(_ title: String, links: [SidebarLink]) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(title).deskFont(.caption.weight(.medium)).foregroundStyle(.secondary).padding(.leading, 5)
            VStack(spacing: 1) {
                ForEach(links) { link in
                    row(link)
                    if link != links.last { Divider().opacity(0.45).padding(.leading, 44) }
                }
            }.padding(.vertical, 3).background(.quaternary.opacity(0.38), in: RoundedRectangle(cornerRadius: 14))
        }
    }

    private func row(_ link: SidebarLink) -> some View {
        let index = draft.visible.firstIndex(of: link)
        let label = link.name(app.english)
        return HStack(spacing: 10) {
            Group {
                if let category = link.memoryCategory {
                    category.artwork.frame(width: 18, height: 18)
                } else {
                    Image(deskIcon: link.symbol).font(.system(size: 14, weight: .medium))
                        .foregroundStyle(.primary.opacity(0.75))
                }
            }.frame(width: 21)
            Text(label).lineLimit(1)
            if link.tint != nil {
                Text(app.t("记忆", "Memory")).deskFont(.caption).foregroundStyle(.tertiary)
            }
            Spacer(minLength: 5)
            if let index {
                ForEach([-1, 1], id: \.self) { step in
                    let up = step < 0
                    Button {
                        draft.move(link, to: index + step)
                    } label: {
                        Image(deskIcon: up ? "chevron.up" : "chevron.down")
                            .font(.system(size: 11, weight: .semibold)).frame(width: 20, height: 25)
                    }.buttonStyle(DeskActionStyle(subdued: true))
                        .disabled(!draft.visible.indices.contains(index + step))
                        .accessibilityLabel(
                            up ? app.t("上移\(label)", "Move \(label) up") : app.t("下移\(label)", "Move \(label) down"))
                }
            }
            if link == .page(.jarvis) {
                Image(deskIcon: "lock").foregroundStyle(.tertiary).frame(width: 22).help(
                    app.t("保留首页入口", "Home stays visible"))
            } else {
                Button {
                    draft.toggle(link)
                } label: {
                    Image(deskIcon: index == nil ? "plus.circle.fill" : "minus.circle")
                        .font(.system(size: 16)).frame(width: 22, height: 29)
                        .foregroundStyle(index == nil ? (link.tint ?? app.accent) : .secondary)
            }.buttonStyle(DeskActionStyle())
                    .accessibilityLabel(
                        index == nil ? app.t("添加\(label)", "Add \(label)") : app.t("移除\(label)", "Hide \(label)"))
            }
            if index != nil {
                Image(deskIcon: "line.3.horizontal").foregroundStyle(.secondary).frame(width: 22, height: 29)
                    .contentShape(Rectangle()).draggable("jarvis-sidebar:" + link.id)
                    .help(app.t("拖动排序", "Drag to reorder"))
            }
        }.padding(.horizontal, 12).frame(height: 34)
            .background(
                highlighted == link ? Color.primary.opacity(0.07) : .clear, in: RoundedRectangle(cornerRadius: 9)
            )
            .dropDestination(for: String.self) { strings, _ in
                guard let index, strings.count == 1,
                    let source = draft.visible.first(where: { "jarvis-sidebar:" + $0.id == strings[0] })
                else { return false }
                draft.move(source, to: index)
                return true
            } isTargeted: { over in
                highlighted = over && index != nil ? link : nil
            }
    }
}
