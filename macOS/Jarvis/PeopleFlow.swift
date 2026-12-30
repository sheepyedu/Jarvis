import SwiftUI

/// A short, signed tug in map coordinates. Only the existing strands are displaced.
struct PeopleFlowWave {
    let point: CGPoint
    let born: Double
    let strength: Double

    static let lifetime = 1.45
}

/// Hover samples never publish changes to the contact layout. The animation clock
/// consumes a short trail, even after the pointer leaves the map.
final class PeopleFlowInput {
    private var previous: CGPoint?
    private var lastTime = 0.0
    private(set) var waves: [PeopleFlowWave] = []

    func record(_ point: CGPoint, size: CGSize, at now: Double) {
        guard size.width > 0, size.height > 0 else { return }
        let elapsed = now - lastTime
        guard let anchor = previous, elapsed >= 0, elapsed < 0.25 else {
            previous = point
            lastTime = now
            return
        }
        let dx = point.x - anchor.x
        let dy = point.y - anchor.y
        let travel = hypot(dx, dy)
        guard travel >= 2, elapsed >= 0.045 || travel >= 19 else { return }
        previous = point
        lastTime = now
        let vertical = abs(dy) > 0.32 * travel
        let direction = vertical ? (dy > 0 ? 1.0 : -1.0) : (point.y < size.height / 2 ? 1.0 : -1.0)
        let intensity = min(1.0, travel / max(12, elapsed * 490))
        waves.removeAll { now - $0.born >= PeopleFlowWave.lifetime }
        if waves.count == 16 { waves.removeFirst() }
        waves.append(
            PeopleFlowWave(
                point: CGPoint(x: point.x / size.width, y: point.y / size.height),
                born: now, strength: direction * intensity))
    }

    func endStroke() { previous = nil }
    func reset() {
        previous = nil
        waves.removeAll()
    }
}

struct PeopleFlow: View {
    let dark: Bool
    let input: PeopleFlowInput
    var managedVisibility = false
    @EnvironmentObject private var app: JarvisStore
    private var foreground: Bool {
        !managedVisibility || (app.section == .memory && app.memoryCategory == .people)
    }
    @Environment(\.accessibilityReduceMotion) private var reduce
    @Environment(\.controlActiveState) private var activity
    @Environment(\.scenePhase) private var scene

    var body: some View {
        #if JARVIS_PREVIEW
            PeopleFlowBackdrop(dark: dark, time: 1.2, waves: [])
        #else
            let paused = !foreground || reduce || activity == .inactive || scene != .active
            TimelineView(.animation(minimumInterval: 1.0 / 30, paused: paused)) { frame in
                let time = frame.date.timeIntervalSinceReferenceDate
                PeopleFlowBackdrop(dark: dark, time: reduce ? 1.2 : time, waves: reduce ? [] : input.waves)
            }
        #endif
    }
}

/// The static wash is independent of the frame clock. The canvas draws two ribbons
/// in the corners, leaving the center free for names and relationship lines.
struct PeopleFlowBackdrop: View {
    let dark: Bool
    let time: Double
    let waves: [PeopleFlowWave]

    var body: some View {
        ZStack {
            PeopleWash(dark: dark).equatable()
            Canvas(rendersAsynchronously: true) { ctx, size in
                guard size.width > 0, size.height > 0 else { return }
                let bends = PeopleRibbon.bends(size: size, time: time, waves: waves)
                for top in [true, false] {
                    let ribbon = PeopleRibbon(size: size, time: time, top: top, bends: bends)
                    let blue = dark ? PeopleInk.sky : Color(red: 0.10, green: 0.51, blue: 0.94)
                    let violet = dark ? PeopleInk.iris : Color(red: 0.41, green: 0.35, blue: 0.89)
                    let stops: [Gradient.Stop] = [
                        .init(color: blue.opacity(0), location: 0),
                        .init(color: violet.opacity(0.28), location: 0.32),
                        .init(color: blue.opacity(0.88), location: 0.64),
                        .init(color: violet, location: 0.91),
                        .init(color: violet.opacity(0.68), location: 1),
                    ]
                    let shade = GraphicsContext.Shading.linearGradient(
                        Gradient(stops: stops), startPoint: CGPoint(x: size.width * (top ? 0.08 : 0.92), y: 0),
                        endPoint: CGPoint(x: top ? size.width : 0, y: 0))
                    for line in 0...24 {
                        let t = Double(line) / 12 - 1
                        var layer = ctx
                        let silk = 0.68 + 0.32 * cos(8.4 * t + time * 0.49)
                        layer.opacity = (dark ? 0.21 : 0.15) * silk
                        let path = ribbon.path(strand: t)
                        layer.stroke(path, with: shade, lineWidth: line.isMultiple(of: 8) ? 0.93 : 0.61)
                    }
                }
            }
        }
    }
}

