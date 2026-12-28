import SwiftUI
import simd

/// Split each wave into a fixed spatial basis and a time-varying phase.
/// Keep the full 87 vertices per strand with no per-vertex trigonometry.
enum BriefingWave {
    private static func sine(_ a: Double) -> SIMD2<Double> { SIMD2(cos(a), sin(a)) }
    private static func cosine(_ a: Double) -> SIMD2<Double> { SIMD2(-sin(a), cos(a)) }

    private struct Sample {
        let x: Double
        let tilt, crest, ripple, band: SIMD2<Double>
        init(_ x: Double) {
            func basis(_ angle: Double) -> SIMD2<Double> { SIMD2(sin(angle), cos(angle)) }
            self.x = x
            tilt = basis(5.7 * x)
            crest = basis(6.1 * x)
            ripple = basis(14.6 * x)
            band = basis(9.9 * x)
        }
    }
    private static let samples = (0...86).map { Sample(Double($0) / 86) }
    static var count: Int { samples.count }

    static func fill(_ points: inout [CGPoint], at t: Double, strand v: Double, compact: Bool, size: CGSize) {
        let phase = v * .pi
        let tilt = cosine(phase + t) * 0.08
        let crest = sine(0.35 * phase - 0.33 * t) * (compact ? 0.2 : -0.18)
        let ripple = cosine(t - 1.15 * phase) * (compact ? 0.085 : 0.0408)
        let band = sine(t) * (0.2 * (v - 0.5))
        let baseline = (compact ? 0.66 : 0.5) + (v - 0.5) * 0.33
        for (i, p) in samples.enumerated() {
            let a = simd_dot(p.tilt, tilt) + simd_dot(p.crest, crest)
            let b = simd_dot(p.ripple, ripple) + simd_dot(p.band, band)
            points[i] = CGPoint(x: p.x * size.width, y: (baseline + a + b) * size.height)
        }
    }
}

/// Short parallel waterlines on the leading edge of a report action.
struct BriefingThreads: View {
    var compact = false
    var active = false
    @Environment(\.accessibilityReduceMotion) private var reduce
    @Environment(\.controlActiveState) private var window

    var body: some View {
        let moving = compact && active && !reduce && window != .inactive
        TimelineView(.animation(minimumInterval: 1 / 30, paused: !moving)) { frame in
            let time = moving ? frame.date.timeIntervalSinceReferenceDate * 1.3 : 1.65
            Canvas { ctx, size in
                var points = [CGPoint](repeating: .zero, count: BriefingWave.count)
                for i in 0..<5 {
                    let strand = Double(i) * 0.25
                    BriefingWave.fill(&points, at: time, strand: strand, compact: compact, size: size)
                    var line = Path()
                    line.addLines(points)
                    ctx.stroke(line, with: .color(Aizuri.pale.opacity(0.24 + 0.36 * strand)), lineWidth: 0.85)
                }
            }
        }.allowsHitTesting(false).accessibilityHidden(true)
    }
}

struct BriefingAction: View {
    var label: String
    var running: Bool
    var action: () -> Void
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduce
    @State private var hovered = false
    var body: some View {
        Button(action: action) {
            HStack(spacing: 9) {
                Image(systemName: running ? "stop.fill" : "text.book.closed")
                    .font(.system(size: 15, weight: .medium))
                    .symbolEffect(.pulse, options: .repeating, isActive: running && !reduce)
                Text(label).font(.system(size: 14, weight: .semibold)).lineLimit(1)
            }
            .foregroundStyle(Aizuri.daylight)
            .padding(.horizontal, 32).frame(minWidth: 218, minHeight: 44)
            .background {
                ZStack {
                    Aizuri.indigo
                    BriefingThreads(compact: true, active: hovered || running)
                        .mask(LinearGradient(stops: [
                            .init(color: Aizuri.pale, location: 0),
                            .init(color: .clear, location: 0.23),
                            .init(color: .clear, location: 0.77),
                            .init(color: Aizuri.pale, location: 1),
                        ], startPoint: .leading, endPoint: .trailing))
                }
                .clipShape(.rect(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Aizuri.celadon.opacity(hovered ? 1 : 0.50)))
            }
            .contentShape(Rectangle())
            .scaleEffect(hovered && !reduce ? 1.012 : 1)
            .opacity(enabled ? 1 : 0.65)
        }
        .buttonStyle(.plain).onHover { hovered = $0 && enabled }
        .animation(reduce ? nil : .smooth(duration: 0.18), value: hovered)
    }
}

