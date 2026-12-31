import SwiftUI

/// Coordinates are local to the chat pane. The end point is measured from the book itself,
/// so the icons land in the right place after side bar, locale or line count changes.
struct UpdateFlight {
    let size: CGSize
    let seat: CGPoint
    let time: Double
    let progress: Double
    let count: Int
    var motion: AuroraMotion? = nil

    // Mirror the first Metal strand in Aurora.swift, including its implicit radial term,
    // pointer lens and click displacement. Solve along a ray rather than projecting an ellipse.
    func distanceToStrand(angle a: Double, radius r: Double) -> Double {
        var p = SIMD2(cos(a) * r, sin(a) * r)
        if let motion, motion.hand.z > 0.0001 || motion.age < 3 {
            let axes = SIMD2(size.width * 0.423, size.height * 0.383)
            let center = SIMD2(size.width * 0.5, size.height * 0.52)
            let pixel = p * axes + center
            let hand = (SIMD2(motion.hand.x, motion.hand.y) - center) / axes
            let d = p - hand
            let force = motion.hand.z * exp2(-1.45 * 1.86 * 1.86 * (d.x * d.x + d.y * d.y))
            p += (d * 0.58 + SIMD2(d.y, -d.x) * 0.25) * force
            p -= SIMD2(max(-1, min(1, hand.x)), max(-1, min(1, hand.y))) * (0.074 * motion.hand.z)
            let origin = (pixel - SIMD2(motion.origin.x, motion.origin.y)) / axes
            let wave = (hypot(origin.x, origin.y) - 1.48 * motion.age) * 4
            p -= origin * (0.16 * exp2(-1.45 * wave * wave - 2.9 * motion.age))
            p *= 1 - 0.059 * motion.typing
        }
        let rho = hypot(p.x, p.y)
        let angle = atan2(p.y, p.x)
        let u = angle + 0.29 * time + 0.35 * sin(0.42 * time) + 0.32 * (rho - 1)
        let v = 2 * angle - 0.39 * time
        let w = 3 * angle + 0.17 * time
        var radius = 0.967 + 0.028 * cos(0.79 * time) + 0.106 * sin(u)
        radius += 0.102 * sin(v) + 0.074 * cos(w)
        radius += 0.043 * sin(4 * angle + 0.63 * time + sin(u)) + 0.024 * cos(5 * angle - 0.17 * time)
        let y = max(0, min(1, (-sin(angle) - 0.65) / 0.35))
        let limit = 1.108 - 0.098 * y * y * (3 - 2 * y)
        return rho - (limit - 0.09 * log1p(exp((limit - radius) / 0.09)))
    }

    func orbit(_ i: Int) -> (angle: Double, radius: Double) {
        let phase = Double(i) * 2.39996
        let slot = (Double(i) + 0.48 + 0.048 * sin(phase)) / Double(max(1, count))
        let base = 2 * Double.pi * slot - 2.75 - time * 0.132
        let angle = base + 0.036 * sin(2 * base + 0.24 * time)
        if motion.map({ $0.hand.z <= 0.0001 && $0.age >= 3 }) ?? true {
            // Without lens deformation only u varies with radius. Its contribution
            // is a contraction with derivative <= .32 * (.106 + .043). Four
            // iterations locate the root to < 0.000003. Retain subpixel precision
            // instead of snapping each position to the old binary-search grid.
            let u0 = angle + 0.29 * time + 0.35 * sin(0.42 * time)
            let fixed =
                0.967 + 0.028 * cos(0.79 * time)
                + 0.102 * sin(2 * angle - 0.39 * time) + 0.074 * cos(3 * angle + 0.17 * time)
                + 0.024 * cos(5 * angle - 0.17 * time)
            let y = max(0, min(1, (-sin(angle) - 0.65) / 0.35))
            let limit = 1.108 - 0.098 * y * y * (3 - 2 * y)
            let arc = 4 * angle + 0.63 * time
            func strand(_ r: Double) -> Double {
                let u = sin(u0 + 0.32 * (r - 1))
                let value = fixed + 0.106 * u + 0.043 * sin(arc + u)
                return limit - 0.09 * log1p(exp((limit - value) / 0.09))
            }
            var r = 1.0
            for _ in 0..<4 { r = strand(r) }
            return (angle, r)
        }
        var lo = 0.56
        var hi = 1.42
        // Interpolate inside the final bracket to keep high-refresh pointer motion continuous.
        var below = 0.0
        var above = 0.0
        for _ in 0..<11 {
            let mid = (lo + hi) * 0.5
            let value = distanceToStrand(angle: angle, radius: mid)
            if value < 0 {
                lo = mid
                below = value
            } else {
                hi = mid
                above = value
            }
        }
        guard above > below else { return (angle, (lo + hi) * 0.5) }
        return (angle, lo + (hi - lo) * (-below / (above - below)))
    }

