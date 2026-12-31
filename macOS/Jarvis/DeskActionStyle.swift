import SwiftUI

/// 轻反馈按钮. The resting hit shape stays fixed while the face scales.
struct DeskActionStyle: ButtonStyle {
    static let iconSide: CGFloat = 30
    static let iconRadius: CGFloat = 8
    static let iconGap: CGFloat = 2
    static let iconShape = RoundedRectangle(cornerRadius: iconRadius, style: .continuous)

    var subdued = false
    var selected = false
    var tintOnly = false
    var iconSize: CGFloat?

    func makeBody(configuration: Configuration) -> some View {
        apply(to: label(configuration.label), pressed: configuration.isPressed, in: Self.iconShape)
    }

    @ViewBuilder private func label(_ content: Configuration.Label) -> some View {
        if let iconSize {
            content.font(.system(size: iconSize / 2, weight: .medium))
                .symbolRenderingMode(.monochrome)
                .deskMeasure("按钮图标", .glyph)
                .frame(width: iconSize, height: iconSize)
        } else {
            content
        }
    }

    // Also used by QuietPill, which supplies its own padding and resting border.
    func apply<S: Shape>(to label: some View, pressed: Bool, in shape: S) -> some View {
        label.modifier(Feedback(subdued: subdued, selected: selected, tintOnly: tintOnly,
                                pressed: pressed, shape: shape))
    }

    private struct Feedback<S: Shape>: ViewModifier {
        let subdued: Bool
        let selected: Bool
        let tintOnly: Bool
        let pressed: Bool
        let shape: S
        @Environment(\.isEnabled) private var enabled
        @Environment(\.accessibilityReduceMotion) private var reduce
        @State private var hovering = false
        @State private var releaseAfter: ContinuousClock.Instant?

        func body(content: Content) -> some View {
            let down = enabled && (pressed || releaseAfter != nil)
            let highlighted = enabled && (hovering || selected || down)
            Group {
                if tintOnly {
                    content.foregroundStyle(Color.primary.opacity(down ? 1 : highlighted ? 0.90 : 0.40))
                } else if subdued {
                    content.foregroundStyle(highlighted ? Color.primary : Color.secondary)
                } else {
                    content
                }
            }
            .background(.primary.opacity(highlighted && !tintOnly ? (selected ? 0.10 : 0.07) : 0), in: shape)
            .scaleEffect(!tintOnly && !reduce && down ? 0.92 : 1)
            .opacity(enabled ? (down && !tintOnly ? 0.70 : 1) : 0.50)
            .animation(reduce ? nil : .easeOut(duration: 0.11), value: highlighted)
            .animation(reduce ? nil : .snappy(duration: 0.16, extraBounce: 0.05), value: down)
            // Keep tracking and hit testing outside the animated transform.
            .contentShape(.interaction, shape)
            .onHover { hovering = $0 }
            // Tap-to-click can deliver down and up in one frame. Keep only
            // the visual feedback alive. Button still owns the action.
            .onChange(of: pressed) { _, pressed in
                guard enabled, pressed else { return }
                let deadline = ContinuousClock.now + .milliseconds(90)
                releaseAfter = deadline
                Task { @MainActor in
                    try? await Task.sleep(until: deadline, clock: .continuous)
                    if releaseAfter == deadline { releaseAfter = nil }
                }
            }
            .deskHandCursor()
        }
    }
}

/// The composer’s end buttons share the height of the access and model pickers.
struct DeskCircleStyle: ButtonStyle {
    var subdued = false
    var selected = false
    var fill: Color = .clear

    func makeBody(configuration: Configuration) -> some View {
        let side = DeskCapsuleStyle.minHeight
        let face = configuration.label
            .frame(width: side, height: side)
            .background(fill, in: Circle())
        return DeskActionStyle(subdued: subdued, selected: selected)
            .apply(to: face, pressed: configuration.isPressed, in: Circle())
    }
}

extension EnvironmentValues {
    @Entry var deskGroupedActions = false
}

extension View {
    /// A single row of actions, including text menus, shares the icon buttons' geometry.
    func deskActionGroup() -> some View {
        buttonStyle(QuietPill(compact: true))
            .environment(\.deskGroupedActions, true)
    }

    /// Pass the panel's existing content padding when the footer lives inside it.
    func deskSheetFooter(outerInset: CGFloat = 0) -> some View {
        deskActionGroup()
            .padding([.horizontal, .bottom], DeskSurfaceStyle.footerInset - outerInset)
    }
}

/// Standard actions use an outline. Primary actions keep their tint without a system bezel.
struct QuietPill: ButtonStyle {
    var compact = false
    var selected = false
    var prominent = false
    @State private var hovering = false
    @Environment(\.colorScheme) private var scheme
    @Environment(\.controlSize) private var controlSize
    @Environment(\.deskGroupedActions) private var grouped

