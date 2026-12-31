import SwiftUI

private func ink(_ rgb: Int) -> Color {
    Color(red: Double(rgb >> 16) / 255, green: Double((rgb >> 8) & 255) / 255, blue: Double(rgb & 255) / 255)
}

extension MemoryCategory {
    var artwork: MemoryArtwork {
        switch self {
        case .people: .people
        case .projects: .projects
        case .tasks: .tasks
        case .knowledge: .knowledge
        }
    }

    @MainActor
    func artworkLabel(_ title: String) -> some View {
        Label { Text(title) } icon: { artwork.frame(width: 18, height: 18) }
    }

    var illustrationTint: Color {
        switch self {
        case .people: return ink(0x8B72DA)
        case .projects: return ink(0x439CE1)
        case .tasks: return ink(0xEE9638)
        case .knowledge: return ink(0xCC668B)
        }
    }
}

struct MemoryIllustration: View {
    let category: MemoryCategory?
    @Environment(\.accessibilityReduceMotion) private var reduce

    var body: some View {
        let tone = category?.illustrationTint ?? ink(0xAD91DE)
        ZStack {
            Circle().fill(
                RadialGradient(
                    colors: [tone.opacity(0.16), tone.opacity(0.08), .clear], center: .center, startRadius: 4,
                    endRadius: 127)
            )
            .frame(width: 260, height: 260).scaleEffect(x: 1, y: 0.60)
            Ellipse().stroke(tone.opacity(0.23), style: StrokeStyle(lineWidth: 0.9, dash: [2, 4]))
                .frame(width: category == nil ? 214 : 186, height: 92)
                .rotationEffect(.degrees(category == nil ? 0 : -15))
            Circle().fill(
                RadialGradient(colors: [tone.opacity(0.28), .clear], center: .center, startRadius: 0, endRadius: 59)
            )
            .frame(width: 120, height: 120).scaleEffect(x: 1, y: 0.15).offset(y: 62)
            if let category {
                object(category.artwork, 130, 0, -4, -6)
                accents(tone)
            } else {
                object(.people, 51, -41, -51, -5)
                object(.knowledge, 49, 43, -50, 8)
                object(.tasks, 56, 104, 4, 10)
                object(.projects, 64, -106, 7, -13)
                object(.overview, 121, 0, 14, 0)
                accents(tone)
            }
        }
        .frame(width: 295, height: 162)
        .compositingGroup()
        .allowsHitTesting(false).accessibilityHidden(true)
        .animation(reduce ? nil : .spring(duration: 0.36, bounce: 0.14), value: category)
    }

    private func object(_ type: MemoryArtwork, _ side: CGFloat, _ x: CGFloat, _ y: CGFloat, _ degrees: Double)
        -> some View
    {
        type.frame(width: side, height: side)
            .rotationEffect(.degrees(degrees)).offset(x: x, y: y)
            .transition(reduce ? .identity : .opacity.combined(with: .scale(scale: 0.86)))
            .id(type)
    }

    private func accents(_ tone: Color) -> some View {
        ZStack {
            Circle().fill(tone.opacity(0.68)).frame(width: 5, height: 5).offset(x: -99, y: -29)
            Circle().fill(tone.opacity(0.47)).frame(width: 4, height: 4).offset(x: 68, y: 48)
            Circle().fill(tone.opacity(0.62)).frame(width: 5, height: 5).offset(x: 103, y: -41)
            Circle().fill(tone.opacity(0.57)).frame(width: 4, height: 4).offset(x: -73, y: 41)
        }
    }
}
