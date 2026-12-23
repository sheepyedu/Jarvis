import SwiftUI

/// Fictional faces in MemoryPreview record order. Callers opt in only for sample data.
struct SamplePortrait: View, Equatable {
    let index: Int

    var body: some View {
        Canvas { context, size in
            guard (0..<8).contains(index) else { return }
            let side = min(size.width, size.height)
            guard side > 0 else { return }
            context.translateBy(x: (size.width - side) / 2, y: (size.height - side) / 2)
            context.scaleBy(x: side / 100, y: side / 100)
            context.clip(to: Path(ellipseIn: CGRect(x: 0, y: 0, width: 100, height: 100)))
            PortraitInk(ctx: context, i: index).draw()
        }.accessibilityHidden(true).allowsHitTesting(false)
    }
}

private struct PortraitInk {
    var ctx: GraphicsContext
    let i: Int

    private func ink(_ hex: Int) -> Color {
        Color(red: Double(hex >> 16) / 255, green: Double((hex >> 8) & 255) / 255, blue: Double(hex & 255) / 255)
    }
    private func wash(_ shape: Path, _ a: Color, _ b: Color, from y1: Double, to y2: Double) {
        ctx.fill(
            shape,
            with: .linearGradient(
                Gradient(colors: [a, b]), startPoint: .init(x: 40, y: y1), endPoint: .init(x: 60, y: y2)))
    }
    private func oval(_ x: Double, _ y: Double, _ rx: Double, _ ry: Double, _ c: Color) {
        ctx.fill(Path(ellipseIn: .init(x: x - rx, y: y - ry, width: rx * 2, height: ry * 2)), with: .color(c))
    }
    private func patch(_ color: Color, _ trace: (inout Path) -> Void) {
        ctx.fill(Path(trace), with: .color(color))
    }
    private func line(_ color: Color, _ width: Double, _ trace: (inout Path) -> Void) {
        ctx.stroke(
            Path(trace), with: .color(color), style: .init(lineWidth: width, lineCap: .round, lineJoin: .round))
    }

    private var dark: Color {
        ink([0x282637, 0x5b3933, 0x553744, 0x253147, 0x773e41, 0x302c38, 0x53332e, 0x322e40][i])
    }
    private var skin: Color {
        ink([0xffdcc1, 0xefad82, 0xffd2b4, 0xf6ba91, 0xfec79e, 0xe9a178, 0xf9caaf, 0xffd7ba][i])
    }
    private var shade: Color {
        ink([0xf0a685, 0xc27959, 0xe89b78, 0xd88967, 0xe08c67, 0xc47050, 0xe59674, 0xef9e79][i])
    }

    func draw() {
        let background = ink([0xb2a4e5, 0x82afd3, 0xe7b994, 0x8dc8c4, 0xefb0bc, 0xb5b7e2, 0x9db3e3, 0x88cbc6][i])
        wash(
            Path(CGRect(x: 0, y: 0, width: 100, height: 100)), background.opacity(0.66), background, from: 0, to: 100)
        oval(45, 22, 78, 61, .white.opacity(0.1))
        // Hair behind the shoulders.
        switch i {
        case 0:
            patch(dark) { p in
                p.start(23, 42)
                p.bend(19, 4, 82, 2, 77, 43)
                p.curve(76, 60, 84, 70)
                p.curve(48, 85, 16, 68)
                p.curve(24, 61, 23, 42)
            }
        case 4:
            for (x, y, r) in [(31, 44, 14), (29, 59, 16), (33, 71, 14), (68, 41, 13), (70, 58, 17), (67, 73, 14)] {
                oval(Double(x), Double(y), Double(r), Double(r), dark)
            }
        case 6:
            oval(30, 62, 14, 20, dark)
            oval(28, 78, 17, 15, dark)
        case 7: oval(50, 47, 29, 25, dark)
        default: break
        }
        let coat = ink([0x37354e, 0x405499, 0xa86d74, 0x315068, 0x424263, 0x2a6869, 0xb3564a, 0x8e65b9][i])
        let shoulders = Path { p in
            p.start(10, 102)
            p.bend(14, 77, 35, 70, 50, 70)
            p.bend(65, 70, 86, 77, 90, 102)
        }
        wash(shoulders, coat, coat.mix(with: .black, by: 0.21), from: 72, to: 98)
        patch(skin) { p in
            p.start(41, 57)
            p.edge(40, 73)
            p.curve(50, 86, 60, 73)
            p.edge(59, 57)
        }
        patch(shade) { p in
            p.start(41, 61)
            p.edge(40, 73)
            p.curve(51, 75, 59, 65)
            p.edge(59, 59)
        }
        let cream = ink(0xfff1df)
        if i == 0 || i == 3 || i == 7 {
            patch(i == 0 ? cream : i == 7 ? ink(0xf3b4ce) : ink(0x1d3448)) { p in
                p.start(37, 68)
                p.curve(50, 72, 63, 68)
                p.edge(64, 77)
                p.curve(50, 90, 36, 77)
            }
        } else if i == 2 || i == 6 {
            for s: Double in [-1, 1] {
                patch(cream) { p in
                    p.start(50 + s * 10, 68)
                    p.edge(50, 79)
                    p.edge(50 + s * 15, 82)
                    p.edge(50 + s * 18, 73)
                }
            }
        } else if i == 5 || i == 1 {
            line(ink(i == 1 ? 0x718de2 : 0x62aaa2), 6) { p in
                p.start(30, 74)
                p.curve(50, 90, 70, 74)
            }
            line(cream.opacity(0.74), 1.8) { p in
                p.start(49, 82)
                p.edge(49, 97)
            }
        } else {
            line(cream, 2.2) { p in
                p.start(34, 73)
                p.curve(50, 91, 66, 73)
            }
        }

        var head = self
        head.ctx.translateBy(x: 50, y: 42)
        head.ctx.rotate(by: .degrees([-6, 5, 3, -3, 8, -5, 5, -7][i]))
        head.ctx.translateBy(x: -50, y: -42)
        head.drawHead()
    }

