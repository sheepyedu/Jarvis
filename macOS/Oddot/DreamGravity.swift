import SwiftUI

/// The first pass uses the same home badges and display clock. Never copy
/// connector records (including summaries) just to repeat the artwork.
extension UpdateFlight {
    static let dreamCount = 20
    struct Infall {
        let center: CGPoint
        let transform: CGAffineTransform
        let alpha: Double
        let drift: Double
        let axis: Double
        let radius: Double
        let shadow: Double
        let scale: Double

        // Each flake starts at its own texel patch. The leading edge lets go
        // first, then angular velocity increases as the orbit contracts.
        func mote(_ index: Int) -> (point: CGPoint, size: Double, alpha: Double, spin: Double) {
            let x = Double(index % 8) * 4 - 14
            let y = Double(index / 8) * 4 - 14
            let seed = Double(index) * 2.39996323
            let jitter = sin(17.13 * seed)
            let delay = 0.2 + 0.008 * (x * cos(axis) + y * sin(axis)) + 0.054 * jitter
            let age = min(1, max(0, (drift - delay) / (0.75 - delay * 0.48)))
            let arc = age * (2 - age)
            let fan = sin(age * .pi)
            let a = axis + age * age * (1.06 + 0.4 * jitter) + 0.17 * fan * cos(seed)
            let r = radius + (shadow * 0.81 - radius) * arc + fan * 8 * sin(seed)
            let px = r * cos(a) - radius * cos(axis) + x * scale * (1 - arc)
            let py = r * sin(a) - radius * sin(axis) + y * scale * (1 - arc)
            let fade = min(1, max(0, (r / shadow - 0.97) * 5))
            return (
                CGPoint(x: 30 + px, y: 30 + py), scale * (1 - 0.84 * arc),
                (1 - alpha) * fade, age * (2 + 3 * jitter)
            )
        }
    }

    func infall(_ slot: Int) -> Infall {
        let i = Double(slot)
        let u = (time / 15.5 + i / Double(Self.dreamCount)).truncatingRemainder(dividingBy: 1)
        let angle = i * 2.39996323 + time * 0.086 + 1.65 * u - 1.50 * log(1 - 0.968 * u)
        let diameter = min(size.width, size.height)
        let shadow = min(23, max(9, diameter / 42)) * 2.598
        let dx = 0.423 * size.width * cos(angle)
        let dy = 0.383 * size.height * sin(angle)
        let reach = hypot(dx, dy)
        let r = pow(1 - u, 0.61)
        let offset = AuroraFrame.drift(time, size)
        let origin = CGPoint(x: size.width * 0.5 + offset.x, y: size.height * 0.52 + offset.y)
        let radius = shadow * 0.70 + (reach - shadow * 0.70) * r
        let axis = atan2(dy, dx)
        let p = CGPoint(x: origin.x + radius * cos(axis), y: origin.y + radius * sin(axis))
        let depth = 0.5 + 0.5 * cos(i * 2.39996 + 0.83 * sin(time * 0.44 + i) + 0.53 * angle)
        let scale = 0.62 + 0.38 * depth
        let tide = max(0, (u - 0.85) / 0.15)
        let mix = min(1, tide * 6)
        let alpha = min(1, u * 25) * (1 - mix * mix * (3 - 2 * mix))
        return Infall(
            center: p, transform: CGAffineTransform(scaleX: scale, y: scale),
            alpha: alpha, drift: tide, axis: axis, radius: radius, shadow: shadow, scale: scale)
    }
}
