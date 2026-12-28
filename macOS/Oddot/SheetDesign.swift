import SwiftUI

/// The six fixed printing inks are declared with the mark in Orb.swift. These
/// semantic pairs resolve against the drawing appearance of each window, including
/// independently hosted AppKit editors, popovers and SwiftUI previews.
extension Aizuri {
    private static func pair(_ day: Int, _ night: Int, contrast: (Int, Int)? = nil) -> Color {
        func color(_ value: Int) -> NSColor { NSColor(cgColor: pigment(value))! }
        let light = color(day), dark = color(night)
        let strongLight = contrast.map { color($0.0) } ?? light
        let strongDark = contrast.map { color($0.1) } ?? dark
        return Color(nsColor: NSColor(name: nil) { appearance in
            switch appearance.bestMatch(from: [.accessibilityHighContrastDarkAqua, .accessibilityHighContrastAqua,
                                                .darkAqua, .aqua]) {
            case .accessibilityHighContrastDarkAqua: strongDark
            case .accessibilityHighContrastAqua: strongLight
            case .darkAqua: dark
            default: light
            }
        })
    }

    // Fixed inks define a ramp. Paper and fields stay opaque even above live Metal.
    static let paper = pair(0xF4EEDF, 0x0C1420)
    static let field = pair(0xF8F4EC, 0x121F31)
    static let surface = pair(0xFCF9F1, 0x1A2D46)
    static let rail = pair(0xE5E9DE, 0x121F31)
    static let well = pair(0xE8EDE5, 0x203750)
    static let selected = pair(0xC6D3CC, 0x2C4D65)
    static let gutter = pair(0xF4EEDF, 0x263E5C)
    static let rule = pair(0xC4CEC5, 0x34506B, contrast: (0x426A7D, 0xAEBFC4))
    static let outline = pair(0x9FB2B0, 0x527187, contrast: (0x1D3657, 0xC6D3CC))

    static let ink = pair(0x1D3657, 0xF4EEDF, contrast: (0x102742, 0xFFFAEE))
    static let secondary = pair(0x385968, 0xB7CAD0, contrast: (0x203D56, 0xE7EDE2))
    static let caption = pair(0x405C69, 0xAEBFC4, contrast: (0x284A61, 0xD3DFD9))
    static let accent = pair(0x315C70, 0xA1C8D0, contrast: (0x1D3657, 0xE3EEE6))
    static let lake = pair(0x295B79, 0x95C3DA)
    static let slate = pair(0x435772, 0xB1C5DD)
    static let jade = pair(0x2F5E5B, 0x92C9BE)
    static let moss = pair(0x455B43, 0xB7CEAC)
    static let warning = pair(0x744E29, 0xE1B87F, contrast: (0x603904, 0xFFE1B1))
    static let danger = pair(0x9C3020, 0xFFA58B, contrast: (0x822311, 0xFFCBBC))
    static let action = pair(0x1D3657, 0xBAD1CE)
    static let onAction = pair(0xF8F4EC, 0x10233C)
    static let night = Color(cgColor: pigment(0x0C1420))
    static let daylight = Color(cgColor: pigment(0xF8F4EC))

    // Preserve the macOS control accent as a second ink in the default swatch.
    static let system = Color(nsColor: NSColor(name: nil) { appearance in
        let dark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        let base = NSColor(cgColor: pigment(dark ? 0xAFD4D2 : 0x284E60))!
        return base.blended(withFraction: 0.13, of: .controlAccentColor) ?? base
    })

    // Keep the original per-source normalization. Quantize its square-root
    // response into four printing inks and reserve the empty ground for zero.
    static func heat(_ count: Int, peak: Int, dark: Bool) -> Color {
        guard count > 0 else { return Aizuri.well }
        let level = sqrt(Double(count) / Double(max(1, peak)))
        switch level {
        case ..<0.32: return dark ? Aizuri.azurite : Aizuri.pale
        case ..<0.58: return Aizuri.celadon
        case ..<0.83: return dark ? Aizuri.pale : Aizuri.azurite
        default: return dark ? Aizuri.washi : Aizuri.indigo
        }
    }

    static let smallRadius: CGFloat = 6
    static let radius: CGFloat = 10
    static let paneRadius: CGFloat = 13
}

/// One inset keyline, inked more firmly for keyboard focus and Increase Contrast.
/// The overlay never intercepts text selection, a drag handle or an accessibility hit.
private struct PrintSurface: ViewModifier {
    let fill: Color
    let radius: CGFloat
    let edge: Color?
    let focused: Bool
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceTransparency) private var opaque
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        let strong = contrast == .increased
        let line = focused ? Aizuri.accent : strong ? Aizuri.secondary : (edge ?? Aizuri.rule)
        content
            .background {
                if opaque { shape.fill(Aizuri.field) }
                shape.fill(fill)
            }
            .overlay {
                shape.strokeBorder(line, lineWidth: strong || focused ? 1.5 : 0.8)
                    .allowsHitTesting(false).accessibilityHidden(true)
            }
    }
}

extension View {
    func printSurface(_ fill: Color = Aizuri.surface, radius: CGFloat = Aizuri.radius,
                      edge: Color? = nil, focused: Bool = false) -> some View {
        modifier(PrintSurface(fill: fill, radius: radius, edge: edge, focused: focused))
    }
}

