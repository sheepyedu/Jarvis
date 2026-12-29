import SwiftUI

/// The dream animation cuts its disc into an 8 × 8 grid of four-point patches.
struct OrbitBadgeSize: Equatable {
    let logo, codex, disc, halo: CGFloat
    static let home = Self(logo: 28, codex: 31, disc: 40, halo: 45)
    static let dream = Self(logo: 17, codex: 21, disc: 28, halo: 33)
}

/// Coordinates are local to the chat pane. The end point is measured from the book itself,
/// so the icons land in the right place after side bar, locale or line count changes.
struct UpdateFlight {
    let size: CGSize
    let seat: CGPoint
    let time: Double
    let progress: Double
    let count: Int
    static let hitDiameter: CGFloat = 48

    static func titleWidth(in size: CGSize) -> CGFloat {
        min(410, max(310, size.width * 0.44))
    }

    // Mirror the first Metal strand in Aurora.swift, including its implicit radial term.
    func distanceToStrand(angle: Double, radius rho: Double) -> Double {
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
        // Only u varies with radius. Its derivative is bounded by .32 * (.106 + .043).
        // Four iterations locate the root to within 0.000003.
        let u0 = angle + 0.29 * time + 0.35 * sin(0.42 * time)
        let fixed =
            0.967 + 0.028 * cos(0.79 * time)
            + 0.102 * sin(2 * angle - 0.39 * time) + 0.074 * cos(3 * angle + 0.17 * time)
            + 0.024 * cos(5 * angle - 0.17 * time)
        let y = max(0, min(1, (-sin(angle) - 0.65) / 0.35))
        let limit = 1.108 - 0.098 * y * y * (3 - 2 * y)
        let arc = 4 * angle + 0.63 * time
        var r = 1.0
        for _ in 0..<4 {
            let u = sin(u0 + 0.32 * (r - 1))
            let value = fixed + 0.106 * u + 0.043 * sin(arc + u)
            r = limit - 0.09 * log1p(exp((limit - value) / 0.09))
        }
        return (angle, r)
    }

    struct Point {
        var center: CGPoint
        var scale: Double
        var alpha: Double
        var intensity: Double
        var hitDiameter: CGFloat
        var focusScale: CGFloat { hitDiameter / UpdateFlight.hitDiameter }
        var hitRect: CGRect {
            CGRect(x: center.x - hitDiameter / 2, y: center.y - hitDiameter / 2, width: hitDiameter, height: hitDiameter)
        }
    }

    private typealias Anchor = (center: CGPoint, angle: Double)
    private func anchor(_ i: Int) -> Anchor {
        let (angle, r) = orbit(i)
        // At the deepest troughs on a narrow pane, keep the greeting and composer clear.
        let dx = size.width * 0.423 * r * cos(angle)
        let dy = size.height * 0.383 * r * sin(angle)
        let x = abs(dx) / (Self.titleWidth(in: size) / 2 + 30)
        var fit = min(1, max(x, abs(dy) / 96))
        if dy < 0 {
            // Round the upper corners of the reserved area around the fixed print.
            let y = -dy / (min(155, size.height * 0.213) + 46)
            fit = min(fit, sqrt(hypot(x * x, y * y)))
        }
        guard fit > 0 else { return (.zero, angle) }
        let center = CGPoint(
            x: max(30, min(size.width - 30, size.width * 0.5 + dx / fit)),
            y: max(92, min(size.height - 32, size.height * 0.52 + dy / fit)))
        return (center, angle)
    }

    // Solve each position once per display frame, including the wrap between last and first.
    func points() -> [Point] {
        let anchors = (0..<count).map(anchor)
        return anchors.indices.map { i in point(i, using: { anchors[$0] }) }
    }

    func point(_ i: Int) -> Point { point(i, using: anchor) }

    private func point(_ i: Int, using position: (Int) -> Anchor) -> Point {
        let seed = Double(i) * 2.39996
        let (start, angle) = position(i)
        // Reserve room for the full hover state. Only tightly spaced neighbours shrink.
        var diameter = Self.hitDiameter
        if count > 1 {
            for index in [(i + count - 1) % count, (i + 1) % count] {
                let other = position(index).center
                diameter = min(diameter, hypot(start.x - other.x, start.y - other.y))
            }
        }
        let depth = 0.5 + 0.5 * cos(seed + 0.83 * sin(time * 0.44 + seed) + 0.53 * angle)
        let scale = (0.82 + 0.18 * depth) * diameter / Self.hitDiameter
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
            intensity: 0.5 + 0.5 * sin(1.37 * time + seed), hitDiameter: diameter)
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
    @EnvironmentObject private var app: OddotStore
    @State private var hover: OrbitHover?

