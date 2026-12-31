import SwiftUI

/// Toolbars and the rail share one icon interaction. Grouping only sets spacing.
struct DeskBarGroup<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        HStack(spacing: DeskActionStyle.iconGap) { content }
            .deskMeasure("工具按钮组", .region)
    }
}

typealias DeskBarButton = ToolGlyph

private enum DisclosureMotion {
    static let animation = Animation.smooth(duration: 0.24)
}

struct DeskDisclosureChevron: View {
    let expanded: Bool
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        Image(deskIcon: "chevron.right")
            .rotationEffect(.degrees(expanded ? 90 : 0))
            .animation(reduced ? nil : DisclosureMotion.animation, value: expanded)
            .accessibilityHidden(true)
    }
}

/// Keep the natural content height while the viewport opens downward.
/// Siblings move with the visible edge, even when the window width changes.
private struct DisclosureViewport: Layout {
    let progress: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let body = subviews.first else { return .zero }
        let size = body.sizeThatFits(.init(width: proposal.width, height: nil))
        return CGSize(width: size.width, height: size.height * progress)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, anchor: .topLeading, proposal: .init(width: bounds.width, height: nil))
    }
}

/// Driving the lifecycle from the presented fraction keeps the same views on
/// a quick reversal, but releases heavy content when fully collapsed.
private struct DisclosureReveal<Content: View>: View, Animatable {
    var progress: CGFloat
    @ViewBuilder let content: () -> Content

    nonisolated var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    var body: some View {
        DisclosureViewport(progress: min(1, max(0, progress))) {
            if progress > 0 {
                content().transition(.identity)
            }
        }
        .clipped()
        .contentShape(Rectangle())
    }
}

struct DeskDisclosureBody<Content: View>: View {
    let expanded: Bool
    var spacing: CGFloat = 8
    @ViewBuilder let content: () -> Content
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        DisclosureReveal(progress: expanded ? 1 : 0) {
            VStack(alignment: .leading, spacing: spacing) { content() }
                .padding(.top, spacing)
        }
        .allowsHitTesting(expanded)
        .accessibilityHidden(!expanded)
        .animation(reduced ? nil : DisclosureMotion.animation, value: expanded)
    }
}

struct DeskDisclosureStyle: DisclosureGroupStyle {
    @Environment(\.locale) private var locale

    func makeBody(configuration: Configuration) -> some View {
        let expanded = configuration.isExpanded
        let english = locale.language.languageCode != "zh"
        return VStack(alignment: .leading, spacing: 0) {
            Button { configuration.isExpanded.toggle() } label: {
                HStack(spacing: 6) {
                    DeskDisclosureChevron(expanded: expanded)
                        .font(.system(size: 10, weight: .semibold)).frame(width: 10)
                    configuration.label
                }.contentShape(Rectangle())
            }
            .buttonStyle(DeskTextLinkStyle(tint: .primary))
            .accessibilityValue(expanded ? (english ? "Expanded" : "已展开") : (english ? "Collapsed" : "已收起"))
            .onKeyPress(.rightArrow) { configuration.isExpanded = true; return .handled }
            .onKeyPress(.leftArrow) { configuration.isExpanded = false; return .handled }
            DeskDisclosureBody(expanded: expanded) {
                // SwiftUI consumes the outer style at the first group.
                configuration.content.disclosureGroupStyle(DeskDisclosureStyle())
            }
            .padding(.leading, 16)
        }
    }
}

struct ToolGlyph: View {
    static let side = DeskActionStyle.iconSide
    let icon: String
    let hint: String
    let keys: [String]
    let rail: Bool
    let selected: Bool
    let action: () -> Void

    init(_ icon: String, _ hint: String, keys: [String] = [], rail: Bool = false,
         selected: Bool = false, action: @escaping () -> Void) {
        self.icon = icon
        self.hint = hint
        self.keys = keys
        self.rail = rail
        self.selected = selected
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            if rail { RailGlyph(symbol: icon) }
            else { Image(deskIcon: icon) }
        }
        .deskBarControl(selected: selected)
        .deskTooltip(icon == "xmark" ? "" : hint, keys: keys)
        .accessibilityLabel(hint)
    }
}

/// Content navigation uses independent, label-sized tabs like the Materials toolbar.
struct DeskPageTabs<Value: Hashable>: View {
    struct Item {
        let value: Value
        let title: String
        let icon: String?
        let identifier: String?

        init(_ value: Value, _ title: String, icon: String? = nil, identifier: String? = nil) {
            self.value = value
            self.title = title
            self.icon = icon
            self.identifier = identifier
        }
    }

    private let title: String
    @Binding private var selection: Value
    private let items: [Item]
    @FocusState private var focused: Value?

    init(_ title: String, selection: Binding<Value>, _ items: [Item]) {
        self.title = title
        _selection = selection
        self.items = items
    }

    var body: some View {
        HStack(spacing: 6) {
            ForEach(items, id: \.value) { item in
                let selected = selection == item.value
                Button { selection = item.value } label: {
                    HStack(spacing: 6) {
                        if let icon = item.icon { Image(deskIcon: icon).accessibilityHidden(true) }
                        Text(verbatim: item.title).lineLimit(1).monospacedDigit()
                    }
                    .deskFont(.system(size: 13, weight: .medium))
                    .padding(.horizontal, 10).frame(height: PageTabStyle.height)
                }
                .buttonStyle(PageTabStyle(selected: selected))
                .focused($focused, equals: item.value)
                .accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityIdentifier(item.identifier ?? item.title)
            }
        }
        .onMoveCommand { direction in
            guard let focused, let index = items.firstIndex(where: { $0.value == focused }),
                  direction == .left || direction == .right else { return }
            let next = index + (direction == .left ? -1 : 1)
            guard items.indices.contains(next) else { return }
            selection = items[next].value
            self.focused = selection
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title)
        .deskMeasure("分页标签", .control)
    }
}

struct PageTabStyle: ButtonStyle {
    static let height: CGFloat = 32
    let selected: Bool
    @State private var hovered = false
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        let highlighted = selected || (enabled && (hovered || configuration.isPressed))
        configuration.label
            .foregroundStyle(selected ? Color.primary : Color.secondary)
            .background(Color.primary.opacity(highlighted ? 0.075 : 0), in: .rect(cornerRadius: 9))
            .contentShape(Rectangle())
            .opacity(enabled ? 1 : 0.5)
            .onHover { hovered = $0 }
            .deskHandCursor()
    }
}

extension View {
    func deskBarControl(selected: Bool = false, side: CGFloat = DeskActionStyle.iconSide) -> some View {
        buttonStyle(DeskActionStyle(subdued: true, selected: selected, iconSize: side))
            .accessibilityAddTraits(selected ? .isSelected : [])
            .deskMeasure("图标按钮", .control)
    }
}
