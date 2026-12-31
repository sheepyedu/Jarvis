import AppKit
import SwiftUI

enum DeskMenuMetrics {
    static let width: CGFloat = 220
    static let radius: CGFloat = 14
    static let rowHeight: CGFloat = 32
    static let inset: CGFloat = 6
    static let overlap: CGFloat = 4
    static let margin: CGFloat = 8
}

extension View {
    /// Keep the menu's standard size and keyboard navigation for custom triggers.
    func deskDropdown<Items: View>(isPresented: Binding<Bool>, @ViewBuilder content: () -> Items) -> some View {
        deskMenuPanel(isPresented: isPresented) { DeskMenuList { content() } }
    }

    func deskContextMenu<Items: View>(@ViewBuilder _ items: () -> Items) -> some View {
        modifier(DeskContextMenu(items: items()))
    }

    /// Only opt-in controls can act on the click that dismisses an open menu.
    func deskMenuOutsideAction(_ action: @escaping () -> Void) -> some View {
        background { DeskMenuTarget(outsideAction: action) }
    }

    /// Align the menu to both edges of its trigger row.
    func deskRowMenu<Items: View>(isPresented: Binding<Bool>, @ViewBuilder content: () -> Items) -> some View {
        let items = content()
        return background {
            if isPresented.wrappedValue {
                GeometryReader { row in
                    Color.clear.deskMenuPanel(isPresented: isPresented) {
                        DeskMenuList(width: row.size.width) { items }
                    }
                }
            }
        }
    }
}

private struct DeskContextMenu<Items: View>: ViewModifier {
    let items: Items
    @Environment(\.isEnabled) private var enabled
    @State private var point: CGPoint?

    func body(content: Content) -> some View {
        let presented = Binding(get: { point != nil }, set: { if !$0 { point = nil } })
        content.background {
            if enabled {
                DeskMenuTarget(show: { point = $0 })
            }
        }
        .accessibilityAction(.showMenu) { if enabled { point = .zero } }
        .deskMenuPanel(isPresented: presented, point: point) { DeskMenuList { items } }
    }
}

/// A non-interactive marker for either a context source or a visible menu column.
/// No overlay intercepts the row's primary click, drag, selection or scrolling.
private struct DeskMenuTarget: NSViewRepresentable {
    var show: ((CGPoint) -> Void)? = nil
    var outsideAction: (() -> Void)? = nil
    func makeNSView(context: Context) -> DeskMenuTargetView { DeskMenuTargetView() }
    func updateNSView(_ view: DeskMenuTargetView, context: Context) {
        view.show = show
        view.outsideAction = context.environment.isEnabled ? outsideAction : nil
    }
}

private final class DeskMenuTargetView: NSView {
    var show: ((CGPoint) -> Void)?
    var outsideAction: (() -> Void)?
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { DeskMenuEvents.shared.targets.add(self) }
        else { DeskMenuEvents.shared.targets.remove(self) }
    }

    func location(of event: NSEvent) -> CGPoint? {
        guard let window, window === event.window, !isHiddenOrHasHiddenAncestor else { return nil }
        let local = convert(event.locationInWindow, from: nil)
        return bounds.contains(local) && visibleRect.contains(local) ? local : nil
    }
}

/// AppKit can route a click on a transparent part of the child panel to its
/// owner. Observe both destinations before SwiftUI dispatches either click.
@MainActor final class DeskMenuEvents {
    static let shared = DeskMenuEvents()
    fileprivate let targets = NSHashTable<DeskMenuTargetView>.weakObjects()
    private weak var active: DeskPanelWindow?
    private weak var pressed: DeskMenuTargetView?
    private var pressedFrame = CGRect.zero
    private var monitor: Any?