    private func drawHead() {
        if i == 2 { oval(56, 14, 14, 11, dark) }
        if i == 7 {
            oval(29, 21, 11, 10, dark)
            oval(71, 21, 11, 10, dark)
        }
        oval(50, 36, 26, 26, dark)
        for x: Double in [28, 72] { oval(x, 46, 5.4, 7, shade) }
        let face = Path { p in
            p.start(27, 37)
            p.bend(28, 9, 72, 9, 73, 37)
            p.bend(73, 54, 63, 67, 50, 67)
            p.bend(37, 67, 27, 54, 27, 37)
        }
        wash(face, skin, skin.mix(with: shade, by: 0.32), from: 34, to: 64)
        hair()
        let shift: Double = [-1.4, 2, -1.8, 1.2, -1, 1.5, 1, -1][i]
        let eye = ink(0x302336)
        for s: Double in [-1, 1] {
            let x = 50 + s * 10 + shift
            line(dark, 1.8) { p in
                p.start(x - 3.6, 38.3)
                p.curve(x, 36.1, x + 3.6, 38)
            }
            if i == 4 || i == 7 {
                line(eye, 2.3) { p in
                    p.start(x - 3, 46)
                    p.curve(x, 41, x + 3, 46)
                }
            } else {
                oval(x, 44.7, 2.25, 3.05, eye)
                oval(x - 0.56, 43.5, 0.67, 0.67, .white.opacity(0.9))
            }
            oval(50 + s * 13 + shift, 51.5, 4.3, 2.45, ink(0xee6a60).opacity(0.39))
        }
        line(ink(0xb96052).opacity(0.58), 1.7) { p in
            p.start(50 + shift, 47)
            p.edge(49 + shift, 50.8)
            p.edge(51 + shift, 51.3)
        }
        if [2, 3, 6].contains(i) {
            let color = i == 6 ? ink(0xa14f37) : ink(0x403242)
            for s: Double in [-1, 1] {
                let rect = CGRect(x: 50 + shift + 10 * s - 8.1, y: 38.5, width: 16.2, height: i == 3 ? 12.5 : 15)
                let shape = Path(roundedRect: rect, cornerRadius: i == 3 ? 3.8 : 8)
                ctx.fill(shape, with: .color(.white.opacity(0.09)))
                ctx.stroke(shape, with: .color(color), lineWidth: 1.8)
            }
            line(color, 1.8) { p in
                p.start(48 + shift, 44)
                p.curve(50 + shift, 42, 52 + shift, 44)
            }
        }
        if [0, 4, 6].contains(i) {
            for x: Double in [26, 74] { oval(x, 53, 2.4, 2.9, i == 4 ? ink(0xffcc66) : .white) }
        }
        if i == 5 {
            patch(dark.opacity(0.48)) { p in
                p.start(28, 47)
                p.curve(50, 80, 72, 47)
                p.bend(63, 77, 37, 77, 28, 47)
            }
        }
        let mouth = 50 + shift
        if [1, 5, 7].contains(i) {
            patch(ink(0x923e45)) { p in
                p.start(mouth - 6, 55)
                p.curve(mouth, 57, mouth + 6, 55)
                p.curve(mouth, 66, mouth - 6, 55)
            }
        } else {
            line(ink(0x9d4644), 2) { p in
                p.start(mouth - 4.5, 56)
                p.curve(mouth, 60.6, mouth + 4.5, 55.5)
            }
        }
    }