/// A small four-step imprint. It can mark a section boundary without extra copy.
struct AizuriRegister: View {
    var body: some View {
        HStack(spacing: 2) {
            ForEach(0..<4, id: \.self) { index in
                Rectangle().fill([Aizuri.pale, Aizuri.celadon, Aizuri.azurite, Aizuri.indigo][index])
                    .frame(width: CGFloat(24 >> index), height: 4)
            }
        }.accessibilityHidden(true).allowsHitTesting(false)
    }
}

/// Shared chrome for task-oriented sheets. Keep the system window, focus
/// ring, keyboard traversal and destructive alerts in AppKit's control.
struct SheetHeading: View {
    let title: String
    let symbol: String
    let tone: Color
    let detail: String?
    @Environment(\.accessibilityReduceMotion) private var reduced

    init(_ title: String, _ symbol: String, tone: Color = Aizuri.accent, detail: String? = nil) {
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
                .background(Aizuri.selected, in: .rect(cornerRadius: Aizuri.smallRadius))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: title)
                    .font(.system(size: 19, weight: .semibold)).foregroundStyle(Aizuri.ink)
                    .accessibilityAddTraits(.isHeader)
                if let detail, !detail.isEmpty {
                    Text(verbatim: detail).font(.callout).foregroundStyle(Aizuri.secondary)
                }
            }.fixedSize(horizontal: false, vertical: true)
        }
        .animation(reduced ? nil : .smooth(duration: 0.2), value: symbol)
    }
}

private struct SheetTint: ViewModifier {
    let tone: Color
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @Environment(\.colorSchemeContrast) private var contrast
    func body(content: Content) -> some View {
        content
            .foregroundStyle(Aizuri.ink)
            .backgroundStyle(Aizuri.field)
            .tint(tone)
            .background {
                Aizuri.paper
                    .overlay(alignment: .top) {
                        if !opaque && contrast != .increased {
                            Rectangle().fill(tone.opacity(0.08)).frame(height: 2)
                        }
                    }
                    .ignoresSafeArea().allowsHitTesting(false).accessibilityHidden(true)
            }
    }
}

private struct SheetInset: ViewModifier {
    let inset: CGFloat
    func body(content: Content) -> some View {
        content.frame(maxWidth: .infinity, alignment: .leading)
            .padding(inset)
            .printSurface(Aizuri.field)
    }
}

extension View {
    func sheetTint(_ color: Color = Aizuri.accent) -> some View { modifier(SheetTint(tone: color)) }

    func sheetInset(_ inset: CGFloat = 14) -> some View { modifier(SheetInset(inset: inset)) }

    func sheetControls() -> some View {
        self.controlSize(.large).buttonStyle(QuietPill(compact: true))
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
                .foregroundStyle(warning ? Aizuri.warning : Aizuri.secondary).accessibilityHidden(true)
        }
        .font(.callout)
        .foregroundStyle(warning ? Aizuri.ink : Aizuri.secondary)
        .labelStyle(.titleAndIcon)
    }
}

/// Keep the system editor, cursor, keyboard navigation and selection behavior.
private struct InsetField: ViewModifier {
    @Environment(\.isFocused) private var focused
    @Environment(\.isEnabled) private var enabled

    func body(content: Content) -> some View {
        content
            .textFieldStyle(.plain)
            .padding(.horizontal, 7).padding(.vertical, 4)
            .printSurface(Aizuri.well, radius: Aizuri.smallRadius, focused: focused)
            .opacity(enabled ? 1 : 0.68)
    }
}

extension View {
    func insetField() -> some View { modifier(InsetField()) }
}

struct QuietPill: ButtonStyle {
    var compact = false
    func makeBody(configuration: Configuration) -> some View {
        Content(label: configuration.label, pressed: configuration.isPressed, compact: compact)
    }
    private struct Content: View {
        let label: ButtonStyleConfiguration.Label
        let pressed: Bool
        let compact: Bool
        @Environment(\.isEnabled) private var enabled
        @State private var hovering = false
        @Environment(\.accessibilityReduceMotion) private var reduce
        var body: some View {
            label.padding(.horizontal, compact ? 11 : 15)
                .frame(height: compact ? 30 : 34)
                .foregroundStyle(hovering ? Aizuri.ink : Aizuri.secondary)
                .printSurface(pressed ? Aizuri.selected : hovering ? Aizuri.well : Aizuri.field,
                              radius: Aizuri.smallRadius, edge: hovering ? Aizuri.outline : Aizuri.rule)
                .contentShape(Rectangle())
                .opacity(enabled ? 1 : 0.55)
                .scaleEffect(pressed && !reduce ? 0.982 : 1)
                .onHover { hovering = $0 }
                .animation(reduce ? nil : .smooth(duration: 0.15), value: hovering)
                .animation(reduce ? nil : .smooth(duration: 0.12), value: pressed)
        }
    }
}

struct SheetPrimary: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduced
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: 13, weight: .semibold))
            .padding(.horizontal, 15).frame(height: 31)
            .foregroundStyle(Aizuri.onAction)
            .background(Aizuri.action, in: .rect(cornerRadius: Aizuri.smallRadius))
            .contentShape(Rectangle())
            .opacity(enabled ? (configuration.isPressed ? 0.8 : 1) : 0.48)
            .scaleEffect(configuration.isPressed && !reduced ? 0.98 : 1)
            .animation(reduced ? nil : .easeOut(duration: 0.12), value: configuration.isPressed)
    }
}
