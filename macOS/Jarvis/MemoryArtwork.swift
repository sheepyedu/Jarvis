import SwiftUI

/// Shared by the Mac and iOS apps. The five memory glyphs use Jarvis Studio's
/// FilledArtwork.swift paths, gradients and untiled FilledIcons.swift shadows.
enum MemoryArtwork: CaseIterable, Sendable, View {
    case overview, people, projects, tasks, knowledge

    var body: some View {
        MemoryArtworkView(artwork: self)
    }
}

private struct MemoryArtworkView: View {
    let artwork: MemoryArtwork
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        GeometryReader { proxy in
            let d = min(proxy.size.width, proxy.size.height)
            Canvas { context, size in
                context.withCGContext { MemoryArtist.paint(artwork, in: $0, size: size) }
            }
            .frame(width: d, height: d)
            .shadow(color: Color.black.opacity(scheme == .dark ? 0.18 : 0.075), radius: d * 0.023, y: d * 0.024)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .aspectRatio(1, contentMode: .fit)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

// A 64 pt master, y downwards. Each surface has one hue ramp, a crisp silhouette and a small top reflection.
private struct MemoryArtist {
    let c: CGContext
    static func paint(_ glyph: MemoryArtwork, in c: CGContext, size: CGSize) {
        c.saveGState()
        let d = min(size.width, size.height)
        c.translateBy(x: (size.width - d) / 2, y: (size.height - d) / 2)
        c.scaleBy(x: d / 64, y: d / 64)
        c.setAllowsAntialiasing(true)
        c.setShouldAntialias(true)
        c.setLineCap(.round)
        c.setLineJoin(.round)
        Self(c: c).render(glyph)
        c.restoreGState()
    }
    private func ink(_ rgb: Int, _ a: CGFloat = 1) -> CGColor {
        CGColor(
            srgbRed: CGFloat((rgb >> 16) & 255) / 255, green: CGFloat((rgb >> 8) & 255) / 255,
            blue: CGFloat(rgb & 255) / 255, alpha: a)
    }
    private func box(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ r: CGFloat = 0) -> CGPath {
        CGPath(roundedRect: CGRect(x: x, y: y, width: w, height: h), cornerWidth: r, cornerHeight: r, transform: nil)
    }
    private func disk(_ x: CGFloat, _ y: CGFloat, _ r: CGFloat) -> CGPath {
        CGPath(ellipseIn: CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2), transform: nil)
    }
    private func polygon(_ xy: [CGFloat], close: Bool = true) -> CGPath {
        let path = CGMutablePath()
        for i in stride(from: 0, to: xy.count, by: 2) {
            let pt = CGPoint(x: xy[i], y: xy[i + 1])
            if i == 0 { path.move(to: pt) } else { path.addLine(to: pt) }
        }
        if close { path.closeSubpath() }
        return path
    }
    private func curved(_ x: CGFloat, _ y: CGFloat, _ handles: [[CGFloat]]) -> CGPath {
        let p = CGMutablePath()
        p.move(to: CGPoint(x: x, y: y))
        for a in handles {
            if a.count == 2 {
                p.addLine(to: CGPoint(x: a[0], y: a[1]))
            } else {
                p.addCurve(
                    to: CGPoint(x: a[4], y: a[5]), control1: CGPoint(x: a[0], y: a[1]),
                    control2: CGPoint(x: a[2], y: a[3]))
            }
        }
        return p
    }
    private func solid(_ path: CGPath, _ rgb: Int, _ alpha: CGFloat = 1) {
        c.setFillColor(ink(rgb, alpha))
        c.addPath(path)
        c.fillPath()
    }
    private func stroke(_ path: CGPath, _ rgb: Int, _ width: CGFloat, _ alpha: CGFloat = 1) {
        c.setStrokeColor(ink(rgb, alpha))
        c.setLineWidth(width)
        c.addPath(path)
        c.strokePath()
    }
    private func line(_ xy: [CGFloat], _ rgb: Int, _ width: CGFloat, _ alpha: CGFloat = 1) {
        stroke(polygon(xy, close: false), rgb, width, alpha)
    }
    private func gradient(_ path: CGPath, _ hi: Int, _ lo: Int, _ rim: CGFloat = 0.17) {
        let b = path.boundingBoxOfPath
        guard b.height > 0,
            let g = CGGradient(
                colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: [ink(hi), ink(lo)] as CFArray,
                locations: nil)
        else { return }
        c.saveGState()
        c.addPath(path)
        c.clip()
        c.drawLinearGradient(
            g, start: CGPoint(x: b.midX, y: b.minY), end: CGPoint(x: b.midX, y: b.maxY),
            options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        if rim > 0 { stroke(path, 0xFFFFFF, 1.8, rim) }
        c.restoreGState()
    }
    private func render(_ item: MemoryArtwork) {
        switch item {
        case .overview:
            for i in [2, 1, 0] {
                let y = CGFloat(i) * 10.5
                let face = curved(
                    9, 19 + y,
                    [
                        [29, 9 + y], [31, 8 + y, 33, 8 + y, 35, 9 + y], [55, 19 + y],
                        [59, 21 + y, 59, 23 + y, 55, 25 + y], [35, 35 + y], [33, 36 + y, 31, 36 + y, 29, 35 + y],
                        [9, 25 + y], [5, 23 + y, 5, 21 + y, 9, 19 + y],
                    ])
                gradient(face, [0xA7C8FF, 0x6689F8, 0x6275DA][i], [0x678CF8, 0x485AE1, 0x313CB5][i])
            }
        case .people:
            gradient(box(31, 31, 28, 19, 9.5), 0xB79BFF, 0x7551CC)
            gradient(disk(44, 20.5, 8.8), 0xC3A6FF, 0x8B5BDC)
            gradient(box(5.8, 33, 36, 21, 10.5), 0xD2B7FF, 0x9156E2)
            gradient(disk(23.5, 19.4, 10.9), 0xD7BCFF, 0x935CE3)
        case .projects:
            stroke(box(24, 10.5, 16, 10, 3.8), 0x824421, 4.5)
            line([26, 9.3, 38, 9.3], 0xCB8C54, 0.9)
            gradient(box(8, 18, 48, 36, 6.5), 0xA35C2C, 0x713715)
            gradient(box(8, 18, 48, 18, 5.3), 0xC37B3D, 0xA05320)
            line([14, 36, 50, 36], 0x5B2D15, 1.3, 0.36)
            gradient(box(28, 32.5, 8, 5.5, 1.6), 0xFFE9BC, 0xE2A856)
        case .tasks:
            gradient(disk(32, 32, 25.2), 0xFFCB61, 0xFF8129)
            line([19.2, 32.8, 28.2, 41.8, 45.6, 23], 0xD06112, 6.6, 0.26)
            line([19.2, 32, 28.2, 41, 45.6, 22.4], 0xFFFFFF, 5.7)
        case .knowledge:
            gradient(box(12, 7, 40, 50, 6.5), 0xFF878F, 0xC73059)
            gradient(box(15, 46.8, 36, 7.3, 3.65), 0xFFD8D3, 0xFFEFDF)
            solid(box(48, 45, 4.3, 10, 1.4), 0xBE2D50)
            gradient(box(12, 6.8, 40, 39.5, 6.4), 0xFF93A0, 0xED476B)
            line([19.5, 10, 19.5, 43], 0xBC3351, 1.1, 0.26)
            line([26, 17, 43, 17], 0xFFFFFF, 2.6, 0.95)
            line([26, 23, 38, 23], 0xFFFFFF, 2.4, 0.68)
            gradient(polygon([35, 48, 41, 48, 41, 58, 38, 55.8, 35, 58]), 0xFFA45F, 0xFF772F, 0.04)
        }
    }
}
