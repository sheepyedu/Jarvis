import SwiftUI

/// Fixed sRGB pigments shared by the application mark and the standalone icon tool.
/// The adaptive paper, text and control roles live in SheetDesign.
enum Aizuri {
    static func pigment(_ rgb: Int) -> CGColor {
        CGColor(srgbRed: CGFloat(rgb >> 16) / 255, green: CGFloat((rgb >> 8) & 255) / 255,
                blue: CGFloat(rgb & 255) / 255, alpha: 1)
    }

    fileprivate enum Ink {
        static let washi = Aizuri.pigment(0xF4EEDF)
        static let pale = Aizuri.pigment(0xC6D3CC)
        static let celadon = Aizuri.pigment(0x8FADAE)
        static let azurite = Aizuri.pigment(0x426A7D)
        static let indigo = Aizuri.pigment(0x1D3657)
        static let seal = Aizuri.pigment(0xDC4A2C)
    }

    static let washi = Color(cgColor: Ink.washi)
    static let pale = Color(cgColor: Ink.pale)
    static let celadon = Color(cgColor: Ink.celadon)
    static let azurite = Color(cgColor: Ink.azurite)
    static let indigo = Color(cgColor: Ink.indigo)
    static let seal = Color(cgColor: Ink.seal)
}

/// V2-2 Converge. All coordinates are in a top-left, 1024-unit plate.
/// Draw the tiles to their gutter centerlines to avoid subpixel cracks.
enum AizuriPlate {
    static let side: CGFloat = 1024
    private static let tiles = [Aizuri.Ink.pale, Aizuri.Ink.celadon, Aizuri.Ink.azurite, Aizuri.Ink.indigo]

    // Each corner is a cubic shoulder, a true circular arc, and its reflected shoulder.
    // Rotate the first quadrant so the seams and tangents are identical on every edge.
    private static let outline: CGPath = {
        let path = CGMutablePath()
        let r = side * 0.2237
        let smooth: CGFloat = 0.6
        let p = (1 + smooth) * r
        let beta = CGFloat.pi * smooth / 4
        let arc = sin(.pi / 4 - beta) * r * sqrt(2)
        let c = r * tan(beta / 2) * cos(beta)
        let d = c * tan(beta)
        let b = (p - arc - c - d) / 3
        let x = side - p
        path.move(to: CGPoint(x: x, y: 0))
        for i in 0..<4 {
            let t = CGAffineTransform(translationX: side / 2, y: side / 2)
                .rotated(by: CGFloat(i) * .pi / 2).translatedBy(x: -side / 2, y: -side / 2)
            path.addLine(to: CGPoint(x: x, y: 0), transform: t)
            path.addCurve(to: CGPoint(x: x + 3 * b + c, y: d),
                          control1: CGPoint(x: x + 2 * b, y: 0), control2: CGPoint(x: x + 3 * b, y: 0), transform: t)
            path.addArc(center: CGPoint(x: side - r, y: r), radius: r, startAngle: -.pi / 2 + beta,
                        endAngle: -beta, clockwise: false, transform: t)
            path.addCurve(to: CGPoint(x: side, y: p),
                          control1: CGPoint(x: side, y: p - 3 * b), control2: CGPoint(x: side, y: p - 2 * b), transform: t)
        }
        path.closeSubpath()
        return path.copy()!
    }()

    static func draw(_ ctx: CGContext, small: Bool, phase: CGFloat = 0, energy: CGFloat = 0, masked: Bool = true) {
        let u: CGFloat = small ? 64 : 32
        let gap = u * (1 + 0.20 * energy * sin(phase))
        let half = side / 2
        let first = half + gap / 2
        let second = first + side / 4
        let center = (first + second) / 2
        let radius = 160 + 11 * energy * sin(phase - .pi / 3)
        let rects = [
            CGRect(x: 0, y: 0, width: first, height: side),
            CGRect(x: first, y: 0, width: side - first, height: first),
            CGRect(x: second, y: first, width: side - second, height: side - first),
            CGRect(x: first, y: second, width: second - first, height: side - second),
        ]
        ctx.saveGState()
        defer { ctx.restoreGState() }
        if masked {
            ctx.addPath(outline)
            ctx.clip()
        }
        for (i, rect) in rects.enumerated() {
            ctx.setFillColor(tiles[i])
            ctx.fill(rect)
        }
        ctx.setStrokeColor(Aizuri.Ink.washi)
        ctx.setLineWidth(gap)
        ctx.setLineCap(.butt)
        ctx.strokeLineSegments(between: [
            CGPoint(x: first, y: 0), CGPoint(x: first, y: side),
            CGPoint(x: first, y: first), CGPoint(x: side, y: first),
            CGPoint(x: second, y: first), CGPoint(x: second, y: side),
            CGPoint(x: first, y: second), CGPoint(x: second, y: second),
        ])
        func disk(_ r: CGFloat, _ ink: CGColor) {
            ctx.setFillColor(ink)
            ctx.fillEllipse(in: CGRect(x: center - r, y: center - r, width: 2 * r, height: 2 * r))
        }
        disk(radius + gap, Aizuri.Ink.washi)
        disk(radius, Aizuri.Ink.seal)
    }
}

struct Prism: View {
    var moving = false
    var engaged = false
    var icon = false
    @Environment(\.accessibilityReduceMotion) private var reduce
    @Environment(\.controlActiveState) private var active

    var body: some View {
        let animate = moving && !icon && !reduce && active != .inactive
        TimelineView(.animation(minimumInterval: engaged ? 1 / 30 : 1 / 24, paused: !animate)) { frame in
            let t = frame.date.timeIntervalSinceReferenceDate * (engaged ? 2.9 : 1.35)
            Canvas { context, size in
                let side = min(size.width, size.height)
                let scale = side / AizuriPlate.side
                context.withCGContext { ctx in
                    ctx.translateBy(x: (size.width - side) / 2, y: (size.height - side) / 2)
                    ctx.scaleBy(x: scale, y: scale)
                    AizuriPlate.draw(ctx, small: side <= 32, phase: t, energy: animate ? (engaged ? 1 : 0.52) : 0)
                }
            }
        }.aspectRatio(1, contentMode: .fit).accessibilityHidden(true)
    }
}