    private init() {
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseUp, .rightMouseDown, .otherMouseDown]) {
            [weak self] event in
            self?.handle(event) == true ? nil : event
        }
    }

    func opened(_ panel: DeskPanelWindow) {
        if active !== panel { active?.dismissPopover?() }
        active = panel
    }

    func closed(_ panel: DeskPanelWindow) {
        if active === panel { active = nil }
    }

    private func handle(_ event: NSEvent) -> Bool {
        if event.type == .leftMouseUp {
            guard let target = pressed else { return false }
            pressed = nil
            if let window = event.window, target.window != nil, !target.isHiddenOrHasHiddenAncestor,
               pressedFrame.contains(window.convertPoint(toScreen: event.locationInWindow)) {
                target.outsideAction?()
            }
            return true
        }
        pressed = nil
        if let panel = active {
            if event.window === panel,
               targets.allObjects.contains(where: { $0.show == nil && $0.location(of: event) != nil }) {
                return false
            }
            let consume = event.window === panel || event.window === panel.parent
            if consume, event.type == .leftMouseDown, !event.modifierFlags.contains(.control),
               let source = event.window, let owner = panel.parent {
                let point = source.convertPoint(toScreen: event.locationInWindow)
                // A pin may slide as the menu dismisses. Match the release
                // against the visible hit area at press time, in screen space.
                for target in targets.allObjects where target.outsideAction != nil &&
                    target.window === owner && !target.isHiddenOrHasHiddenAncestor {
                    let hit = target.bounds.intersection(target.visibleRect)
                    guard !hit.isEmpty else { continue }
                    let frame = owner.convertToScreen(target.convert(hit, to: nil))
                    if frame.contains(point) {
                        pressed = target
                        pressedFrame = frame
                        break
                    }
                }
            }
            panel.dismissPopover?()
            if consume { return true }
        }
        guard event.type == .rightMouseDown ||
              (event.type == .leftMouseDown && event.modifierFlags.contains(.control)),
              event.window?.presentedDeskPanel == nil else { return false }
        for target in targets.allObjects {
            if let show = target.show, let point = target.location(of: event) {
                show(point)
                return true
            }
        }
        return false
    }
}

/// Dropdowns and context menus share their actions, appearance and navigation.
struct DeskMenu<Trigger: View, Items: View>: View {
    private let bar: Bool
    private let circle: Bool
    private let indicator: Bool
    private let badge: Color?
    private let tintOnly: Bool
    private let items: Items
    private let label: Trigger
    @Environment(\.deskMenuNavigation) private var parent
    @State private var open = false

    init(bar: Bool = false, circle: Bool = false, indicator: Bool = false, tintOnly: Bool = false,
         badge: Color? = nil, @ViewBuilder content: () -> Items, @ViewBuilder label: () -> Trigger) {
        self.bar = bar
        self.circle = circle
        self.indicator = indicator
        self.badge = badge
        self.tintOnly = tintOnly
        self.items = content()
        self.label = label()
    }

    init(_ title: String, @ViewBuilder content: () -> Items) where Trigger == Text {
        self.init(indicator: true, content: content) { Text(verbatim: title) }
    }

    init(_ title: String, deskIcon: String, @ViewBuilder content: () -> Items)
    where Trigger == Label<Text, Image> {
        self.init(indicator: true, content: content) { Label(title, deskIcon: deskIcon) }
    }

    var body: some View {
        if let parent {
            DeskSubmenu(parent: parent, label: label, items: items)
        } else {
            trigger.deskDropdown(isPresented: $open) { items }
        }
    }

    @ViewBuilder private var trigger: some View {
        if circle {
            Button { open.toggle() } label: { label }
                .buttonStyle(DeskCircleStyle(subdued: true, selected: open))
                .accessibilityAddTraits(open ? .isSelected : [])
        } else if bar {
            Button { open.toggle() } label: { label }
                .deskBarControl(selected: open)
        } else if indicator {
            Button { open.toggle() } label: {
                HStack(spacing: DeskDropdownStyle.spacing) {
                    label
                    Image(deskIcon: "chevron.down").font(.system(size: 10)).foregroundStyle(.secondary)
                        .fixedSize().accessibilityHidden(true)
                }
            }
            .buttonStyle(DeskDropdownStyle(selected: open, badge: badge))
            .accessibilityAddTraits(open ? .isSelected : [])
        } else {
            Button { open.toggle() } label: { label }
                .buttonStyle(DeskActionStyle(selected: open, tintOnly: tintOnly))
        }
    }
}