    @ViewBuilder
    func makeBody(configuration: Configuration) -> some View {
        if grouped {
            face(configuration, in: DeskActionStyle.iconShape, inset: 11, height: DeskActionStyle.iconSide)
                .lineLimit(1)
        } else {
            let small = compact && (controlSize == .small || controlSize == .mini)
            let regular = compact && controlSize != .large && controlSize != .extraLarge
            face(configuration, in: Capsule(style: .circular), inset: small ? 8 : regular ? 11 : 15,
                 height: small ? 24 : regular ? 30 : 34)
        }
    }

    private func face<S: InsettableShape>(
        _ configuration: Configuration, in shape: S, inset: CGFloat, height: CGFloat
    ) -> some View {
        let destructive = configuration.role == .destructive
        let filled = prominent && !destructive
        let label = configuration.label
            .padding(.horizontal, inset)
            .frame(minHeight: height)
            .foregroundStyle(destructive ? Color.red : filled ? Color.white : Color.primary.opacity(0.86))
            .background {
                if filled {
                    shape.fill(.tint)
                        .overlay(shape.fill(.black.opacity(hovering ? 0.09 : 0)))
                        .onHover { hovering = $0 }
                } else {
                    shape.fill(.primary.opacity(scheme == .dark ? 0.025 : 0.009))
                        .strokeBorder(.primary.opacity(0.115))
                }
            }
        return DeskActionStyle(selected: selected).apply(to: label, pressed: configuration.isPressed, in: shape)
    }
}

extension ButtonStyle where Self == QuietPill {
    static var deskPrimary: Self { .init(compact: true, prominent: true) }
}

/// Neutral filled actions keep their contrast in both appearances.
struct DeskMonochromeStyle: ButtonStyle {
    @Environment(\.colorScheme) private var scheme
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        let face = configuration.label
            .deskFont(.system(size: 13, weight: .medium))
            .lineLimit(1)
            .padding(.horizontal, 11)
            .frame(minHeight: DeskActionStyle.iconSide)
            .foregroundStyle(scheme == .dark ? Color(white: 0.1) : .white)
            .background(.primary.opacity(hovering ? 0.80 : 0.92), in: DeskActionStyle.iconShape)
        return DeskActionStyle().apply(to: face, pressed: configuration.isPressed, in: DeskActionStyle.iconShape)
            .onHover { hovering = $0 }
    }
}

/// Keep a menu's anchor and its entire hit area fixed while the menu opens.
private struct PickerFeedback<S: Shape>: ViewModifier {
    let shape: S
    let selected: Bool
    var subdued = false
    @Environment(\.isEnabled) private var enabled
    @State private var hovering = false

    func body(content: Content) -> some View {
        let highlighted = enabled && (hovering || selected)
        content
            .foregroundStyle(subdued && !highlighted ? Color.secondary : Color.primary)
            .background(.primary.opacity(highlighted ? 0.07 : 0), in: shape)
            .opacity(enabled ? 1 : 0.5)
            .contentShape(.interaction, shape)
            .onHover { hovering = $0 }
            .deskHandCursor()
    }
}

/// 文字下拉按钮. Status menus share the same metrics with a semantic tint.
struct DeskDropdownStyle: ButtonStyle {
    static let horizontalInset: CGFloat = 10
    static let minHeight: CGFloat = 27
    static let spacing: CGFloat = 8
    static let radius = DeskActionStyle.iconRadius

    var selected = false
    var badge: Color?
    @Environment(\.deskGroupedActions) private var grouped

    // Also used for read-only previews of memory status.
    func face(_ label: some View, height: CGFloat = Self.minHeight) -> some View {
        label.lineLimit(1)
            .padding(.horizontal, Self.horizontalInset)
            .frame(minHeight: height)
            .background(badge ?? Color.primary.opacity(0.06), in: DeskActionStyle.iconShape)
    }

    func makeBody(configuration: Configuration) -> some View {
        face(configuration.label, height: grouped ? DeskActionStyle.iconSide : Self.minHeight)
            .modifier(PickerFeedback(shape: DeskActionStyle.iconShape, selected: selected || configuration.isPressed))
    }
}

/// 胶囊选择按钮. Reserved for the chat composer's access and model menus.
struct DeskCapsuleStyle: ButtonStyle {
    static let horizontalInset: CGFloat = 12
    static let minHeight: CGFloat = 30
    static let spacing: CGFloat = 5

    var subdued = false
    var selected = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .padding(.horizontal, Self.horizontalInset)
            .frame(minHeight: Self.minHeight)
            .modifier(PickerFeedback(shape: Capsule(), selected: selected, subdued: subdued))
    }
}

/// Inline and section-header links keep their layout and change ink only.
/// The text and chevron inherit the same color, including while pressed.
struct DeskTextLinkStyle: ButtonStyle {
    var tint: Color?
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduce
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        let highlighted = enabled && (hovering || configuration.isPressed)
        configuration.label
            .foregroundStyle(tint ?? (highlighted ? Color.primary : Color.secondary))
            .opacity(!enabled ? 0.45 : tint != nil && !highlighted ? 0.78 : 1)
            .animation(reduce ? nil : .easeOut(duration: 0.12), value: highlighted)
            .frame(minHeight: 24)
            .contentShape(Rectangle())
            .onHover { hovering = $0 }
            .deskHandCursor()
    }
}