/// Share the time-dependent curve and pointer falloff across all 25 fibers.
/// At every column a quadratic in strand number controls twist and spacing.
/// Adjacent cubic Béziers share tangents, including at the cursor's closest point.
struct PeopleRibbon {
    struct Bend {
        let x, y, amplitude, radius: Double
    }
    static func bends(size: CGSize, time: Double, waves: [PeopleFlowWave]) -> [Bend] {
        guard let latest = waves.last, time - latest.born < PeopleFlowWave.lifetime else { return [] }
        let radius = min(205, max(135, size.height * 0.36))
        return waves.compactMap { wave in
            let age = time - wave.born
            guard age >= 0, age < PeopleFlowWave.lifetime else { return nil }
            let attack = 1 - exp(-30 * age)
            let envelope = attack * exp(-4.25 * age) * cos(8.0 * age)
            return Bend(
                x: wave.point.x * size.width, y: wave.point.y * size.height,
                amplitude: wave.strength * envelope, radius: radius)
        }
    }

    struct Column {
        let baseline: Double
        let spread: Double
        let bow: Double

        func y(_ strand: Double) -> Double {
            baseline + strand * spread + (1 - strand * strand) * bow
        }
    }
    let columns: [Column]
    let step: Double

    init(size: CGSize, time: Double, top: Bool, bends: [Bend]) {
        let count = 24
        let width = size.width
        let height = size.height
        let dx = width / Double(count)
        step = dx
        let phase = time * (top ? 0.36 : -0.32) + (top ? 0 : 1.47)
        var samples: [Column] = []
        samples.reserveCapacity(count + 3)
        for i in -1...count + 1 {
            let x = Double(i) * dx
            let u = (top ? x : width - x) / width
            let edge = u * u * u
            let drift = 0.075 * sin(7.4 * u - phase + 1.8) + 0.029 * cos(12 * u + phase * 0.69 - 1.1)
            let base = (0.10 + drift + 0.185 * edge * edge) * height
            let y = top ? base : height - base
            let twist = 0.089 * sin(7.1 * u + phase * 0.80 - 1.12) + 0.121 * edge * edge
            let bow = height * 0.045 * cos(9.3 * u - phase * 0.95 + 0.48)
            var pull = 0.0
            for wave in bends {
                let ds = (x - wave.x) / wave.radius
                if abs(ds) >= 1 { continue }
                let dt = (y - wave.y) / wave.radius
                let falloff = max(0, 1 - ds * ds - dt * dt)
                pull += wave.amplitude * falloff * falloff * falloff
            }
            let deflection = 36 * pull / sqrt(1 + 0.57 * pull * pull)
            samples.append(Column(baseline: y + deflection, spread: height * twist, bow: bow + deflection * 0.19))
        }
        columns = samples
    }

    func path(strand: Double) -> Path {
        var path = Path()
        var previous = columns[0].y(strand)
        var current = columns[1].y(strand)
        var next = columns[2].y(strand)
        path.move(to: CGPoint(x: 0, y: current))
        for i in 3..<columns.count {
            let end = Double(i - 2) * step
            let after = columns[i].y(strand)
            path.addCurve(
                to: CGPoint(x: end, y: next),
                control1: CGPoint(x: end - 2 * step / 3, y: current + (next - previous) / 6),
                control2: CGPoint(x: end - step / 3, y: next - (after - current) / 6))
            previous = current
            current = next
            next = after
        }
        return path
    }
}

private struct PeopleWash: View, Equatable {
    let dark: Bool
    var body: some View {
        Canvas { ctx, size in
            let w = size.width
            let h = size.height
            let stage = Path(CGRect(origin: .zero, size: size))
            let paper =
                dark ? Color(red: 0.099, green: 0.100, blue: 0.117) : Color(red: 0.988, green: 0.987, blue: 0.997)
            ctx.fill(stage, with: .color(paper))
            // Render the stationary grid once, outside the animated ribbon pass.
            var dots = Path()
            for x in stride(from: CGFloat(9), to: w, by: 18) {
                for y in stride(from: CGFloat(9), to: h, by: 18) {
                    dots.addEllipse(in: CGRect(x: x, y: y, width: 1.4, height: 1.4))
                }
            }
            ctx.fill(dots, with: .color(PeopleInk.haze.opacity(dark ? 0.22 : 0.52)))
            let sky = PeopleInk.sky
            let violet = PeopleInk.iris
            let wash: [(CGPoint, Color, CGFloat)] = [
                (CGPoint(x: w * 0.08, y: h * 0.88), sky, h * 0.54),
                (CGPoint(x: w * 0.96, y: h * 0.12), violet, h * 0.58),
                (CGPoint(x: w * 0.5, y: h * 0.5), PeopleInk.haze, min(w, h) * 0.21),
            ]
            for (point, color, radius) in wash {
                let light = Gradient(colors: [color.opacity(dark ? 0.08 : 0.11), color.opacity(0)])
                ctx.fill(stage, with: .radialGradient(light, center: point, startRadius: 0, endRadius: radius))
            }
        }
    }
}