    struct Point {
        var center: CGPoint
        var scale: Double
        var alpha: Double
        var intensity: Double
    }

    func point(_ i: Int) -> Point {
        let seed = Double(i) * 2.39996
        let (angle, r) = orbit(i)
        let start = CGPoint(
            x: max(28, min(size.width - 28, size.width * (0.5 + 0.423 * r * cos(angle)))),
            y: max(88, min(size.height - 32, size.height * (0.52 + 0.383 * r * sin(angle)))))
        let depth = 0.5 + 0.5 * cos(seed + 0.83 * sin(time * 0.44 + seed) + 0.53 * angle)
        // Keep the original art size for typical installations. A large import library
        // gets smaller marks instead of silently dropping connectors after the first 20.
        let density = min(1, max(0.35, min(size.width, size.height) / (Double(max(1, count)) * 21)))
        let scale = (0.62 + 0.38 * depth) * density
        let delay = 0.19 * (0.5 + 0.5 * sin(seed + 0.65))
        let t = min(1, max(0, (progress - delay) / 0.74))
        let eased = t * t * (3 - 2 * t)
        let wave = sin(eased * .pi)
        let x = start.x + (seat.x - start.x) * eased
        let y = start.y + (seat.y - start.y) * eased
        let center = CGPoint(
            x: x + (start.y - seat.y) * 0.15 * wave,
            y: y - (start.x - seat.x) * 0.13 * wave - 55 * wave)
        return Point(
            center: center, scale: scale * (1 - 0.87 * eased), alpha: min(1, (1 - t) * 8),
            intensity: 0.5 + 0.5 * sin(1.37 * time + seed))
    }

    static func tooltip(_ p: CGPoint, size: CGSize, width: CGFloat) -> CGPoint {
        let x = min(size.width - width / 2 - 12, max(p.x, width / 2 + 12))
        let y = p.y > size.height * 0.53 ? p.y - 83 : p.y + 83
        return CGPoint(x: x, y: min(max(120, y), size.height - 63))
    }
}

struct UpdateCloud: View {
    let stream: AuroraStream
    let items: [ConnectorUpdate]
    let size: CGSize
    let seat: CGPoint
    let editing: Bool
    var dreaming = false
    var inspect: (String) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.colorScheme) private var scheme
    @Environment(\.controlActiveState) private var activity
    @EnvironmentObject private var app: JarvisStore
    @State private var hover: OrbitHover?

    var body: some View {
        ZStack {
            #if JARVIS_PREVIEW
                still
            #else
                if AuroraGPU.shared != nil {
                    OrbitCanvas(
                        stream: stream, items: items, seat: seat, editing: editing,
                        reduced: reduced || activity == .inactive, dark: scheme == .dark, english: app.english,
                        dreaming: dreaming, inspect: inspect, highlight: { hover = $0 })
                } else {
                    still
                }
            #endif
            if !editing, !dreaming, let hover, let item = items.first(where: { $0.id == hover.id }) {
                UpdateTooltip(item: item, english: app.english)
                    .frame(width: 248)
                    .position(UpdateFlight.tooltip(hover.center, size: size, width: 248))
                    .allowsHitTesting(false).accessibilityHidden(true)
            }
        }
        .frame(width: size.width, height: size.height)
        .allowsHitTesting(!editing && !dreaming)
        .accessibilityHidden(editing || dreaming)
        .onDisappear { stream.inspecting = false }
    }

    // Same geometry and art when compositing a static preview or falling back without Metal.
    @ViewBuilder private var still: some View {
        if !editing {
            let flight = UpdateFlight(size: size, seat: seat, time: 2, progress: 0, count: items.count)
            ForEach(Array(items.enumerated()), id: \.element.id) { i, item in
                let marker = flight.point(i)
                let selected = hover?.id == item.id
                Button {
                    inspect(item.id)
                } label: {
                    UpdateLight(
                        id: item.id, highlighted: selected, intensity: marker.intensity, dark: scheme == .dark
                    )
                    .scaleEffect(selected ? 1 : marker.scale)
                    .frame(width: 36, height: 36).contentShape(Circle())
                }.buttonStyle(.plain)
                    .accessibilityLabel(item.name(app.english))
                    .accessibilityValue(item.summary(app.english) + "  " + item.moment(app.english))
                    .opacity(item.isMuted && !selected ? 0.47 : 1)
                    .onHover { inside in
                        if inside {
                            hover = OrbitHover(id: item.id, center: marker.center)
                        } else if selected {
                            hover = nil
                        }
                    }
                    .position(marker.center)
            }
        }
    }
}