    private func hair() {
        let sheen = Color.white.opacity(0.17)
        switch i {
        case 0, 2, 6:
            patch(dark) { p in
                p.start(25, 46)
                p.bend(14, 0, 87, -2, 75, 46)
                if i == 6 {
                    p.curve(59, 40, 44, 24)
                    p.curve(38, 36, 25, 46)
                } else {
                    p.curve(64, 37, 60, 23)
                    p.curve(51, 37, 29, 38)
                    p.edge(25, 46)
                }
            }
            line(sheen, 2.5) { p in
                p.start(33, 26)
                p.curve(38, 18, 47, 17)
            }
        case 1:
            let flame = ink(0xd6753e)
            oval(49, 19, 25, 12, flame)
            patch(dark) { p in
                p.start(25, 41)
                p.edge(27, 26)
                p.edge(74, 26)
                p.edge(75, 42)
                p.curve(60, 25, 25, 41)
            }
            ctx.fill(
                Path(roundedRect: CGRect(x: 22, y: 22, width: 56, height: 11), cornerRadius: 5),
                with: .color(ink(0xf49a4e)))
            line(sheen, 2.5) { p in
                p.start(32, 18)
                p.curve(35, 13, 42, 12)
            }
        case 3:
            patch(dark) { p in
                p.start(25, 46)
                p.edge(21, 28)
                p.edge(28, 28)
                p.edge(23, 16)
                p.edge(36, 18)
                p.bend(47, 6, 80, 4, 74, 43)
                p.edge(65, 28)
                p.curve(47, 37, 32, 32)
                p.edge(25, 46)
            }
            line(sheen, 2.6) { p in
                p.start(41, 22)
                p.curve(52, 22, 62, 16)
            }
        case 4:
            oval(50, 20, 31, 13, ink(0x375760))
            line(ink(0x375760), 4) { p in
                p.start(49, 11)
                p.edge(47, 5)
            }
            line(ink(0x58867f), 5) { p in
                p.start(25, 26)
                p.curve(43, 18, 72, 25)
            }
            for (x, y, r) in [(32, 31, 6), (42, 28, 8), (57, 27, 7), (68, 30, 8)] {
                oval(Double(x), Double(y), Double(r), Double(r), dark)
            }
            oval(66, 18, 3, 3, ink(0xf1be5b))
        case 5:
            let denim = ink(0x3c5684)
            oval(50, 19, 25, 12, denim)
            patch(denim) { p in
                p.start(24, 25)
                p.edge(24, 34)
                p.edge(78, 29)
                p.edge(74, 18)
            }
            line(ink(0x233658), 5.5) { p in
                p.start(27, 32)
                p.curve(55, 27, 84, 30)
            }
            line(.white.opacity(0.8), 2.4) { p in
                p.start(47, 22)
                p.edge(51, 16)
                p.edge(55, 22)
            }
        default:
            patch(dark) { p in
                p.start(25, 45)
                p.edge(26, 26)
                p.curve(49, 1, 73, 23)
                p.edge(75, 44)
                p.edge(69, 34)
                p.edge(47, 34)
                p.edge(45, 27)
                p.edge(43, 34)
                p.edge(29, 34)
            }
            line(ink(0xfcb9bc), 3.5) { p in
                p.start(31, 25)
                p.edge(35, 21)
            }
        }
    }
}

extension Path {
    fileprivate mutating func start(_ x: Double, _ y: Double) { move(to: CGPoint(x: x, y: y)) }
    fileprivate mutating func edge(_ x: Double, _ y: Double) { addLine(to: CGPoint(x: x, y: y)) }
    fileprivate mutating func curve(_ x: Double, _ y: Double, _ endX: Double, _ endY: Double) {
        addQuadCurve(to: CGPoint(x: endX, y: endY), control: CGPoint(x: x, y: y))
    }
    fileprivate mutating func bend(_ ax: Double, _ ay: Double, _ bx: Double, _ by: Double, _ x: Double, _ y: Double) {
        addCurve(to: .init(x: x, y: y), control1: .init(x: ax, y: ay), control2: .init(x: bx, y: by))
    }
}