struct BriefingSurface: ViewModifier {
    var accent = false
    func body(content: Content) -> some View {
        content.printSurface(accent ? Aizuri.well : Aizuri.field)
    }
}

struct BriefingGlyph: View {
    let symbol: String
    let color: Color
    var body: some View {
        Image(systemName: symbol).font(.system(size: 14, weight: .medium))
            .foregroundStyle(color).frame(width: 30, height: 30)
            .background(Aizuri.selected, in: .rect(cornerRadius: 6))
            .accessibilityHidden(true)
    }
}

/// A folded sheet with three cut registration boxes. The open squares repeat
/// the completion control in the actual list.
struct BriefingListArt: View {
    var body: some View {
        Canvas { ctx, _ in
            let back = CGRect(x: 34, y: 8, width: 62, height: 72)
            ctx.fill(Path(roundedRect: back, cornerRadius: 6), with: .color(Aizuri.celadon))
            var page = Path()
            page.addLines([.init(x: 18, y: 20), .init(x: 66, y: 20), .init(x: 84, y: 38),
                           .init(x: 84, y: 92), .init(x: 18, y: 92)])
            page.closeSubpath()
            ctx.fill(page, with: .color(Aizuri.indigo))
            ctx.stroke(page, with: .color(Aizuri.washi), lineWidth: 2)
            var corner = Path()
            corner.addLines([.init(x: 66, y: 20), .init(x: 66, y: 38), .init(x: 84, y: 38)])
            ctx.fill(corner, with: .color(Aizuri.pale))
            for i in 0..<3 {
                let y = CGFloat(37 + i * 17)
                let cell = Path(CGRect(x: 28, y: y, width: 8, height: 8))
                ctx.stroke(cell, with: .color(Aizuri.washi), lineWidth: 1.8)
                if i == 0 {
                    var tick = Path()
                    tick.addLines([.init(x: 29, y: y+3), .init(x: 32, y: y+6), .init(x: 40, y: y-4)])
                    ctx.stroke(tick, with: .color(Aizuri.celadon), lineWidth: 2.6)
                }
                ctx.fill(Path(CGRect(x: 45, y: y+2, width: [13, 27, 21][i], height: 3)),
                         with: .color(i == 0 ? Aizuri.washi : Aizuri.celadon))
            }
        }.frame(width: 116, height: 101).accessibilityHidden(true)
    }
}

/// The sky follows the viewer’s local clock, independently of the selected report date.
enum ReviewSky: CaseIterable {
    case dawn, day, dusk, night

    init(at date: Date, timeZone: TimeZone) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        switch calendar.component(.hour, from: date) {
        case 5..<8: self = .dawn
        case 8..<17: self = .day
        case 17..<19: self = .dusk
        default: self = .night
        }
    }
}

struct BriefingDusk: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.timeZone) private var zone
    @Environment(\.accessibilityReduceMotion) private var reduce

    var body: some View {
        TimelineView(.everyMinute) { tick in
            let phase = ReviewSky(at: tick.date, timeZone: zone)
            // Minute ticks stay inside this view. The art redraws at the four boundaries.
            ReviewLandscape(sky: phase, dark: scheme == .dark).equatable()
                .id(phase).transition(.opacity)
                .animation(reduce ? nil : .easeInOut(duration: 0.85), value: phase)
        }
        .accessibilityHidden(true).allowsHitTesting(false)
    }
}

struct ReviewLandscape: View, Equatable {
    let sky: ReviewSky
    let dark: Bool

