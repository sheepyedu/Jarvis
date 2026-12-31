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

/// Standard actions use an outline. Primary actions keep their tint without a system bezel.
struct QuietPill: ButtonStyle {
    var compact = false
    var selected = false
    var prominent = false
    @State private var hovering = false
    @Environment(\.colorScheme) private var scheme
    @Environment(\.controlSize) private var controlSize

    func makeBody(configuration: Configuration) -> some View {
        let small = compact && (controlSize == .small || controlSize == .mini)
        let regular = compact && controlSize != .large && controlSize != .extraLarge
        let destructive = configuration.role == .destructive
        let filled = prominent && !destructive
        let shape = Capsule(style: .circular)
        let label = configuration.label
            .padding(.horizontal, small ? 8 : regular ? 11 : 15)
            .frame(minHeight: small ? 24 : regular ? 30 : 34)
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

/// 胶囊选择按钮. Keep the label and its menu anchor stationary, even for a quick tap.
struct DeskCapsuleStyle: ButtonStyle {
    static let horizontalInset: CGFloat = 12
    static let minHeight: CGFloat = 30
    static let spacing: CGFloat = 5

    var subdued = false
    var selected = false
    @Environment(\.isEnabled) private var enabled
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        let highlighted = enabled && (hovering || selected)
        configuration.label
            .foregroundStyle(subdued && !highlighted ? Color.secondary : Color.primary)
            .padding(.horizontal, Self.horizontalInset)
            .frame(minHeight: Self.minHeight)
            .background(.primary.opacity(highlighted ? 0.07 : 0), in: Capsule())
            .opacity(enabled ? 1 : 0.5)
            .contentShape(Rectangle())
            .onHover { hovering = $0 }
            .deskHandCursor()
    }
}
