import SwiftUI

extension MemoryCategory {
    var illustrationTint: Color { color }
}

/// Five cut-paper silhouettes. Their 100-unit drawing grid is shared between
/// the small category tabs and the larger negative prints on the empty page.
struct MemoryMotif: View {
    let type: MemoryCategory
    var reversed: Bool? = nil
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Canvas { context, size in
            let side = min(size.width, size.height)
            let negative = reversed ?? (scheme == .dark)
            let key = negative ? Aizuri.washi : Aizuri.indigo
            let mid = negative ? Aizuri.celadon : Aizuri.azurite
            let ground = negative ? Aizuri.indigo : Aizuri.daylight
            let cut = negative ? Aizuri.azurite : Aizuri.pale
            context.translateBy(x: (size.width-side)/2, y: (size.height-side)/2)
            context.scaleBy(x: side/100, y: side/100)

            func tile(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat,
                      _ ink: Color, radius: CGFloat = 3) {
                let rect = CGRect(x: x, y: y, width: width, height: height)
                context.fill(Path(roundedRect: rect, cornerRadius: radius), with: .color(ink))
            }
            func shape(_ points: [CGPoint], _ ink: Color) {
                var p = Path()
                p.addLines(points)
                p.closeSubpath()
                context.fill(p, with: .color(ink))
            }
            func line(_ points: [CGPoint], _ ink: Color, width: CGFloat = 4) {
                var p = Path()
                p.addLines(points)
                context.stroke(p, with: .color(ink), style: StrokeStyle(lineWidth: width, lineJoin: .round))
            }
            switch type {
            case .people:
                // Staggered shoulders and an unprinted band separate the two figures.
                func bust(_ x: CGFloat, _ y: CGFloat, _ r: CGFloat, _ ink: Color) {
                    let head = Path(ellipseIn: .init(x: x-r, y: y-r, width: 2*r, height: 2*r))
                    var shoulders = Path()
                    shoulders.move(to: CGPoint(x: x-1.66*r, y: y+3*r))
                    shoulders.addCurve(to: CGPoint(x: x+1.66*r, y: y+3*r),
                                       control1: CGPoint(x: x-1.66*r, y: y+0.77*r),
                                       control2: CGPoint(x: x+1.66*r, y: y+0.77*r))
                    shoulders.closeSubpath()
                    for path in [head, shoulders] {
                        context.stroke(path, with: .color(ground), lineWidth: 9)
                        context.fill(path, with: .color(ink))
                    }
                }
                bust(70, 32, 14, mid)
                bust(36, 31, 18, key)
            case .projects:
                shape([.init(x: 9, y: 17), .init(x: 38, y: 17), .init(x: 48, y: 27),
                       .init(x: 88, y: 27), .init(x: 88, y: 79), .init(x: 9, y: 79)], mid)
                tile(16, 34, 65, 28, ground)
                shape([.init(x: 6, y: 49), .init(x: 44, y: 49), .init(x: 51, y: 43),
                       .init(x: 95, y: 43), .init(x: 88, y: 84), .init(x: 11, y: 84)], key)
                tile(20, 69, 24, 5, ground, radius: 1)
            case .tasks:
                tile(15, 12, 70, 78, mid, radius: 6)
                tile(21, 18, 58, 66, ground)
                tile(32, 7, 36, 17, key)
                line([.init(x: 29, y: 49), .init(x: 44, y: 63), .init(x: 70, y: 34)], key, width: 8)
                tile(30, 72, 40, 4, mid, radius: 0)
            case .knowledge:
                shape([.init(x: 6, y: 22), .init(x: 46, y: 30), .init(x: 46, y: 86), .init(x: 6, y: 78)], mid)
                shape([.init(x: 54, y: 30), .init(x: 94, y: 22), .init(x: 94, y: 78), .init(x: 54, y: 86)], key)
                for i in 0..<3 {
                    let y = CGFloat(36 + i*12)
                    line([.init(x: 15, y: y), .init(x: 38, y: y+5)], ground, width: 3.5)
                }
                shape([.init(x: 68, y: 16), .init(x: 81, y: 13), .init(x: 81, y: 51),
                       .init(x: 75, y: 45), .init(x: 68, y: 54)], cut)
            case .life:
                // Alternate leaflets along a curved stem, like the negative of
                // a fern specimen. At list sizes, make fewer, broader cuts.
                func stem(_ u: CGFloat) -> CGPoint {
                    CGPoint(x: 24 + 16*u + 29*u*u, y: 94 - 84*u)
                }
                let count = side < 50 ? 4 : 7
                line((0...20).map { stem(CGFloat($0)/20) }, key, width: side < 50 ? 5 : 2.5)
                for i in 0..<count {
                    for sign: CGFloat in [-1, 1] {
                        let t = 0.12 + 0.75 * (CGFloat(i) + (sign > 0 ? 0.37 : 0)) / CGFloat(count)
                        let base = stem(t)
                        let breadth = sin(.pi * t) * 0.38 + 0.6
                        let length = (sign < 0 ? 26 : 40) * breadth * (1 - 0.33*t)
                        let dy = (sign < 0 ? -26 : -10) * breadth
                        let tip = CGPoint(x: base.x + sign*length, y: base.y + dy)
                        let depth = side < 50 ? 8.0 : 3.5
                        var leaflet = Path()
                        leaflet.move(to: base)
                        leaflet.addQuadCurve(to: tip, control: .init(x: base.x+sign*length*0.35, y: base.y+dy-depth))
                        leaflet.addQuadCurve(to: base, control: .init(x: base.x+sign*length*0.77, y: base.y+depth))
                        context.fill(leaflet, with: .color(sign < 0 ? mid : key))
                    }
                }
            }
        }
        .aspectRatio(1, contentMode: .fit)
        .allowsHitTesting(false).accessibilityHidden(true)
    }
}

struct MemoryIllustration: View {
    let category: MemoryCategory?
    @Environment(\.accessibilityReduceMotion) private var reduce

    var body: some View {
        Group {
            if let category {
                ZStack {
                    Rectangle().fill(Aizuri.pale).frame(width: 112, height: 112).offset(x: 15, y: -13)
                    Rectangle().fill(Aizuri.celadon).frame(width: 112, height: 112).offset(x: 8, y: -6)
                    plate(category, size: 112, dark: true, color: Aizuri.indigo)
                }
            } else {
                HStack(spacing: 4) {
                    plate(.life, size: 124, dark: true, color: Aizuri.indigo)
                    VStack(spacing: 4) {
                        HStack(spacing: 4) {
                            plate(.people, size: 60, dark: false, color: Aizuri.pale)
                            plate(.projects, size: 60, dark: false, color: Aizuri.celadon)
                        }
                        HStack(spacing: 4) {
                            plate(.knowledge, size: 60, dark: false, color: Aizuri.celadon)
                            plate(.tasks, size: 60, dark: true, color: Aizuri.azurite)
                        }
                    }
                }
            }
        }
        .frame(width: 295, height: 162)
        .allowsHitTesting(false).accessibilityHidden(true)
        .animation(reduce ? nil : .easeInOut(duration: 0.2), value: category)
    }

    private func plate(_ subject: MemoryCategory, size: CGFloat, dark: Bool, color: Color) -> some View {
        MemoryMotif(type: subject, reversed: dark)
            .padding(size * 0.12).frame(width: size, height: size).background(color)
    }
}
