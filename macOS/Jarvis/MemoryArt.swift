import SwiftUI

// One 100-point drawing space per object. All paths, including the highlights,
// remain inside it. A single Canvas uses the same art at list and feature sizes.
private func ink(_ rgb: Int) -> Color {
    Color(red: Double(rgb >> 16) / 255, green: Double((rgb >> 8) & 255) / 255, blue: Double(rgb & 255) / 255)
}

extension MemoryCategory {
    var illustrationTint: Color {
        switch self {
        case .people: return ink(0x8B72DA)
        case .projects: return ink(0x439CE1)
        case .tasks: return ink(0xEE9638)
        case .knowledge: return ink(0xCC668B)
        case .life: return ink(0x32B298)
        }
    }
}

private typealias Point = CGPoint

extension Path {
    fileprivate mutating func start(_ x: CGFloat, _ y: CGFloat) { move(to: Point(x: x, y: y)) }
    fileprivate mutating func line(_ x: CGFloat, _ y: CGFloat) { addLine(to: Point(x: x, y: y)) }
    fileprivate mutating func curve(
        _ x: CGFloat, _ y: CGFloat, _ a: CGFloat, _ b: CGFloat, _ c: CGFloat, _ d: CGFloat
    ) {
        addCurve(to: Point(x: x, y: y), control1: Point(x: a, y: b), control2: Point(x: c, y: d))
    }
}

private struct ArtBrush {
    var g: GraphicsContext