struct DeskMenuChoice: View {
    let title: String
    let icon: String?
    let selected: Bool
    let action: () -> Void
    init(_ title: String, icon: String? = nil, selected: Bool, action: @escaping () -> Void) {
        self.title = title
        self.icon = icon
        self.selected = selected
        self.action = action
    }
    var body: some View {
        DeskMenuAction(action: action) {
            HStack(spacing: 10) {
                if let icon { Label(title, deskIcon: icon) }
                else { Text(verbatim: title) }
                Spacer(minLength: 4)
                if selected { Image(deskIcon: "checkmark").font(.system(size: 13)) }
            }
        }.accessibilityAddTraits(selected ? .isSelected : [])
    }
}

struct DeskMenuSeparator: View {
    var body: some View {
        Rectangle().fill(Color.primary.opacity(0.08)).frame(height: 1)
            .padding(.horizontal, 8).padding(.vertical, 6)
    }
}

@Observable private final class DeskMenuNavigation {
    var active: UUID?
    var expanded: UUID?
    struct Activation: Equatable {
        let id = UUID()
        let submenuOnly: Bool
    }
    var activation: Activation?
    @ObservationIgnored private var pending: Task<Void, Never>?
    @ObservationIgnored private var hovered: UUID?
    @ObservationIgnored private var departure: CGPoint?
    @ObservationIgnored private var previousPoint: CGPoint?
    @ObservationIgnored var childFrame: CGRect?

    func select(_ id: UUID?, submenu: Bool) {
        pending?.cancel()
        if expanded != id || !submenu { childFrame = nil }
        active = id
        expanded = submenu ? id : nil
    }

    func enteredChild() {
        pending?.cancel()
        hovered = nil
        active = expanded
        departure = nil
        previousPoint = nil
    }

    // Protect the triangle from the last point on the parent row to the two
    // near corners of its child. This also works for a left-opening branch.
    private func headingToChild(_ point: CGPoint) -> Bool {
        guard let from = departure, let frame = childFrame else { return false }
        let edge = frame.midX > from.x ? frame.minX : frame.maxX
        guard let previous = previousPoint, edge != from.x,
              (point.x - previous.x) * (edge - from.x) > 0 else { return false }
        let progress = (point.x - from.x) / (edge - from.x)
        guard progress > 0, progress <= 1 else { return false }
        let top = from.y + progress * (frame.minY - from.y)
        let bottom = from.y + progress * (frame.maxY - from.y)
        return (top - 8 ... bottom + 8).contains(point.y)
    }

    func hover(_ id: UUID, phase: HoverPhase, submenu: Bool) {
        guard case .active(let point) = phase else {
            guard hovered == id else { return }
            hovered = nil
            pending?.cancel()
            if expanded == nil && active == id { active = nil }
            return
        }
        let entering = hovered != id
        hovered = id
        defer { previousPoint = point }
        // Highlight follows the cursor immediately. Only the lifetime of a
        // branch being crossed diagonally needs protection.
        if active != id { active = id }
        if expanded == nil || expanded == id { departure = point }
        if expanded == id { return }
        let crossing = expanded != nil && headingToChild(point)
        if expanded != nil && !crossing {
            select(id, submenu: submenu)
            return
        }
        guard crossing || (entering && submenu) else { return }
        pending?.cancel()
        pending = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(crossing ? 190 : 120))
            guard !Task.isCancelled, self?.hovered == id else { return }
            self?.select(id, submenu: submenu)
        }
    }
}

private extension EnvironmentValues {
    @Entry var deskMenuNavigation: DeskMenuNavigation?
}

private struct DeskMenuIDs: PreferenceKey {
    static let defaultValue: [UUID] = []
    static func reduce(value: inout [UUID], nextValue: () -> [UUID]) { value += nextValue() }
}

