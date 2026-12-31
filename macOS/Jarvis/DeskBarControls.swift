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
                    .padding(.horizontal, 10).frame(height: 32)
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

private struct PageTabStyle: ButtonStyle {
    let selected: Bool
    @State private var hovered = false
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        let active = enabled && (hovered || configuration.isPressed)
        configuration.label
            .foregroundStyle(selected || active ? Color.primary : Color.secondary)
            .background(Color.primary.opacity(configuration.isPressed ? 0.13 : selected ? 0.075 : active ? 0.04 : 0),
                        in: .rect(cornerRadius: 9))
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
