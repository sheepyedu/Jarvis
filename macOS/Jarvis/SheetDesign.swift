import SwiftUI

/// Shared chrome for task-oriented sheets. Keep the system window, focus
/// ring, keyboard traversal and destructive alerts in AppKit's control.
struct SheetHeading: View {
    let title: String
    let symbol: String
    let tone: Color
    let detail: String?
    @Environment(\.accessibilityReduceMotion) private var reduced

    init(_ title: String, _ symbol: String, tone: Color = .accentColor, detail: String? = nil) {
        self.title = title
        self.symbol = symbol
        self.tone = tone
        self.detail = detail
    }

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: symbol)
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(tone)
                .symbolRenderingMode(.hierarchical)
                .contentTransition(reduced ? .identity : .symbolEffect(.replace))
                .frame(width: 38, height: 38)
                .background(tone.opacity(0.12).gradient, in: .rect(cornerRadius: 12))
                .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(tone.opacity(0.16)) }
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: title)
                    .font(.system(size: 18, weight: .semibold))
                    .accessibilityAddTraits(.isHeader)
                if let detail, !detail.isEmpty {
                    Text(verbatim: detail).font(.callout).foregroundStyle(.secondary)
                }
            }.fixedSize(horizontal: false, vertical: true)
        }
        .animation(reduced ? nil : .smooth(duration: 0.2), value: symbol)
    }
}

private struct SheetTint: ViewModifier {
    let tone: Color
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @Environment(\.colorSchemeContrast) private var contrast
    func body(content: Content) -> some View {
        content.background {
            ZStack {
                Color(nsColor: .windowBackgroundColor)
                if !opaque && contrast != .increased {
                    RadialGradient(colors: [tone.opacity(scheme == .dark ? 0.105 : 0.075), .clear],
                                   center: .topLeading, startRadius: 12, endRadius: 330)
                }
            }
            .ignoresSafeArea()
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }
}

private struct SheetInset: ViewModifier {
    let inset: CGFloat
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    func body(content: Content) -> some View {
        let border = RoundedRectangle(cornerRadius: 14, style: .continuous)
        content.frame(maxWidth: .infinity, alignment: .leading)
            .padding(inset)
            .background(.white.opacity(scheme == .dark ? 0.047 : 0.72), in: border)
            .overlay { border.strokeBorder(.primary.opacity(contrast == .increased ? 0.35 : 0.09)).allowsHitTesting(false) }
    }
}

extension View {
    func sheetTint(_ color: Color = .accentColor) -> some View { modifier(SheetTint(tone: color)) }

    func sheetInset(_ inset: CGFloat = 14) -> some View { modifier(SheetInset(inset: inset)) }

    func sheetControls() -> some View {
        self.controlSize(.large).buttonStyle(.bordered)
    }

    /// Leave the system menu bar and window controls visible on short displays.
    /// Resolve at presentation; no geometry listeners on the parent page.
    @MainActor func sheetBounds(width: CGFloat, height: CGFloat) -> some View {
        let frame = (NSApp?.keyWindow?.screen ?? NSScreen.main)?.visibleFrame
        return self.frame(width: min(width, max(420, (frame?.width ?? 1440) - 36)),
                          height: min(height, max(365, (frame?.height ?? 900) - 68)))
    }
}

struct SheetNote: View {
    let text: String
    let warning: Bool
    init(_ text: String, warning: Bool = false) {
        self.text = text
        self.warning = warning
    }
    var body: some View {
        Label {
            Text(verbatim: text).fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: warning ? "exclamationmark.triangle.fill" : "info.circle")
                .foregroundStyle(warning ? Color.orange : Color.secondary).accessibilityHidden(true)
        }
        .font(.callout)
        .foregroundStyle(warning ? Color.primary : Color.secondary)
        .labelStyle(.titleAndIcon)
    }
}