private struct DeskMenuScrollTarget: PreferenceKey {
    static let defaultValue: UUID? = nil
    static func reduce(value: inout UUID?, nextValue: () -> UUID?) { value = nextValue() ?? value }
}

private struct DeskMenuList<Items: View>: View {
    var parent: DeskMenuNavigation?
    var width = DeskMenuMetrics.width
    var inline = false
    @ViewBuilder let items: Items
    @State private var navigation = DeskMenuNavigation()
    @State private var ids: [UUID] = []
    @State private var keyboardTarget: UUID?
    @FocusState private var focused: Bool
    @Environment(\.deskDismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 0) { items }
            .deskFont(.system(size: 14)).foregroundStyle(.primary)
            .labelStyle(DeskMenuLabelStyle())
            .environment(\.deskMenuNavigation, navigation)
            .padding(DeskMenuMetrics.inset).frame(width: width)
            .focusable(!inline).focusEffectDisabled().focused($focused)
            .onAppear { if !inline { focused = true } }
            .onPreferenceChange(DeskMenuIDs.self) { ids = $0 }
            .preference(key: DeskMenuScrollTarget.self, value: keyboardTarget)
            .onChange(of: navigation.expanded) { _, value in
                if !inline && value == nil { focused = true }
            }
            .onKeyPress(.upArrow) { move(-1) }
            .onKeyPress(.downArrow) { move(1) }
            .onKeyPress(.rightArrow) { activate(onlySubmenu: true) }
            .onKeyPress(.return) { activate(onlySubmenu: false) }
            .onKeyPress(.leftArrow) {
                guard let parent else { return .ignored }
                parent.select(parent.active, submenu: false)
                return .handled
            }
            .onKeyPress(.escape) {
                if let parent { parent.select(parent.active, submenu: false) }
                else { dismiss() }
                return .handled
            }
    }

    private func move(_ step: Int) -> KeyPress.Result {
        guard !ids.isEmpty else { return .handled }
        let index = navigation.active.flatMap { ids.firstIndex(of: $0) } ?? (step > 0 ? -1 : 0)
        let next = ids[(index + step + ids.count) % ids.count]
        keyboardTarget = next
        navigation.select(next, submenu: false)
        return .handled
    }

    private func activate(onlySubmenu: Bool) -> KeyPress.Result {
        guard navigation.active != nil else { return .handled }
        navigation.activation = .init(submenuOnly: onlySubmenu)
        return .handled
    }
}

private struct DeskMenuLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 9) {
            configuration.icon.font(.system(size: 16)).opacity(0.65).frame(width: 16)
            configuration.title
        }
    }
}

struct DeskMenuToggle<Title: View>: View {
    @Binding var isOn: Bool
    let label: Title

    init(isOn: Binding<Bool>, @ViewBuilder label: () -> Title) {
        _isOn = isOn
        self.label = label()
    }

    init(_ title: String, isOn: Binding<Bool>) where Title == Text {
        self.init(isOn: isOn) { Text(verbatim: title) }
    }

