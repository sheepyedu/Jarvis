import SwiftUI

/// 轻反馈按钮. The label sets the hit area. A square label produces a circle.
struct DeskActionStyle: ButtonStyle {
    var subdued = false
    var selected = false
    var tintOnly = false

    func makeBody(configuration: Configuration) -> some View {
        apply(to: configuration.label, pressed: configuration.isPressed)
    }

    // Also used by QuietPill, which supplies its own padding and resting border.
    func apply(to label: some View, pressed: Bool) -> some View {
        label.modifier(Feedback(subdued: subdued, selected: selected, tintOnly: tintOnly, pressed: pressed))
    }

    private struct Feedback: ViewModifier {
        let subdued: Bool
        let selected: Bool
        let tintOnly: Bool
        let pressed: Bool
        @Environment(\.isEnabled) private var enabled
        @Environment(\.accessibilityReduceMotion) private var reduce
        @State private var hovering = false
        @State private var releaseAfter: ContinuousClock.Instant?

        func body(content: Content) -> some View {
            let down = enabled && (pressed || releaseAfter != nil)
            let highlighted = enabled && (hovering || selected || down)
            Group {
                if tintOnly {
                    content.foregroundStyle(Color.primary.opacity(highlighted ? 0.90 : 0.40))
                } else if subdued {
                    content.foregroundStyle(highlighted ? Color.primary : Color.secondary)
                } else {
                    content
                }
            }
            .background(.primary.opacity(highlighted && !tintOnly ? 0.07 : 0), in: Capsule())
            .scaleEffect(!reduce && down ? 0.92 : 1)
            .opacity(enabled ? (down ? 0.70 : 1) : 0.50)
            .animation(reduce ? nil : .easeOut(duration: 0.11), value: highlighted)
            .animation(reduce ? nil : .snappy(duration: 0.16, extraBounce: 0.05), value: down)
            // Keep tracking and hit testing outside the animated transform.
            .contentShape(Rectangle())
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

/// 胶囊选择按钮. Use the same hit area and feedback for access and model pickers.
struct DeskCapsuleStyle: ButtonStyle {
    static let horizontalInset: CGFloat = 12
    static let minHeight: CGFloat = 30
    static let spacing: CGFloat = 5

    var subdued = false
    var selected = false

    func makeBody(configuration: Configuration) -> some View {
        let label = configuration.label
            .padding(.horizontal, Self.horizontalInset)
            .frame(minHeight: Self.minHeight)
        return DeskActionStyle(subdued: subdued, selected: selected)
            .apply(to: label, pressed: configuration.isPressed)
    }
}
