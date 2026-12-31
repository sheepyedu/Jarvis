import SwiftUI

/// Keep the sidebar and inset page identical across the desktop and preferences.
enum DeskPalette {
    static func shell(_ scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 0.063, green: 0.067, blue: 0.075)
            : Color(white: 0.928)
    }

    static func content(_ scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 0.082, green: 0.086, blue: 0.094)
            : Color(white: 0.972)
    }

    // Opaque equivalents of the settings card over .content. Using a solid
    // surface keeps nested groups and parked NSHostingViews at the same level.
    static let card = pair(0xFDFDFD, 0x202123)
    static let cardBorder = Color.primary.opacity(0.09)
    static let inset = pair(0xFFFFFF, 0x151618)
    static let subtle = pair(0xF7F7F9, 0x2A2B2D)
    static let hover = pair(0xF2F3F6, 0x303133)

    static func pair(_ light: Int, _ dark: Int) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let value = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: CGFloat(value >> 16) / 255, green: CGFloat(value >> 8 & 255) / 255,
                           blue: CGFloat(value & 255) / 255, alpha: 1)
        })
    }
}

private struct DeskCard<Fill: ShapeStyle, Border: ShapeStyle>: ViewModifier {
    let radius: CGFloat
    let lightFill: Fill
    let lightBorder: Border
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        content
            .background {
                if scheme == .dark { shape.fill(DeskPalette.card) }
                else { shape.fill(lightFill) }
            }
            .overlay {
                Group {
                    if contrast == .increased { shape.strokeBorder(.primary.opacity(0.35)) }
                    else if scheme == .dark { shape.strokeBorder(DeskPalette.cardBorder) }
                    else { shape.strokeBorder(lightBorder) }
                }
                .allowsHitTesting(false)
            }
    }
}

extension View {
    func deskCard(_ radius: CGFloat, lightFill: some ShapeStyle = DeskPalette.card,
                  lightBorder: some ShapeStyle = DeskPalette.cardBorder) -> some View {
        modifier(DeskCard(radius: radius, lightFill: lightFill, lightBorder: lightBorder))
    }
}