    var body: some View {
        DeskMenuAction { isOn.toggle() } label: {
            label
            Spacer(minLength: 4)
            if isOn { Image(deskIcon: "checkmark").font(.system(size: 13)) }
        }.accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

/// Keep dismissal in the actual action. VoiceOver's press can bypass a
/// PrimitiveButtonStyle and invoke the original action directly.
struct DeskMenuAction<Title: View>: View {
    private let role: ButtonRole?
    private let submenu: UUID?
    private let action: () -> Void
    private let label: Title

    init(role: ButtonRole? = nil, submenu: UUID? = nil,
         action: @escaping () -> Void, @ViewBuilder label: () -> Title) {
        self.role = role
        self.submenu = submenu
        self.action = action
        self.label = label()
    }

    init(_ title: String, role: ButtonRole? = nil, action: @escaping () -> Void) where Title == Text {
        self.init(role: role, action: action) { Text(verbatim: title) }
    }

    init(_ title: String, deskIcon: String, role: ButtonRole? = nil, action: @escaping () -> Void)
    where Title == Label<Text, Image> {
        self.init(role: role, action: action) { Label(title, deskIcon: deskIcon) }
    }

    @Environment(\.deskMenuNavigation) private var navigation
    @Environment(\.deskDismiss) private var dismiss
    @Environment(\.isEnabled) private var enabled
    @Environment(\.colorScheme) private var scheme
    @State private var row = UUID()
    private var id: UUID { submenu ?? row }

    var body: some View {
        let highlighted = enabled && navigation?.active == id
        return Button(action: invoke) {
            HStack(spacing: 0) { label }
                .lineLimit(1).truncationMode(.tail)
                .foregroundStyle(role == .destructive ? Color.red : Color.primary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 8).frame(minHeight: DeskMenuMetrics.rowHeight)
                .deskMeasure("菜单项", .control)
                .background(Color.primary.opacity(highlighted ? (scheme == .dark ? 0.09 : 0.06) : 0),
                            in: .rect(cornerRadius: 8))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain).focusable(false)
        .deskHandCursor()
        .opacity(enabled ? 1 : 0.46)
        .onContinuousHover(coordinateSpace: .global) { phase in
            if enabled { navigation?.hover(id, phase: phase, submenu: submenu != nil) }
        }
        .id(id)
        .preference(key: DeskMenuIDs.self, value: enabled ? [id] : [])
        .onChange(of: navigation?.activation) { _, press in
            if let press, highlighted, submenu != nil || !press.submenuOnly { invoke() }
        }
    }

    private func invoke() {
        if submenu == nil { dismiss() }
        action()
    }
}

/// Pass only the open branch to the outer panel, above the list's scroll clip.
/// No extra window or mouse-sensitive gap between the two columns.
private struct DeskMenuBranch {
    let id: UUID
    let parent: DeskMenuNavigation
    let anchor: Anchor<CGRect>
    let content: AnyView
}

private struct DeskMenuBranchKey: PreferenceKey {
    static let defaultValue: DeskMenuBranch? = nil
    static func reduce(value: inout DeskMenuBranch?, nextValue: () -> DeskMenuBranch?) {
        value = nextValue() ?? value
    }
}

private struct DeskSubmenu<Label: View, Items: View>: View {
    let parent: DeskMenuNavigation
    let label: Label
    let items: Items
    @Environment(\.self) private var environment
    @State private var id = UUID()

    var body: some View {
        DeskMenuAction(submenu: id) {
            parent.select(id, submenu: true)
        } label: {
            label
            Spacer(minLength: 4)
            Image(deskIcon: "chevron.right").font(.system(size: 11)).foregroundStyle(.secondary)
        }
        .anchorPreference(key: DeskMenuBranchKey.self, value: .bounds) { anchor in
            guard parent.expanded == id else { return nil }
            let list = DeskMenuList(parent: parent) { items }.environment(\.self, environment)
            return DeskMenuBranch(id: id, parent: parent, anchor: anchor, content: AnyView(list))
        }
    }
}

struct DeskMenuSurface: View {
    let anchor: CGRect
    let content: AnyView
    private let parent: DeskMenuNavigation?

    var body: some View {
        DeskMenuColumn(anchor: anchor, content: content, parent: parent)
            .overlayPreferenceValue(DeskMenuBranchKey.self) { branch in
                if let branch {
                    GeometryReader { proxy in
                        DeskMenuSurface(anchor: proxy[branch.anchor], content: branch.content, parent: branch.parent)
                            .id(branch.id)
                    }
                }
            }
            .transformPreference(DeskMenuBranchKey.self) { $0 = nil }
    }
}

extension DeskMenuSurface {
    init(anchor: CGRect, content: AnyView) {
        self.init(anchor: anchor, content: content, parent: nil)
    }
}

/// Reuse the menu's items and surface without taking focus or closing the surrounding panel.
struct DeskInlineMenu<Items: View>: View {
    @ViewBuilder let items: Items

    var body: some View {
        DeskMenuList(inline: true) { items }
            .environment(\.deskDismiss, DeskDismiss {})
            .modifier(DeskMenuChrome())
    }
}

private struct DeskMenuChrome: ViewModifier {
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: DeskMenuMetrics.radius, style: .continuous)
        content
            .background(scheme == .dark ? Color(red: 37/255, green: 38/255, blue: 42/255) : Color.white)
            .deskMeasurementLayer()
            .clipShape(shape)
            .overlay(shape.strokeBorder(Color.primary.opacity(scheme == .dark ? 0.12 : 0.095), lineWidth: 1)
                .allowsHitTesting(false))
            .contentShape(shape)
            .shadow(color: .black.opacity(scheme == .dark ? 0.12 : 0.024), radius: 2, y: 1)
            .shadow(color: .black.opacity(scheme == .dark ? 0.19 : 0.055), radius: 8, y: 4)
    }
}