    /// As the local day advances, keep the same headland. The sun travels
    /// across negative space. At night the print reverses to a paper moon.
    var body: some View {
        Canvas { ctx, size in
            let w = size.width, h = size.height
            guard w > 24, h > 0 else { return }
            let night = sky == .night
            let paper = dark ? Aizuri.night : Aizuri.daylight
            let distant = dark ? Aizuri.indigo : Aizuri.pale
            let close = dark ? Aizuri.pale : Aizuri.indigo
            let skyInk = night ? Aizuri.indigo : dark ? Aizuri.azurite : Aizuri.celadon
            let air = Path(CGRect(origin: .zero, size: size))
            ctx.fill(air, with: .linearGradient(Gradient(colors: [skyInk.opacity(night ? 0.95 : 0.48), paper]),
                                              startPoint: .zero, endPoint: .init(x: 0, y: h * 0.78)))
            let x: CGFloat = sky == .dawn ? 0.34 : sky == .day ? 0.51 : 0.66
            let y: CGFloat = night || sky == .day ? 0.29 : 0.48
            let r = min(h * 0.135, w * 0.11)
            let disk = CGRect(x: w*x-r, y: h*y-r, width: 2*r, height: 2*r)
            let sun = Path(ellipseIn: disk)
            if night {
                let moon = sun.subtracting(Path(ellipseIn: disk.offsetBy(dx: 0.49*r, dy: -0.31*r)))
                ctx.fill(moon, with: .color(Aizuri.washi))
                for i in 0..<min(20, Int(w / 10)) {
                    let sx = w * CGFloat((59*i+11) % 101) / 101
                    let sy = h * CGFloat((i*i*13+7) % 40) / 100
                    guard hypot(sx - disk.midX, sy - disk.midY) > r + 4 else { continue }
                    ctx.fill(Path(CGRect(x: sx, y: sy, width: 1.4, height: 1.4)), with: .color(Aizuri.washi))
                }
            } else {
                ctx.fill(sun, with: .color(Aizuri.seal))
            }

            func ridge(_ values: [(CGFloat, CGFloat)], _ color: Color) {
                var path = Path()
                path.move(to: CGPoint(x: 0, y: h))
                for (x, y) in values { path.addLine(to: .init(x: x*w, y: y*h)) }
                path.addLine(to: .init(x: w, y: h))
                path.closeSubpath()
                ctx.fill(path, with: .color(color))
                ctx.stroke(path, with: .color(paper.opacity(0.76)), lineWidth: 0.85)
            }
            ridge([(0,0.62), (0.12,0.59), (0.22,0.47), (0.28,0.34), (0.31,0.35), (0.38,0.48),
                   (0.49,0.55), (0.58,0.59), (0.75,0.56), (0.87,0.46), (1,0.55)], distant)
            ridge([(0,0.46), (0.11,0.47), (0.16,0.53), (0.25,0.64), (0.45,0.71), (0.54,0.69),
                   (0.68,0.65), (0.78,0.53), (0.82,0.51), (0.87,0.55), (1,0.46)], Aizuri.azurite)
            ctx.fill(Path(CGRect(x: 0, y: h*0.71, width: w, height: h*0.29)),
                     with: .color(dark ? Aizuri.indigo : Aizuri.celadon))
            for i in 0..<6 {
                let offset = CGFloat((i*17) % 29) * 0.01
                let y = h * (0.72 + CGFloat(i)*0.045)
                let length = w * (i.isMultiple(of: 2) ? 0.26 : 0.16)
                ctx.fill(Path(CGRect(x: w*(0.24+offset), y: y, width: length, height: 0.9)),
                         with: .color(Aizuri.washi.opacity(0.85)))
            }
            ridge([(0,0.62), (0.10,0.71), (0.18,0.74), (0.27,0.84), (0.38,0.88), (0.47,1),
                   (0.59,1), (0.77,0.81), (0.83,0.78), (0.95,0.62), (1,0.60)], close)
        }
        .mask(LinearGradient(stops: [
            .init(color: .clear, location: 0), .init(color: Aizuri.pale, location: 0.19),
            .init(color: Aizuri.pale, location: 0.81), .init(color: .clear, location: 1),
        ], startPoint: .leading, endPoint: .trailing))
    }
}

struct BriefingInboxArt: View {
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 5).fill(Aizuri.azurite).frame(width: 80, height: 47)
            RoundedRectangle(cornerRadius: 3).fill(Aizuri.pale).frame(width: 57, height: 41).offset(y: -13)
            AizuriRegister().offset(y: -19)
            RoundedRectangle(cornerRadius: 5).fill(Aizuri.indigo)
                .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(Aizuri.celadon, lineWidth: 1))
                .overlay(Rectangle().fill(Aizuri.washi).frame(width: 23, height: 3))
                .frame(width: 86, height: 34).offset(y: 14)
        }.frame(width: 100, height: 80).accessibilityHidden(true)
    }
}