    func fill(_ path: Path, _ colors: [Int], _ start: Point, _ end: Point, rim: Double = 0) {
        g.fill(path, with: .linearGradient(Gradient(colors: colors.map(ink)), startPoint: start, endPoint: end))
        if rim > 0 { stroke(path, .white.opacity(rim), 1.1) }
    }
    func stroke(_ path: Path, _ color: Color, _ width: CGFloat) {
        g.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round))
    }
    func rule(_ x: CGFloat, _ y: CGFloat, _ a: CGFloat, _ b: CGFloat, _ color: Color, _ width: CGFloat) {
        stroke(
            Path { p in
                p.start(x, y)
                p.line(a, b)
            }, color, width)
    }
    func ellipse(_ x: CGFloat, _ y: CGFloat, _ rx: CGFloat, _ ry: CGFloat) -> Path {
        Path(ellipseIn: CGRect(x: x - rx, y: y - ry, width: rx * 2, height: ry * 2))
    }
    func bead(_ x: CGFloat, _ y: CGFloat, _ r: CGFloat, _ stops: [Int]) {
        let ball = ellipse(x, y, r, r)
        g.fill(
            ball,
            with: .radialGradient(
                Gradient(colors: stops.map(ink)),
                center: Point(x: x - r * 0.33, y: y - r * 0.48), startRadius: 0, endRadius: 1.6 * r))
        stroke(ball, .white.opacity(0.43), 0.9)
        let glint = Path { p in
            p.start(x - r * 0.76, y - r * 0.23)
            p.curve(x - r * 0.05, y - r * 0.82, x - r * 0.63, y - r * 0.63, x - r * 0.38, y - r * 0.79)
        }
        stroke(glint, .white.opacity(0.50), max(0.9, r * 0.087))
    }

    // Twin cast-glass forms. The asymmetry leaves a readable silhouette at 26pt.
    func people() {
        let back = Path { p in
            p.start(44, 68)
            p.curve(72, 44, 44, 54, 56, 44)
            p.curve(95, 66, 85, 44, 95, 56)
            p.curve(72, 76, 95, 73, 85, 76)
            p.curve(44, 68, 58, 76, 44, 73)
        }
        fill(back, [0xC2E3FF, 0x879FF3, 0x5467C8], .init(x: 70, y: 42), .init(x: 85, y: 76), rim: 0.60)
        bead(72, 28, 13.9, [0xE0F6FF, 0xACCBFF, 0x6B8DEA, 0x5560BF])
        let front = Path { p in
            p.start(5, 76)
            p.curve(37, 50, 5, 61, 20, 50)
            p.curve(70, 76, 55, 50, 70, 61)
            p.curve(37, 89, 70, 85, 56, 89)
            p.curve(5, 76, 20, 89, 5, 85)
        }
        fill(front, [0xEBD8FF, 0xBF9DFF, 0x936BEE, 0x6347BA], .init(x: 27, y: 48), .init(x: 45, y: 91), rim: 0.65)
        stroke(
            Path { p in
                p.start(10, 71)
                p.curve(38, 53, 13, 61, 23, 53)
            }, .white.opacity(0.53), 1.7)
        stroke(
            Path { p in
                p.start(14, 83)
                p.curve(66, 79, 31, 91, 59, 87)
            }, .white.opacity(0.26), 1.2)
        bead(37, 29, 18.4, [0xFDEEFF, 0xD4B9FF, 0xA580F4, 0x764FCC, 0x8C6FEB])
    }

    // Two paper inserts and a partly transparent blue file jacket.
    func folder() {
        let back = Path { p in
            p.start(9, 29)
            p.curve(20, 17, 9, 20, 12, 17)
            p.line(37, 17)
            p.curve(51, 25, 44, 17, 45, 25)
            p.line(78, 25)
            p.curve(88, 35, 85, 25, 88, 28)
            p.line(88, 75)
            p.curve(77, 85, 88, 82, 84, 85)
            p.line(24, 85)
            p.curve(13, 75, 16, 85, 14, 82)
            p.closeSubpath()
        }
        fill(back, [0x91D5FF, 0x429BF2, 0x256ACC], .init(x: 12, y: 16), .init(x: 51, y: 63), rim: 0.5)
        let note = Path(roundedRect: CGRect(x: 18, y: 31, width: 65, height: 45), cornerRadius: 5)
        fill(note, [0xCBEAFF, 0x82B9EF], .init(x: 25, y: 31), .init(x: 25, y: 57), rim: 0.72)
        let page = Path(roundedRect: CGRect(x: 22, y: 36, width: 62, height: 39), cornerRadius: 4)
        fill(page, [0xFFFFFF, 0xC3E3FB], .init(x: 25, y: 36), .init(x: 25, y: 55), rim: 0.82)
        let front = Path { p in
            p.start(7, 52)
            p.curve(15, 44, 6, 47, 9, 44)
            p.line(41, 44)
            p.curve(53, 40, 47, 44, 48, 40)
            p.line(86, 40)
            p.curve(94, 49, 93, 40, 95, 44)
            p.line(89, 77)
            p.curve(78, 86, 88, 83, 85, 86)
            p.line(23, 86)
            p.curve(12, 77, 16, 86, 13, 84)
            p.closeSubpath()
        }
        fill(front, [0xB6ECFF, 0x70CCFF, 0x40A7F4, 0x3683DE], .init(x: 44, y: 40), .init(x: 51, y: 86), rim: 0.60)
        stroke(
            Path { p in
                p.start(10, 48)
                p.curve(38, 46, 13, 45, 15, 46)
            }, .white.opacity(0.52), 1.65)
        rule(54, 42, 86, 42, .white.opacity(0.63), 1.45)
        rule(21, 70, 39, 70, .white.opacity(0.8), 3.5)
        rule(22, 76, 32, 76, .white.opacity(0.5), 1.9)
    }

    // A thick honey-coloured completion token, with a raised enamel check.
    func token() {
        fill(
            ellipse(50, 53, 39, 38), [0xFFDF95, 0xE98023, 0xD2591F, 0xEDA23C], .init(x: 10, y: 54),
            .init(x: 89, y: 76))
        let face = ellipse(50, 48, 39.4, 38)
        fill(face, [0xFFF3C9, 0xFFD07D, 0xFFA33F, 0xEF7821], .init(x: 33, y: 9), .init(x: 63, y: 86), rim: 0.62)
        stroke(ellipse(50, 48, 34, 32.8), .white.opacity(0.48), 1.3)
        let light = Path { p in
            p.start(14, 45)
            p.curve(49, 13, 17, 22, 31, 13)
        }
        stroke(light, .white.opacity(0.72), 1.9)
        let check = Path { p in
            p.start(31, 47)
            p.line(45, 61)
            p.line(70, 34)
        }
        stroke(check.offsetBy(dx: 0, dy: 3), ink(0xD9771D).opacity(0.7), 9.3)
        stroke(check, .white, 9.4)
        stroke(check.offsetBy(dx: 0, dy: -1), ink(0xFFF9E1), 5.3)
        stroke(
            Path { p in
                p.start(45, 88)
                p.curve(83, 71, 67, 89, 78, 79)
            }, .white.opacity(0.24), 1.4)
    }

    // Facing pages with a coloured cloth binding, a stitched spine and silk marker.
    func book() {
        let binding = Path { p in
            p.start(5, 27)
            p.curve(9, 23, 5, 24, 6, 23)
            p.curve(50, 29, 24, 21, 41, 23)
            p.curve(91, 23, 58, 23, 76, 20)
            p.curve(95, 27, 94, 23, 95, 24)
            p.line(95, 77)
            p.curve(91, 81, 95, 80, 94, 81)
            p.curve(54, 86, 77, 80, 64, 81)
            p.curve(46, 86, 51, 88, 49, 88)
            p.curve(9, 81, 35, 81, 20, 80)
            p.curve(5, 77, 6, 81, 5, 80)
            p.closeSubpath()
        }
        fill(binding, [0xFB9EA5, 0xCE5086, 0x904F99], .init(x: 7, y: 20), .init(x: 76, y: 95), rim: 0.48)
        for i in 0...1 {
            let mirror =
                i == 0 ? CGAffineTransform.identity : CGAffineTransform(a: -1, b: 0, c: 0, d: 1, tx: 100, ty: 0)
            let leaf = Path { p in
                p.start(10, 21)
                p.curve(14, 17, 10, 19, 11, 17)
                p.curve(50, 26, 28, 15, 40, 17)
                p.line(50, 79)
                p.curve(13, 71, 38, 71, 25, 70)
                p.curve(10, 68, 11, 71, 10, 70)
                p.closeSubpath()
            }.applying(mirror)
            let a = Point(x: 9, y: 45).applying(mirror)
            let b = Point(x: 50, y: 45)
            fill(leaf.offsetBy(dx: 0, dy: 6), [0xFBDFDB, 0xFFEBE1, 0xD589A2], a, b)
            stroke(leaf.offsetBy(dx: 0, dy: 3), ink(0xB35177).opacity(0.47), 1.4)
            fill(
                leaf, i == 0 ? [0xFFF1E6, 0xFFFBF2, 0xFFEDE6, 0xECC1C8] : [0xFFDDD7, 0xFFF1E7, 0xFFF7EC, 0xEEBFCC], a,
                b, rim: 0.47)
            stroke(leaf, ink(0xAD526F).opacity(0.33), 0.8)
            for j in 0...2 {
                let y = CGFloat(j * 9 + 34)
                let lines = Path { p in
                    p.start(18, y)
                    p.curve(j == 2 ? 32 : 42, y + (j == 2 ? 1 : 3), 25, y - 1, 31, y)
                }
                stroke(lines.applying(mirror), ink(0xBD7A88).opacity(0.41), 2.2)
            }
        }
        let marker = Path { p in
            p.start(67, 18)
            p.line(67, 51)
            p.line(73, 45)
            p.line(79, 49)
            p.line(79, 16)
            p.curve(67, 18, 74, 16, 71, 17)
        }
        fill(marker, [0xE66A81, 0xC63767, 0xF57792], .init(x: 66, y: 16), .init(x: 80, y: 52))
        rule(68, 19, 68, 47, .white.opacity(0.4), 1)
    }

    // Two folded leaves and a refracting drop of water.
    func leaf() {
        let back = Path { p in
            p.start(41, 80)
            p.curve(12, 17, 14, 70, 8, 49)
            p.curve(41, 80, 43, 23, 60, 47)
        }
        fill(back, [0xBEF4CE, 0x66D2AE, 0x318E8D], .init(x: 11, y: 16), .init(x: 48, y: 67), rim: 0.52)
        let shade = Path { p in
            p.start(12, 17)
            p.curve(41, 80, 14, 70, 8, 49)
            p.curve(12, 17, 38, 55, 25, 37)
        }
        fill(shade, [0x8AE6BF, 0x3CB89F, 0x297A89], .init(x: 10, y: 18), .init(x: 38, y: 78))
        let main = Path { p in
            p.start(33, 83)
            p.curve(90, 11, 29, 42, 59, 31)
            p.curve(33, 83, 96, 55, 79, 92)
        }
        fill(main, [0xCFFEC9, 0x7DE5B7, 0x34C5A0, 0x16957E], .init(x: 76, y: 12), .init(x: 42, y: 84), rim: 0.68)
        let fold = Path { p in
            p.start(90, 11)
            p.curve(33, 83, 96, 55, 79, 92)
            p.curve(90, 11, 55, 50, 72, 50)
        }
        fill(fold, [0x6EE6C7, 0x26B69E, 0x167F81], .init(x: 92, y: 18), .init(x: 53, y: 89))
        stroke(
            Path { p in
                p.start(27, 92)
                p.curve(88, 17, 50, 55, 74, 47)
            }, ink(0xBFFAE3).opacity(0.77), 2.2)
        stroke(
            Path { p in
                p.start(27, 92)
                p.curve(41, 74, 32, 84, 34, 82)
            }, ink(0x2D9988), 2.4)
        stroke(
            Path { p in
                p.start(69, 74)
                p.curve(90, 29, 85, 63, 90, 46)
            }, .white.opacity(0.27), 1.5)
        bead(67, 65, 7.5, [0xF0FFFF, 0xA1F5EB, 0x62CFC5, 0x198486])
    }
}

