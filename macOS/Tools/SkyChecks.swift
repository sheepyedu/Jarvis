import SwiftUI

enum SkyChecks {
    @MainActor static func run(_ out: URL) throws {
        let utc = TimeZone(secondsFromGMT: 0)!
        let beijing = TimeZone(secondsFromGMT: 8 * 3600)!
        for (minute, expected) in [
            (0, ReviewSky.night), (299, .night), (300, .dawn), (479, .dawn), (480, .day),
            (1019, .day), (1020, .dusk), (1139, .dusk), (1140, .night), (1439, .night),
        ] {
            let date = Date(timeIntervalSince1970: Double(minute * 60))
            precondition(ReviewSky(at: date, timeZone: utc) == expected)
            precondition(ReviewSky(at: date.addingTimeInterval(-8 * 3600), timeZone: beijing) == expected)
        }
        let size = CGSize(width: 218, height: 46)
        var points = [CGPoint](repeating: .zero, count: BriefingWave.count)
        precondition(points.count == 87)
        for compact in [true, false] {
            let last = compact ? 10 : 21
            for t in [0.0, 1.65, 32.475, 1_300_000_000.04] {
                for i in 0...last {
                    let v = Double(i) / Double(last)
                    let phase = v * .pi
                    BriefingWave.fill(&points, at: t, strand: v, compact: compact, size: size)
                    for (j, point) in points.enumerated() {
                        let x = Double(j) / 86
                        let tilt = 0.08 * cos(x * 5.7 + phase + t)
                        let crest = sin(6.1 * x - t * 0.33 + 0.35 * phase)
                        let ripple = 0.085 * cos(14.6 * x + t - 1.15 * phase)
                        let band = (v - 0.5) * (0.33 + 0.2 * sin(9.9 * x + t))
                        let y =
                            compact
                            ? 0.66 + 0.2 * crest + tilt + band + ripple
                            : 0.5 - 0.18 * crest + tilt + band + 0.48 * ripple
                        precondition(point.x == x * size.width && abs(point.y - y * size.height) < 0.00001)
                    }
                }
            }
        }
        let hours = [6, 12, 18, 22]
        let art = VStack(spacing: 0) {
            ForEach(hours, id: \.self) { hour in
                HStack(spacing: 0) {
                    ForEach([false, true], id: \.self) { dark in
                        let date = Date(timeIntervalSince1970: Double(hour * 3600))
                        let phase = ReviewSky(at: date, timeZone: utc)
                        HStack(spacing: 0) {
                            Text(String(format: "%02d:00", hour)).font(.headline.monospacedDigit())
                                .foregroundStyle(.secondary).frame(width: 70)
                            ReviewLandscape(sky: phase, dark: dark).frame(width: 320, height: 88)
                            ReviewLandscape(sky: phase, dark: dark).frame(width: 90, height: 88)
                        }.padding(.vertical, 4).padding(.trailing, 10)
                            .background(dark ? Color(white: 0.187) : .white)
                            .environment(\.colorScheme, dark ? .dark : .light)
                    }
                }
            }
        }
        let render = ImageRenderer(content: art)
        render.scale = 2
        guard let cg = render.cgImage,
            let data = NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:])
        else { throw CocoaError(.fileWriteUnknown) }
        precondition(cg.width == 1960 && cg.height == 768)
        try data.write(to: out.appendingPathComponent("sky-scenes.png"))
        print("Briefing passed wave parity, local clock boundaries, time zones and 16 light/dark wide/narrow scenes")
    }
}
