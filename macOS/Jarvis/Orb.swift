import SwiftUI

/// Mirrors the installed bundle's icon in every place that identifies the app.
struct WorkAppIcon: View {
    var body: some View {
        Image(nsImage: NSApp.applicationIconImage)
            .resizable().interpolation(.high).scaledToFit()
            .accessibilityHidden(true)
    }
}

/// A closed ribbon built from parallel, gently twisted contours.
struct Prism: View {
    private static func points(_ numbers:[CGFloat]) -> [CGPoint] {
        stride(from:0,to:numbers.count,by:2).map { CGPoint(x:numbers[$0],y:numbers[$0+1]) }
    }
    private static let outer = points([
        117,64, 131,70, 137,78,
        151,80, 189,85, 211,102,
        210,133, 209,159, 192,179,
        167,190, 143,201, 109,209,
        84,191, 69,180, 61,165,
        63,143, 65,126, 70,128,
        62,116, 48,95, 63,68,
        83,61, 95,56, 107,59
    ])
    private static let hook = points([
        137,85, 148,85, 155,92,
        155,103, 155,115, 155,126,
        155,136, 155,163, 137,179,
        113,179, 95,179, 80,168,
        77,154, 74,143, 79,134,
        89,132, 102,129, 105,144,
        113,144, 119,144, 119,137,
        119,103, 119,92, 126,85
    ])
    var moving = false
    var engaged = false
    var icon = false
    @Environment(\.accessibilityReduceMotion) private var reduce
    @Environment(\.colorScheme) private var scheme
    @Environment(\.controlActiveState) private var active

    var body: some View {
        TimelineView(
            .animation(minimumInterval: engaged ? 1 / 36 : 1 / 24, paused: !moving || reduce || active == .inactive)
        ) { frame in
            let t = moving && !reduce ? frame.date.timeIntervalSinceReferenceDate * (engaged ? 1.45 : 0.34) : 1.05
            Canvas(rendersAsynchronously: moving) { ctx, size in
                let radius = min(size.width, size.height) * 0.48
                let dark = scheme == .dark
                ctx.translateBy(x: size.width / 2, y: size.height / 2)
                ctx.scaleBy(x: radius, y: radius)
                let full = Path(ellipseIn: CGRect(x: -1, y: -1, width: 2, height: 2))
                let base: [Color] = [
                    Color(red: 0.13, green: 0.52, blue: 1), Color(red: 0.08, green: 0.88, blue: 0.99),
                    Color(red: 0.32, green: 0.57, blue: 1), Color(red: 0.26, green: 0.21, blue: 0.94),
                    Color(red: 0.62, green: 0.30, blue: 1), Color(red: 0.96, green: 0.58, blue: 0.95),
                    Color(red: 0.38, green: 0.39, blue: 1), Color(red: 0.13, green: 0.52, blue: 1),
                ]
                let stops =
                    icon
                    ? [
                        Color(red:0.98,green:0.93,blue:1),Color(red:0.67,green:0.76,blue:1),
                        Color(red:0.28,green:0.87,blue:1),Color(red:0.81,green:1,blue:1),
                        Color(red:0.60,green:0.74,blue:1),Color(red:0.78,green:0.90,blue:1),
                        Color.white, Color(red:0.81,green:0.69,blue:1),Color(red:0.98,green:0.93,blue:1),
                    ] : base
                let inner =
                    icon ? Color.white.opacity(0.03) : dark ? Color.indigo.opacity(0.23) : .white.opacity(0.94)
                ctx.fill(
                    full,
                    with: .radialGradient(
                        Gradient(colors: [inner, base[1].opacity(0.08), base[3].opacity(0.16), .clear]),
                        center: .zero, startRadius: 0.23, endRadius: 1))
                // Keep the outer ribbon intact. Carry the inner contours toward
                // a rounded, open hook. The negative space stays legible at Dock sizes.
                let lineCount = radius < 24 ? 24 : (moving ? 42 : 68)
                for k in 0...lineCount {
                    let v = Double(k) / Double(lineCount)
                    let phase = 2.0 * Double.pi * v
                    var path = Path()
                    // The two silhouettes use matching cubic segments, specified
                    // in the original 256 point icon's coordinates.
                    let outer = Self.outer, inner = Self.hook
                    let band = v * v * (3 - 2 * v)
                    func knot(_ i: Int) -> CGPoint {
                        let a = inner[i], b = outer[i]
                        let theta = Double(i) / Double(inner.count) * 2 * .pi
                        let drift = sin(theta * 3 + t) * (moving ? 0.026 : 0)
                        let blend = band + sin(v * .pi) * 0.13 * sin(theta * 2 + phase + t)
                        let twist = sin(v * .pi) * 0.157 * sin(phase + theta + t)
                        let px = (a.x + blend * (b.x - a.x) - 122) / 85
                        let py = (a.y + blend * (b.y - a.y) - 132) / 85
                        let alpha = -0.115 * band
                        return CGPoint(x: px * cos(alpha) - (twist+sin(alpha)) * py + drift,
                                       y: py * cos(alpha) + (twist+sin(alpha)) * px + drift * 0.5)
                    }
                    path.move(to: knot(0))
                    for i in stride(from: 1, to: outer.count, by: 3) {
                        path.addCurve(to: knot((i + 2) % outer.count), control1:knot(i), control2:knot(i+1))
                    }
                    path.closeSubpath()
                    let sheen = 0.5 + 0.5 * cos(phase * 2.25 - t * 0.65)
                    let turn = 0.20 * sin(t) + 0.35 * sin(phase - 1.2) + v * 0.36
                    ctx.opacity = (icon ? 0.36 : (dark ? 0.19 : 0.18)) + 0.12 * sheen
                    let shading = GraphicsContext.Shading.conicGradient(
                        Gradient(colors: stops), center: .zero, angle: .radians(turn))
                    ctx.stroke(path, with: shading, lineWidth: 1.58 / Double(lineCount) + 0.009)
                    if k % 4 == 0 || k == lineCount {
                        let glint = Gradient(colors:[.clear, .white, .clear, .white.opacity(0.07), .white, .clear, .clear])
                        let silver = GraphicsContext.Shading.conicGradient(glint, center:.zero,
                             angle:.radians(t * 0.56 + v * 2.15))
                        ctx.opacity = (icon ? 0.71 : 0.51) * (0.57 + 0.43 * sheen)
                        ctx.stroke(path, with:silver, lineWidth:0.013 + 0.009 * sheen)
                    }
                    if k == 0 || k == lineCount || k == lineCount / 3 || k == lineCount * 4 / 5 {
                        ctx.opacity = icon ? 0.53 : 0.33
                        ctx.stroke(path, with:.color(.white), lineWidth:0.008)
                    }
                }
            }
        }.aspectRatio(1, contentMode: .fit).accessibilityHidden(true)
    }
}
