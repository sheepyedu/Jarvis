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

/// A few tapered, crossing strands. Unlike the full window light ring, these are
/// designed for the narrow strips above a chart or behind a button title.
struct BriefingThreads: View {
    var compact = false
    var active = false
    @Environment(\.accessibilityReduceMotion) private var reduce
    @Environment(\.controlActiveState) private var window
    @Environment(\.colorScheme) private var scheme
    private let colors = [
        Color(red: 0.20, green: 0.92, blue: 1),
        Color(red: 0.26, green: 0.48, blue: 1),
        Color(red: 0.63, green: 0.4, blue: 1),
        Color(red: 0.94, green: 0.52, blue: 1),
    ]

    var body: some View {
        TimelineView(
            .animation(
                minimumInterval: active ? 1.0 / 60 : 1.0 / 30,
                paused: reduce || window == .inactive || !compact)
        ) { frame in
            let seconds = frame.date.timeIntervalSinceReferenceDate
            let t = reduce || !compact ? 1.65 : seconds * 1.63
            Canvas { ctx, size in
                let w = size.width
                let h = size.height
                let shades = Gradient(colors: colors)
                let gradient = GraphicsContext.Shading.linearGradient(
                    shades, startPoint: .zero, endPoint: .init(x: w, y: h * 0.4))
                let luminous = compact || scheme == .dark
                let n = compact ? 10 : 21
                var points = [CGPoint](repeating: .zero, count: BriefingWave.count)
                for i in 0...n {
                    let v = Double(i) / Double(n)
                    let phase = v * .pi
                    var line = Path()
                    BriefingWave.fill(&points, at: t, strand: v, compact: compact, size: size)
                    line.addLines(points)
                    let shine = 0.5 + 0.5 * sin(phase * 3.8 + t)
                    if i % 3 == 0 {
                        ctx.opacity = luminous ? 0.11 : 0.075
                        ctx.stroke(line, with: gradient, lineWidth: 5.6)
                    }
                    ctx.opacity = luminous ? 0.4 + 0.48 * shine : 0.22 + 0.43 * shine
                    ctx.stroke(line, with: gradient, lineWidth: i % 3 == 0 ? 1.17 : 0.65)
                    if luminous && (i == 2 || i == n - 1) {
                        ctx.opacity = 0.36 + 0.40 * shine
                        ctx.stroke(line, with: .color(.white), lineWidth: 0.58)
                    }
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
            HStack(spacing: 8) {
                Image(systemName: running ? "stop.fill" : "sparkles")
                    .font(.system(size: 15, weight: .medium))
                    .symbolEffect(.pulse, options: .repeating, isActive: running && !reduce)
                Text(label).font(.system(size: 14, weight: .semibold)).lineLimit(1)
            }.foregroundStyle(.white)
                .shadow(color: .black.opacity(0.45), radius: 2, y: 1)
                .padding(.horizontal, 36)
                .frame(minWidth: 218, minHeight: 46)
                .background {
                    ZStack {
                        LinearGradient(
                            colors: [
                                Color(red: 0.1, green: 0.30, blue: 0.58),
                                Color(red: 0.13, green: 0.12, blue: 0.27),
                                Color(red: 0.24, green: 0.13, blue: 0.45),
                            ], startPoint: .topLeading, endPoint: .bottomTrailing)
                        BriefingThreads(compact: true, active: hovered || running)
                            .mask(
                                LinearGradient(
                                    stops: [
                                        .init(color: .white, location: 0),
                                        .init(color: .white.opacity(0.16), location: 0.31),
                                        .init(color: .white.opacity(0.12), location: 0.6),
                                        .init(color: .white, location: 1),
                                    ], startPoint: .leading, endPoint: .trailing))
                    }.clipShape(Capsule())
                        .overlay(
                            Capsule().strokeBorder(
                                LinearGradient(
                                    colors: [.cyan, .white.opacity(0.38), .indigo, .purple, .pink.opacity(0.7)],
                                    startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 1.2))
                }
                .contentShape(Capsule())
                .shadow(color: .indigo.opacity(hovered ? 0.32 : 0.2), radius: hovered ? 13 : 8, y: 3)
                .shadow(color: .cyan.opacity(hovered ? 0.16 : 0.08), radius: 9, x: -4, y: 0)
                .scaleEffect(hovered && !reduce ? 1.024 : 1)
                .opacity(enabled ? 1 : 0.66)
        }
        .buttonStyle(.plain).onHover { hovered = $0 && enabled }
        .animation(reduce ? nil : .smooth(duration: 0.21), value: hovered)
    }
}

struct BriefingSurface: ViewModifier {
    var accent = false
    @Environment(\.colorScheme) private var scheme
    func body(content: Content) -> some View {
        let dark = scheme == .dark
        let border = RoundedRectangle(cornerRadius: 22, style: .continuous)
        content
            .background {
                border.fill(dark ? Color(white: 0.187) : Color.white)
                    .overlay {
                        if accent {
                            LinearGradient(
                                colors: [
                                    .cyan.opacity(dark ? 0.07 : 0.035), .indigo.opacity(dark ? 0.06 : 0.038),
                                    .purple.opacity(dark ? 0.13 : 0.055),
                                ], startPoint: .leading, endPoint: .trailing
                            ).clipShape(border)
                        }
                    }
            }
            .overlay(border.strokeBorder(.primary.opacity(dark ? 0.064 : 0.084)).allowsHitTesting(false))
            .shadow(color: .black.opacity(dark ? 0.06 : 0.025), radius: 8, y: 3)
    }
}

struct BriefingGlyph: View {
    let symbol: String
    let color: Color
    var body: some View {
        Image(systemName: symbol).font(.system(size: 14, weight: .medium))
            .foregroundStyle(color).frame(width: 30, height: 30)
            .background(color.opacity(0.115), in: .rect(cornerRadius: 10))
            .accessibilityHidden(true)
    }
}

/// Compact custom illustration used when a list has no matching rows.
struct BriefingListArt: View {
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        ZStack {
            Ellipse().fill(.indigo.opacity(0.14)).blur(radius: 14).frame(width: 85, height: 30).offset(y: 22)
            RoundedRectangle(cornerRadius: 14).fill(
                LinearGradient(
                    colors: [.indigo.opacity(0.23), .cyan.opacity(0.18)],
                    startPoint: .topTrailing, endPoint: .bottomLeading)
            )
            .frame(width: 70, height: 69).rotationEffect(.degrees(-11)).offset(x: -6, y: -2)
            VStack(spacing: 7) {
                ForEach(0..<3, id: \.self) { i in
                    HStack(spacing: 6) {
                        Image(systemName: i == 0 ? "checkmark.circle.fill" : "circle")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(i == 0 ? .indigo : Color.secondary.opacity(0.7))
                        Capsule().fill(.secondary.opacity(0.28)).frame(width: i == 1 ? 30 : 24, height: 3)
                        Spacer(minLength: 0)
                    }
                }
            }.padding(12).frame(width: 69, height: 68)
                .background(
                    LinearGradient(
                        colors: scheme == .dark
                            ? [Color(white: 0.42), Color(white: 0.24)] : [.white, Color(white: 0.965)],
                        startPoint: .topLeading, endPoint: .bottomTrailing), in: .rect(cornerRadius: 14)
                )
                .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(.white.opacity(0.45)))
                .rotationEffect(.degrees(6)).shadow(color: .indigo.opacity(0.14), radius: 9, y: 4)
                .offset(x: 6, y: 3)
            Image(systemName: "sparkles").foregroundStyle(.white)
                .frame(width: 29, height: 29)
                .background(
                    LinearGradient(
                        colors: [.cyan, .indigo, .purple], startPoint: .topLeading, endPoint: .bottomTrailing),
                    in: Circle()
                )
                .shadow(color: .indigo.opacity(0.2), radius: 6, y: 3)
                .offset(x: 36, y: 26)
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

    // Daylight and dusk keep the valley in the same position. At night the moon
    // lights the same ridges, so a change of hour never shifts the header layout.
    private var colors: (air: [Color], halo: Color, disk: Color, peaks: [Color]) {
        func rgb(_ value: Int) -> Color {
            Color(
                red: Double(value >> 16) / 255, green: Double((value >> 8) & 255) / 255,
                blue: Double(value & 255) / 255)
        }
        switch sky {
        case .dawn:
            return (
                (dark ? [0x464f96, 0xd98ca8, 0xffce87] : [0x94c7ee, 0xffc7ba, 0xffe2a8]).map(rgb),
                rgb(0xffc266), rgb(0xffefbd), [0xb579a1, 0x785f98, 0x333b68].map(rgb)
            )
        case .day:
            return (
                (dark ? [0x2263a2, 0x59accf, 0xc8e9dd] : [0x59adf9, 0x96dafa, 0xe9fbf4]).map(rgb),
                rgb(0xffee97), rgb(0xffe18b), [0x5eacc2, 0x367da0, 0x214778].map(rgb)
            )
        case .dusk:
            return (
                (dark ? [0x1f1c45, 0x504089, 0xed799f] : [0x9fafff, 0xe1b8fc, 0xffb484]).map(rgb),
                rgb(0xff9f43), rgb(0xffce9a), [0xa657bc, 0x6353a5, 0x292956].map(rgb)
            )
        case .night:
            return (
                (dark ? [0x111237, 0x252f74, 0x688ee4] : [0x343474, 0x5053a6, 0x96c6fc]).map(rgb),
                rgb(0x99d9ff), rgb(0xb2e9ff), [0x5868b0, 0x303b81, 0x141942].map(rgb)
            )
        }
    }

    var body: some View {
        Canvas { ctx, size in
            let w = size.width
            let h = size.height
            guard w > 0, h > 0 else { return }
            let c = colors
            let rect = Path(CGRect(origin: .zero, size: size))
            ctx.fill(
                rect,
                with: .linearGradient(
                    Gradient(colors: c.air), startPoint: .zero, endPoint: .init(x: 0, y: h * 0.82)))

            let night = sky == .night
            let high = night || sky == .day
            let x = sky == .dawn ? 0.42 : sky == .dusk ? 0.57 : 0.5
            let center = CGPoint(x: w * x, y: h * (high ? 0.32 : 0.54))
            let radius = min(w * 0.145, h * (sky == .day ? 0.173 : 0.213))
            let glow = Gradient(colors: [c.halo.opacity(night ? 0.53 : 0.89), c.halo.opacity(0.24), .clear])
            ctx.fill(
                rect,
                with: .radialGradient(glow, center: center, startRadius: 0, endRadius: h * (night ? 0.74 : 1.08)))

            if night || sky == .dusk {
                let stars = night ? 38 : 14
                for i in 0..<min(stars, Int(w * 0.16)) {
                    let sx = (i * 59 + 29) % 113
                    let sy = (i * i * 19 + i * 7 + 9) % 41 + 5
                    let p = CGPoint(x: Double(sx) / 113 * w, y: Double(sy) * h / 100)
                    guard hypot(p.x - center.x, p.y - center.y) > radius + 4 else { continue }
                    let r = i % 4 == 0 ? 0.99 : 0.57
                    ctx.fill(
                        Path(ellipseIn: CGRect(x: p.x - r, y: p.y - r, width: 2 * r, height: 2 * r)),
                        with: .color(.white.opacity(night ? 0.88 : 0.63)))
                    if night && i % 8 == 0 {
                        var sparkle = Path()
                        sparkle.move(to: CGPoint(x: p.x - 2.2, y: p.y))
                        sparkle.addLine(to: CGPoint(x: p.x + 2.2, y: p.y))
                        sparkle.move(to: CGPoint(x: p.x, y: p.y - 2.7))
                        sparkle.addLine(to: CGPoint(x: p.x, y: p.y + 2.7))
                        ctx.stroke(sparkle, with: .color(c.disk.opacity(0.85)), lineWidth: 0.6)
                    }
                }
            }
            let disk = CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
            let diskPath = Path(ellipseIn: disk)
            let body =
                night
                ? diskPath.subtracting(Path(ellipseIn: disk.offsetBy(dx: 0.55 * radius, dy: -0.42 * radius)))
                : diskPath
            ctx.fill(
                body,
                with: .linearGradient(
                    Gradient(colors: [.white, c.disk]), startPoint: CGPoint(x: center.x, y: disk.minY),
                    endPoint: CGPoint(x: center.x, y: disk.maxY)))

            // Low filaments of sunlit mist at dawn, two banks of cumulus by day.
            if sky == .day || sky == .dawn {
                let puff = sky == .day ? 1.0 : 0.28
                for (x, y, scale) in [(0.22, 0.34, 1.0), (0.77, 0.22, 0.77)] {
                    let extent = min(w * 0.27, h * 1.16) * scale
                    let top = extent * 0.14 * puff
                    var cloud = Path()
                    cloud.move(to: .zero)
                    cloud.addCurve(
                        to: CGPoint(x: extent, y: 0), control1: CGPoint(x: extent * 0.26, y: -top * 0.47),
                        control2: CGPoint(x: extent * 0.76, y: -top * 0.15))
                    cloud.addCurve(
                        to: CGPoint(x: extent * 0.61, y: -top * 0.71),
                        control1: CGPoint(x: extent * 0.86, y: -top * 0.6),
                        control2: CGPoint(x: extent * 0.77, y: -top * 0.95))
                    cloud.addCurve(
                        to: CGPoint(x: extent * 0.31, y: -top * 0.54),
                        control1: CGPoint(x: extent * 0.53, y: -top * 1.55),
                        control2: CGPoint(x: extent * 0.36, y: -top * 1.15))
                    cloud.addQuadCurve(to: .zero, control: CGPoint(x: extent * 0.14, y: -top * 0.72))
                    var cloudContext = ctx
                    cloudContext.translateBy(x: w * x - extent / 2, y: h * y)
                    cloudContext.fill(
                        cloud,
                        with: .linearGradient(
                            Gradient(colors: [.white.opacity(0.92), .white.opacity(0.22)]),
                            startPoint: CGPoint(x: 0, y: -top), endPoint: .zero))
                }
            }
            func ridge(_ heights: [Double], _ top: Color, _ bottom: Color) {
                var path = Path()
                path.move(to: CGPoint(x: 0, y: h))
                for (index, height) in heights.enumerated() {
                    let x = w * Double(index) / Double(heights.count - 1)
                    path.addLine(to: CGPoint(x: x, y: h * height))
                }
                path.addLine(to: CGPoint(x: w, y: h))
                path.closeSubpath()
                ctx.fill(
                    path,
                    with: .linearGradient(
                        Gradient(colors: [top, bottom]), startPoint: CGPoint(x: w * 0.2, y: h * 0.37),
                        endPoint: CGPoint(x: w * 0.7, y: h)))
            }
            ridge(
                [
                    0.8, 0.48, 0.63, 0.54, 0.44, 0.56, 0.48, 0.62, 0.78, 0.69, 0.73, 0.6, 0.57, 0.43, 0.53, 0.4, 0.53,
                    0.49, 0.52,
                ], c.peaks[0].opacity(0.6), c.peaks[0].opacity(0.34))
            ridge(
                [
                    0.35, 0.46, 0.34, 0.49, 0.58, 0.53, 0.61, 0.68, 0.74, 0.72, 0.81, 0.74, 0.66, 0.67, 0.53, 0.49,
                    0.56, 0.57, 0.44,
                ], c.peaks[1].opacity(dark ? 0.82 : 0.73), c.peaks[1].opacity(0.53))
            ridge(
                [
                    0.65, 0.52, 0.62, 0.56, 0.71, 0.78, 0.79, 0.83, 0.91, 0.88, 0.79, 0.8, 0.72, 0.66, 0.65, 0.57,
                    0.61,
                ], c.peaks[2].opacity(dark ? 0.93 : 0.8), c.peaks[2].opacity(dark ? 0.9 : 0.65))
        }.mask(
            LinearGradient(
                stops: [
                    .init(color: .clear, location: 0), .init(color: .white, location: 0.34),
                    .init(color: .white, location: 0.68), .init(color: .clear, location: 1),
                ], startPoint: .leading, endPoint: .trailing)
        )
    }
}

/// A small translucent inbox, kept separate from the progress treatment above.
struct BriefingInboxArt: View {
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 15).fill(
                LinearGradient(colors: [.cyan, .indigo], startPoint: .topLeading, endPoint: .bottomTrailing)
            )
            .frame(width: 55, height: 47).rotationEffect(.degrees(-13)).offset(x: -7, y: -7)
            RoundedRectangle(cornerRadius: 14).fill(
                LinearGradient(colors: [.indigo, .purple], startPoint: .topLeading, endPoint: .bottomTrailing)
            )
            .frame(width: 55, height: 46).rotationEffect(.degrees(11)).offset(x: 8, y: -5)
            RoundedRectangle(cornerRadius: 15).fill(.regularMaterial)
                .overlay(RoundedRectangle(cornerRadius: 15).strokeBorder(.white.opacity(0.53)))
                .overlay(
                    Image(systemName: "sparkles").font(.system(size: 21, weight: .medium)).foregroundStyle(
                        scheme == .dark ? .white : .indigo)
                )
                .frame(width: 83, height: 46).offset(y: 11)
        }.frame(width: 100, height: 80)
            .shadow(color: .indigo.opacity(0.14), radius: 12, y: 6).accessibilityHidden(true)
    }
}