struct UpdateLight: View {
    let id: String
    let highlighted: Bool
    let intensity: Double
    let dark: Bool
    @Environment(\.accessibilityReduceMotion) private var reduced
    var body: some View {
        ZStack {
            UpdateBloom(dark: dark).opacity(highlighted ? 1 : 0.55 + intensity * 0.32)
            UpdateBadge(id: id, dark: dark).equatable()
        }
        .brightness(highlighted ? (dark ? 0.10 : 0.025) : 0)
        .animation(reduced ? nil : .spring(duration: 0.25, bounce: 0.23), value: highlighted)
        .frame(width: 36, height: 36)
        .contentShape(Circle())
    }
}

struct UpdateBloom: View {
    let dark: Bool
    var body: some View {
        Circle().fill(
            .radialGradient(
                colors: [
                    Color.white.opacity(dark ? 0.88 : 0.53), Color.cyan.opacity(dark ? 0.56 : 0.13),
                    Color.indigo.opacity(dark ? 0.15 : 0.035),
                    .clear,
                ],
                center: .center, startRadius: 3, endRadius: 26)
        )
        .frame(width: 52, height: 52)
    }
}

/// Only the surrounding bloom pulses. Keep the logo, stroke and shadow stable.
struct UpdateBadge: View, Equatable {
    let id: String
    let dark: Bool

    var body: some View {
        ZStack {
            Circle()
                .fill(dark ? Color(red: 0.12, green: 0.12, blue: 0.19).opacity(0.58) : Color.white.opacity(0.86))
                .frame(width: 27, height: 27)
                .overlay(
                    Circle().strokeBorder(
                        LinearGradient(
                            colors: [Color.white, Color.white.opacity(0.32), .cyan.opacity(dark ? 0.72 : 0.28)],
                            startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 0.85)
                )
                .shadow(
                    color: dark ? .indigo.opacity(0.40) : Color(red: 0.29, green: 0.44, blue: 0.55).opacity(0.13),
                    radius: 6, y: 2)
            ConnectorLogo(id: id, size: id == "codex" ? 21 : 17)
        }
    }
}

struct UpdateTooltip: View {
    let item: ConnectorUpdate
    let english: Bool
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                ConnectorLogo(id: item.id, size: 21)
                Text(item.name(english)).deskFont(.system(size: 14, weight: .semibold))
                Spacer(minLength: 0)
            }
            Text(item.summary(english)).deskFont(.system(size: 13)).fixedSize(horizontal: false, vertical: true)
            Text(item.moment(english)).foregroundStyle(.secondary).deskFont(.caption)
        }.padding(14)
            .background(.regularMaterial, in: .rect(cornerRadius: 18))
            .background(
                scheme == .dark ? Color(white: 0.17).opacity(0.93) : .white.opacity(0.94), in: .rect(cornerRadius: 18)
            )
            .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(.primary.opacity(0.10)))
            .shadow(color: .black.opacity(0.18), radius: 16, y: 7)
    }
}

/// A stitched spine with two moving leaves. Hinge is the inner edge of the right page.
struct GatheringBook: View {
    let animate: Bool
    @State private var turn = 0.0
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        BookLeaves(turn: animate && !reduced ? turn : 1)
            .task(id: animate) {
                guard animate && !reduced else { return }
                turn = 0
                try? await Task.sleep(for: .milliseconds(520))
                guard !Task.isCancelled else { return }
                withAnimation(.spring(duration: 0.53, bounce: 0.10)) { turn = 1 }
            }
    }
}