    var body: some View {
        ZStack {
            #if ODDOT_PREVIEW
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
        .disabled(editing || dreaming)
        .allowsHitTesting(!editing && !dreaming)
        .accessibilityHidden(editing || dreaming)
        .onDisappear { stream.inspecting = false }
    }

    // Same geometry and art when compositing a static preview or falling back without Metal.
    @ViewBuilder private var still: some View {
        if !editing {
            let flight = UpdateFlight(size: size, seat: seat, time: 2, progress: 0, count: items.count)
            let points = flight.points()
            ForEach(Array(items.enumerated()), id: \.element.id) { i, item in
                let marker = points[i]
                let selected = !dreaming && hover?.id == item.id
                Button {
                    inspect(item.id)
                } label: {
                    UpdateLight(
                        id: item.id, highlighted: selected, intensity: marker.intensity, dark: scheme == .dark,
                        size: dreaming ? .dream : .home
                    )
                    .scaleEffect(selected ? marker.focusScale : marker.scale)
                    .frame(width: marker.hitDiameter, height: marker.hitDiameter).contentShape(Circle())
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
    let size: OrbitBadgeSize
    @Environment(\.accessibilityReduceMotion) private var reduced
    var body: some View {
        ZStack {
            UpdateBloom(dark: dark, size: size).opacity(highlighted ? 1 : 0.55 + intensity * 0.32)
            UpdateBadge(id: id, dark: dark, size: size).equatable()
        }
        .brightness(highlighted ? (dark ? 0.10 : 0.025) : 0)
        .animation(reduced ? nil : .spring(duration: 0.25, bounce: 0.23), value: highlighted)
        .frame(width: UpdateFlight.hitDiameter, height: UpdateFlight.hitDiameter)
    }
}

struct UpdateBloom: View {
    let dark: Bool
    let size: OrbitBadgeSize
    var body: some View {
        Circle()
            .trim(from: 0.04, to: 0.80)
            .stroke(dark ? Aizuri.celadon : Aizuri.azurite, lineWidth: 1.1)
            .frame(width: size.halo, height: size.halo)
    }
}

/// Only the outer arc pulses. Keep the printed badge stable.
struct UpdateBadge: View, Equatable {
    let id: String
    let dark: Bool
    let size: OrbitBadgeSize

    var body: some View {
        ZStack {
            Circle().fill(dark ? Aizuri.indigo : Aizuri.washi)
                .frame(width: size.disc, height: size.disc)
                .overlay(Circle().strokeBorder(Aizuri.celadon, lineWidth: 0.85))
            ConnectorLogo(id: id, size: id == "codex" ? size.codex : size.logo)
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
                Text(item.name(english)).font(.system(size: 14, weight: .semibold))
                Spacer(minLength: 0)
            }
            Text(item.summary(english)).font(.system(size: 13)).fixedSize(horizontal: false, vertical: true)
            Text(item.moment(english)).foregroundStyle(.secondary).font(.caption)
        }.padding(14)
            .foregroundStyle(Aizuri.ink)
            .printSurface(edge: Aizuri.outline)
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
            .fill(Aizuri.azurite)
            .overlay(RoundedRectangle(cornerRadius: 3.0).strokeBorder(Aizuri.celadon, lineWidth: 0.65))
            .frame(width: 14, height: 19)
    }
    var body: some View {
        ZStack(alignment: .leading) {
            binding
            RoundedRectangle(cornerRadius: 1.5).fill(Aizuri.washi).frame(width: 12, height: 15.5)
            ForEach(0..<3, id: \.self) { i in
                let t = min(1, max(0, turn * 1.32 - Double(i) * 0.10))
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(
                        LinearGradient(
                            colors: [Aizuri.pale, Aizuri.washi], startPoint: .leading, endPoint: .trailing)
                    )
                    .frame(width: 12, height: 15.5)
                    .overlay(RoundedRectangle(cornerRadius: 1.5).strokeBorder(Aizuri.azurite.opacity(0.25), lineWidth: 0.55))
                    .rotation3DEffect(
                        .degrees(-171 * (1 - t)), axis: (x: 0, y: 1, z: 0), anchor: .leading, perspective: 0.25)
            }
            binding
                .overlay {
                    HStack(spacing: 0) {
                        Rectangle().fill(Aizuri.washi.opacity(0.62)).frame(width: 0.85).padding(.leading, 3)
                        Spacer()
                        Image(systemName: "bookmark.fill").font(.system(size: 6)).foregroundStyle(Aizuri.washi)
                        Spacer()
                    }.padding(.vertical, 1)
                }
                .rotation3DEffect(
                    .degrees(-177 * (1 - turn)), axis: (x: 0, y: 1, z: 0), anchor: .leading, perspective: 0.28)
        }.offset(x: (1 - turn) * 7)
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
            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if ordered.isEmpty {
                ContentUnavailableView(english ? "No connected apps" : "暂无已接入的应用", systemImage: "sparkles")
            } else {
                ScrollViewReader { reader in
                    ScrollView {
                        LazyVStack(spacing: 7) {
                            ForEach(ordered) { item in
                                HStack(spacing: 13) {
                                    ConnectorLogo(id: item.id, size: 31)
                                    VStack(alignment: .leading, spacing: 5) {
                                        HStack(spacing: 8) {
                                            Text(item.name(english)).font(.headline)
                                            Spacer()
                                            Text(item.moment(english)).foregroundStyle(.secondary).font(.caption)
                                        }
                                        Text(item.summary(english)).font(.callout).fixedSize(
                                            horizontal: false, vertical: true)
                                    }
                                    if item.hasDigest {
                                        Button {
                                            use(item)
                                        } label: {
                                            Image(systemName: "plus").frame(width: 23, height: 23)
                                        }.buttonStyle(.bordered).buttonBorderShape(.circle)
                                            .help(english ? "Add this summary to the draft" : "添加这条摘要到草稿")
                                            .accessibilityLabel(
                                                (english ? "Add to draft · " : "添加至草稿 · ") + item.name(english))
                                    }
                                }
                                .padding(13).printSurface(Aizuri.field)
                                .overlay(
                                    RoundedRectangle(cornerRadius: 16).strokeBorder(
                                        Aizuri.accent.opacity(item.id == first ? 0.4 : 0))
                                )
                                .id(item.id)
                            }
                        }
                    }.onAppear { if let first { reader.scrollTo(first, anchor: .center) } }
                }
            }
        }
    }
}