private struct DeskMenuColumn: View {
    let anchor: CGRect
    let content: AnyView
    let parent: DeskMenuNavigation?
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var appeared = false

    var body: some View {
        GeometryReader { proxy in
            let child = parent != nil
            let right = child || anchor.size == .zero
                ? anchor.maxX + DeskMenuMetrics.width + DeskMenuMetrics.margin > proxy.size.width
                : anchor.midX > proxy.size.width / 2
            let above = !child && anchor.midY > proxy.size.height / 2
            let origin = UnitPoint(x: right ? 1 : 0, y: above ? 1 : 0)
            let visible = appeared || reduced
            DeskPanelPlacement(anchor: anchor, edge: child ? .leading : .top, isMenu: true) {
                ScrollViewReader { reader in
                    DeskScrollView([.horizontal, .vertical]) { content.fixedSize() }
                        .scrollBounceBehavior(.basedOnSize, axes: [.horizontal, .vertical])
                        .onPreferenceChange(DeskMenuScrollTarget.self) { id in
                            if let id { reader.scrollTo(id) }
                        }
                }
                    .background { DeskMenuTarget() }
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame in
                        parent?.childFrame = frame
                    }
                    .onHover { inside in
                        if inside { parent?.enteredChild() }
                    }
                    .modifier(DeskMenuChrome())
                    .animation(reduced ? nil : .timingCurve(0.2, 0.8, 0.2, 1, duration: 0.15)) { layer in
                        layer.scaleEffect(visible ? 1 : 0.965, anchor: origin).opacity(visible ? 1 : 0)
                    }
            }.padding(DeskMenuMetrics.margin)
        }
        .onAppear { appeared = true }
    }
}

/// Use tagged options just like Picker, but present dropdowns with the desk's
/// menu. Resolve the tags separately in each hosting root, never exporting a
/// SwiftUI Subview across the panel boundary.
struct DeskPicker<Selection: Hashable, Options: View>: View {
    let title: String
    @Binding var selection: Selection
    let options: Options

    init(_ title: String, selection: Binding<Selection>, @ViewBuilder content: () -> Options) {
        self.title = title
        self._selection = selection
        self.options = content()
    }

    var body: some View {
        LabeledContent {
            DeskMenu(indicator: true) {
                ForEach(subviews: options) { item in
                    if let value = item.containerValues.tag(for: Selection.self) {
                        DeskMenuAction { selection = value } label: {
                            HStack(spacing: 4) {
                                item
                                Spacer(minLength: 4)
                                if value == selection { Image(deskIcon: "checkmark") }
                            }
                        }.accessibilityAddTraits(value == selection ? .isSelected : [])
                    } else { item }
                }
            } label: {
                Group(subviews: options) { items in
                    if let selected = items.first(where: { $0.containerValues.hasTag(selection) }) {
                        selected
                    } else { Text("—").foregroundStyle(.secondary) }
                }
            }
        } label: {
            if !title.isEmpty { Text(verbatim: title) }
        }
    }
}