struct BookLeaves: View, Animatable {
    var turn: Double
    var animatableData: Double {
        get { turn }
        set { turn = newValue }
    }
    private var binding: some View {
        RoundedRectangle(cornerRadius: 3.0, style: .continuous)
            .fill(
                LinearGradient(
                    colors: [
                        Color(red: 0.32, green: 0.77, blue: 1), Color(red: 0.36, green: 0.37, blue: 0.93),
                        Color(red: 0.57, green: 0.32, blue: 0.95),
                    ],
                    startPoint: .topLeading, endPoint: .bottomTrailing)
            )
            .overlay(RoundedRectangle(cornerRadius: 3.0).strokeBorder(.white.opacity(0.54), lineWidth: 0.65))
            .frame(width: 14, height: 19)
    }
    var body: some View {
        ZStack(alignment: .leading) {
            binding
            RoundedRectangle(cornerRadius: 1.5).fill(Color(white: 0.95)).frame(width: 12, height: 15.5)
            ForEach(0..<3, id: \.self) { i in
                let t = min(1, max(0, turn * 1.32 - Double(i) * 0.10))
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(
                        LinearGradient(
                            colors: [Color(white: 0.72), .white], startPoint: .leading, endPoint: .trailing)
                    )
                    .frame(width: 12, height: 15.5)
                    .overlay(RoundedRectangle(cornerRadius: 1.5).strokeBorder(.indigo.opacity(0.17), lineWidth: 0.55))
                    .rotation3DEffect(
                        .degrees(-171 * (1 - t)), axis: (x: 0, y: 1, z: 0), anchor: .leading, perspective: 0.25)
            }
            binding
                .overlay {
                    HStack(spacing: 0) {
                        Rectangle().fill(.white.opacity(0.42)).frame(width: 0.85).padding(.leading, 3)
                        Spacer()
                        Image(deskIcon: "sparkle").font(.system(size: 7, weight: .bold)).foregroundStyle(.white)
                        Spacer()
                    }.padding(.vertical, 1)
                }
                .rotation3DEffect(
                    .degrees(-177 * (1 - turn)), axis: (x: 0, y: 1, z: 0), anchor: .leading, perspective: 0.28)
        }.offset(x: (1 - turn) * 7)
            .shadow(color: .indigo.opacity(0.28 + 0.36 * sin(.pi * turn)), radius: 2.5 + 5 * sin(.pi * turn))
            .frame(width: 28, height: 26)
            .accessibilityHidden(true)
    }
}

struct RecentUpdateList: View {
    let first: String?
    let english: Bool
    let use: (ConnectorUpdate) -> Void
    @ObservedObject private var hub = ConnectorHub.shared
    private var ordered: [ConnectorUpdate] {
        let apps = hub.homeOrbit
        guard let first, let selected = apps.first(where: { $0.id == first }) else { return apps }
        return [selected] + apps.filter { $0.id != first }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(
                english
                    ? "Connected apps and their latest 24-hour summaries. Add a summary to your draft with +."
                    : "已接入的应用与近 24 小时的摘要。点「＋」可将摘要添加到草稿。"
            )
            .deskFont(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if ordered.isEmpty {
                ContentUnavailableView(english ? "No connected apps" : "暂无已接入的应用", deskIcon: "sparkles")
            } else {
                ScrollViewReader { reader in
                    DeskScrollView {
                        LazyVStack(spacing: 7) {
                            ForEach(ordered) { item in
                                HStack(spacing: 13) {
                                    ConnectorLogo(id: item.id, size: 31)
                                    VStack(alignment: .leading, spacing: 5) {
                                        HStack(spacing: 8) {
                                            Text(item.name(english)).deskFont(.headline)
                                            Spacer()
                                            Text(item.moment(english)).foregroundStyle(.secondary).deskFont(.caption)
                                        }
                                        Text(item.summary(english)).deskFont(.callout).fixedSize(
                                            horizontal: false, vertical: true)
                                    }
                                    if item.hasDigest {
                                        Button {
                                            use(item)
                                        } label: {
                                            Image(deskIcon: "plus").frame(width: 23, height: 23)
                                        }.buttonStyle(.glass).buttonBorderShape(.circle)
                                            .help(english ? "Add this summary to the draft" : "添加这条摘要到草稿")
                                            .accessibilityLabel(
                                                (english ? "Add to draft · " : "添加至草稿 · ") + item.name(english))
                                    }
                                }
                                .padding(13).background(.primary.opacity(0.040), in: .rect(cornerRadius: 16))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 16).strokeBorder(
                                        .indigo.opacity(item.id == first ? 0.4 : 0))
                                )
                                .id(item.id)
                            }
                        }
                    }.deskScrollGutters(24)
                        .onAppear { if let first { reader.scrollTo(first, anchor: .center) } }
                }
            }
        }
    }
}
