import SwiftUI

/// DeskPanelCard owns the background and outline. Sheets lay out their own content.
struct SheetHeading: View {
    static let iconSide: CGFloat = 38
    private enum Glyph: Equatable {
        case symbol(String, Color)
        case artwork(MemoryArtwork)
    }
    let title: String
    private let glyph: Glyph
    let detail: String?
    @Environment(\.accessibilityReduceMotion) private var reduced

    init(_ title: String, _ symbol: String, tone: Color = .accentColor, detail: String? = nil) {
        self.title = title
        self.glyph = .symbol(symbol, tone)
        self.detail = detail
    }

    init(_ title: String, artwork: MemoryArtwork, detail: String? = nil) {
        self.title = title
        self.glyph = .artwork(artwork)
        self.detail = detail
    }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            switch glyph {
            case let .artwork(artwork):
                artwork.frame(width: Self.iconSide, height: Self.iconSide)
            case let .symbol(symbol, tone):
                Image(deskIcon: symbol)
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(tone)
                    .symbolRenderingMode(.hierarchical)
                    .contentTransition(reduced ? .identity : .symbolEffect(.replace))
                    .frame(width: Self.iconSide, height: Self.iconSide)
                    .background(tone.opacity(0.12).gradient, in: .rect(cornerRadius: 12))
                    .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(tone.opacity(0.16)) }
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: title)
                    .deskFont(.system(size: 18, weight: .semibold))
                    .accessibilityAddTraits(.isHeader)
                if let detail, !detail.isEmpty {
                    Text(verbatim: detail).deskFont(.callout).foregroundStyle(.secondary)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(minHeight: Self.iconSide, alignment: .leading)
        }
        .animation(reduced ? nil : .smooth(duration: 0.2), value: glyph)
    }
}

/// Only full-page sheet bodies opt in. The dividers sit on the clip edges,
/// so they do not resize the viewport or affect its overflow measurement.
struct SheetScrollBody: ViewModifier {
    static let contentInset: CGFloat = 10
    let edges: Edge.Set
    @State private var overflows = false

    func body(content: Content) -> some View {
        content
            .contentMargins(edges, Self.contentInset, for: .scrollContent)
            .onScrollGeometryChange(for: Bool.self) { geometry in
                let height = geometry.contentSize.height + geometry.contentInsets.top + geometry.contentInsets.bottom
                return geometry.containerSize.height > 0 && height > geometry.containerSize.height + 0.5
            } action: { _, value in
                overflows = value
            }
            .overlay {
                if overflows {
                    VStack(spacing: 0) {
                        if edges.contains(.top) { Divider() }
                        Spacer(minLength: 0)
                        if edges.contains(.bottom) { Divider() }
                    }
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                }
            }
    }
}

extension View {
    /// Extend the scroll surface to the panel edges while keeping its content inset.
    @ViewBuilder func deskSheetScroll(_ edges: Edge.Set = .vertical, inset: CGFloat = DeskSurfaceStyle.contentInset) -> some View {
        if edges.isEmpty { deskScrollGutters(inset) }
        else { modifier(SheetScrollBody(edges: edges)).deskScrollGutters(inset) }
    }

    func sheetInset(_ inset: CGFloat = 14) -> some View {
        frame(maxWidth: .infinity, alignment: .leading).padding(inset).deskCard(14)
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
            Image(deskIcon: warning ? "exclamationmark.triangle.fill" : "info.circle")
                .foregroundStyle(warning ? Color.orange : Color.secondary).accessibilityHidden(true)
        }
        .deskFont(.callout)
        .foregroundStyle(warning ? Color.primary : Color.secondary)
        .labelStyle(.titleAndIcon)
    }
}