struct MemoryMotif: View {
    let type: MemoryCategory
    var body: some View {
        Canvas { context, size in
            let scale = min(size.width, size.height) / 100
            context.scaleBy(x: scale, y: scale)
            let brush = ArtBrush(g: context)
            switch type {
            case .people: brush.people()
            case .projects: brush.folder()
            case .tasks: brush.token()
            case .knowledge: brush.book()
            case .life: brush.leaf()
            }
        }
        .aspectRatio(1, contentMode: .fit)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// A book surrounded by the other four subjects, or a close-up of the active subject.
struct MemoryIllustration: View {
    let category: MemoryCategory?
    @Environment(\.accessibilityReduceMotion) private var reduce
    @Environment(\.colorScheme) private var scheme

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
                object(category, 130, 0, -4, -6)
                accents(tone)
            } else {
                object(.people, 51, -66, -49, -7)
                object(.tasks, 48, 64, -49, 9)
                object(.projects, 64, -106, 7, -13)
                object(.life, 62, 109, 9, 14)
                object(.knowledge, 121, 0, 14, 0)
                accents(tone)
            }
        }
        .frame(width: 295, height: 162)
        .compositingGroup()
        .allowsHitTesting(false).accessibilityHidden(true)
        .animation(reduce ? nil : .spring(duration: 0.36, bounce: 0.14), value: category)
    }

    private func object(_ type: MemoryCategory, _ side: CGFloat, _ x: CGFloat, _ y: CGFloat, _ degrees: Double)
        -> some View
    {
        MemoryMotif(type: type)
            .frame(width: side, height: side)
            .shadow(
                color: type.illustrationTint.opacity(scheme == .dark ? 0.19 : 0.24), radius: side / 14, x: 0,
                y: side / 16
            )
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
