import SwiftUI

enum PeopleInk {
    static let graphite = Color(red: 0.34, green: 0.36, blue: 0.42)
    static let iris = Color(red: 0.61, green: 0.56, blue: 1.0)
    static let sky = Color(red: 0.38, green: 0.75, blue: 1.0)
    static let haze = Color(red: 0.81, green: 0.80, blue: 1.0)
}

struct ActivityTag: View {
    @EnvironmentObject private var app: JarvisStore
    let activity: PeopleActivity
    private var icon: String {
        switch activity {
        case .manual: return "slider.horizontal.3"
        case .cached, .chat, .baseline, .sample: return "bubble.left"
        case .unknown: return "questionmark.circle"
        }
    }
    var body: some View {
        Label(activity.label(app.english), systemImage: icon)
            .font(.caption.weight(.medium)).monospacedDigit().foregroundStyle(.secondary)
            .lineLimit(1).minimumScaleFactor(0.83).fixedSize(horizontal: true, vertical: false)
            .padding(.horizontal, 8).padding(.vertical, 4)
            .background(MemoryStyle.purple.opacity(0.10), in: .rect(cornerRadius: 6))
            .help(activity.basis(app.english))
    }
}

/// Angular spacing keeps even ten equally active contacts apart. Fit a single
/// radial scale to all bearings so clipping cannot invert the order of activity.
/// Geometry only, never contact records. Reuse the expensive point packing
/// across unrelated application state updates, including focus changes.
private final class ContactLayoutCache {
    private var saved: (CGSize, [Double?], CGFloat, ContactLayout)?
    func get(size: CGSize, scores: [Double?], zoom: CGFloat) -> ContactLayout {
        if let saved, saved.0 == size, saved.1 == scores, saved.2 == zoom { return saved.3 }
        let layout = ContactLayout(size:size, scores:scores, zoom:zoom)
        saved = (size, scores, zoom, layout)
        return layout
    }
}

struct ContactLayout {
    let size: CGSize
    let diameter: CGFloat
    let center: CGPoint
    let positions: [CGPoint]

    static func captionWidth(_ diameter: CGFloat) -> CGFloat { min(78, diameter + 8) }

    init(size: CGSize, scores: [Double?], zoom: CGFloat) {
        if scores.count > 10 {
            let (canvas, diameter, points) = Self.cloud(in: size, scores: scores, zoom: zoom)
            self.size = canvas
            self.diameter = diameter
            center = CGPoint(x: canvas.width / 2, y: canvas.height / 2)
            positions = points
            return
        }
        self.size = size
        let count = max(1, scores.count)
        let c = CGPoint(x: size.width / 2, y: size.height / 2)
        center = c
        let short = min(size.width, size.height)
        let spacing = CGFloat.pi * 2 / CGFloat(count)
        let scale = min(1, sqrt(6 / CGFloat(count)))
        let base = min(80, max(38, short * 0.132 * scale))
        let d = base * pow(zoom, 0.28)
        diameter = d
        let initial: CGFloat
        switch count {
        case 1: initial = -18
        case 2: initial = -155
        case 3: initial = -143
        case 4: initial = -132
        case 5: initial = -149
        default: initial = -165
        }

        let vectors = scores.indices.map { i -> CGPoint in
            let angle = initial * .pi / 180 + CGFloat(i) * spacing
            return CGPoint(x: cos(angle), y: sin(angle))
        }
        // Reserve space for the caption below each portrait even if its image
        // is still loading. Photo availability must never shift the map.
        let halfLabel = Self.captionWidth(d) / 2
        let room = vectors.map { p -> CGFloat in
            let width = c.x - halfLabel - 12
            let height = c.y - d / 2 - 30
            let limit = min(width / max(0.001, abs(p.x)), height / max(0.001, abs(p.y)))
            guard p.y > 0 else { return limit }
            // The two controls occupy just the bottom corners. Clip rays to
            // those rectangles rather than dropping a full row of usable space.
            let cornerX = (c.x - (p.x < 0 ? 46 : 98) - halfLabel) / max(0.001, abs(p.x))
            let cornerY = (c.y - 64 - d / 2) / p.y
            return min(limit, max(cornerX, cornerY))
        }
        let clearance = d / 2 + hypot(halfLabel, d / 2 + 20) + 3
        let nearest = max(47 + hypot(halfLabel, d / 2 + 20), clearance / (2 * sin(.pi / CGFloat(max(2, count)))))
        let inner = min(max(nearest, short * 0.203 * zoom), (room.min() ?? short) - 6)
        let weights = scores.map { CGFloat(1 - ($0 ?? 0)) }
        let available = zip(room, weights).map { limit, weight in (limit - inner) / max(0.001, weight) }
        let fraction = min(1, 0.89 + 0.29 * (zoom - 1))
        let span = min(max(0, short * 0.60 - inner), available.min() ?? short) * fraction
        positions = zip(vectors, weights).map { vector, strength in
            let r = inner + span * strength
            return CGPoint(x: c.x + vector.x * r, y: c.y + vector.y * r)
        }
    }

    /// Stable blue-noise-like candidate cloud. Test neighboring buckets only.
    /// The outer viewport can scroll if labels cannot fit at a useful size.
    private static func cloud(in viewport: CGSize, scores: [Double?], zoom: CGFloat)
        -> (CGSize, CGFloat, [CGPoint])
    {
        let count = scores.count
        let area = max(1, viewport.width * viewport.height)
        let base = max(31, min(64, sqrt(area / CGFloat(count)) * 0.43 - 4))
        let d = base * sqrt(zoom)
        let sx = captionWidth(d) + 7
        let sy = d + 27
        let need = sqrt((CGFloat(count) + 6) * sx * sy * 1.85)
        let ratio = sqrt(max(1, min(2.3, viewport.width / max(1, viewport.height))))
        var w = max(320, max(viewport.width, need * ratio) * zoom)
        var h = max(300, max(viewport.height, need / ratio) * zoom)
        var slots = [(location: CGPoint, distance: CGFloat)]()
        let aim = count + max(3, count / 4)
        for _ in 0..<12 {
            slots.removeAll(keepingCapacity: true)
            let center = CGPoint(x: w / 2, y: h / 2)
            let stride = Int(w / sx) + 4
            var bins = [Int: CGPoint]()
            let caption = captionWidth(d) / 2
            for i in 1...(count * 45) {
                let u = (CGFloat(i) * 0.7548776662466927).truncatingRemainder(dividingBy: 1)
                let v = (CGFloat(i) * 0.5698402909980532).truncatingRemainder(dividingBy: 1)
                let p = CGPoint(x: caption + 10 + u * (w - caption * 2 - 20), y: d / 2 + 9 + v * (h - d - 42))
                let radius = hypot(p.x - center.x, p.y - center.y)
                guard radius > 49 + hypot(caption, d / 2 + 20) else { continue }
                if p.y + d / 2 + 22 > h - 48 && (p.x - caption < 48 || p.x + caption > w - 104) { continue }
                let key = Int(p.y / sy) * stride + Int(p.x / sx)
                var occupied = false
                neighbors: for dy in -1...1 {
                    for dx in -1...1 {
                        if let q = bins[key + dy * stride + dx], abs(q.x - p.x) < sx && abs(q.y - p.y) < sy {
                            occupied = true
                            break neighbors
                        }
                    }
                }
                if !occupied {
                    slots.append((p, radius))
                    bins[key] = p
                    if slots.count >= aim { break }
                }
            }
            if slots.count >= count { break }
            w *= 1.12
            h *= 1.12
        }
        if slots.count < count {
            // A fully bounded grid is the deterministic fallback for extreme shapes.
            let columns = max(1, Int(sqrt(CGFloat(count))))
            w = CGFloat(columns + 1) * sx
            h = CGFloat((count + columns - 1) / columns + 1) * sy + 300
            slots = (0..<count).map { i in
                let y = CGFloat(i / columns + 1) * sy
                let p = CGPoint(x: CGFloat(i % columns + 1) * sx, y: y + (y >= (h - 300) / 2 ? 300 : 0))
                return (p, hypot(p.x - w / 2, p.y - h / 2))
            }
        }
        slots.sort { $0.distance < $1.distance }
        let order = scores.indices.sorted {
            let l = scores[$0] ?? -1
            let r = scores[$1] ?? -1
            return l == r ? $0 < $1 : l > r
        }
        var result = Array(repeating: CGPoint.zero, count: count)
        for (rank, index) in order.enumerated() {
            let score = min(1, max(0, scores[index] ?? 0))
            let skip = Int((1 - score) * Double(slots.count - count))
            result[index] = slots[rank + skip].location
        }
        return (CGSize(width: w, height: h), d, result)
    }

    struct Target: Equatable {
        let index: Int
        let inside: Bool
    }

    /// A narrow exit margin prevents a trembling pointer from repeatedly
    /// triggering waves at the boundary. Hover never participates in layout.
    func target(at p: CGPoint, previous: Target?) -> Target? {
        var best: Target?
        var nearest = CGFloat.infinity
        let margin = min(27, diameter * 0.40)
        let extent = diameter / 2 + margin + 5
        for (i, center) in positions.enumerated() {
            let dx = p.x - center.x
            let dy = p.y - center.y
            // Most events are over empty space. Preserve round hit areas and edge hysteresis.
            guard abs(dx) <= extent, abs(dy) <= extent else { continue }
            let distance = hypot(dx, dy)
            let current = previous?.index == i
            let gap = distance - diameter / 2
            guard gap <= margin + (current ? 5 : 0) else { continue }
            let inside = gap <= (current && previous?.inside == true ? 2 : 0)
            let priority = distance - (current ? 3 : 0)
            if priority < nearest {
                nearest = priority
                best = Target(index: i, inside: inside)
            }
        }
        return best
    }
}

/// The on-screen count and the map scale move together. All contacts stay searchable.
enum PeopleZoom {
    static let levels = [100, 90, 80, 70, 60, 50, 40, 30, 20]
    static let defaultStep = 5
    static func scale(_ step: Int) -> CGFloat {
        let offset = CGFloat(step - defaultStep)
        return 1 + offset * (offset < 0 ? 0.044 : 0.126)
    }
    static func nearest(_ zoom: CGFloat) -> Int {
        levels.indices.min { abs(scale($0) - zoom) < abs(scale($1) - zoom) } ?? defaultStep
    }
}

struct PeopleMap: View {
    @EnvironmentObject var app: JarvisStore
    @Environment(\.accessibilityReduceMotion) private var reduce
    @Environment(\.colorScheme) private var scheme
    @Environment(\.peopleCounts) private var counts
    let rows: [MemoryRecord]
    let selected: UUID?
    let select: (UUID?) -> Void
    var preview = false
    var managedVisibility = false
    @State private var layouts = ContactLayoutCache()
    @State private var feedback = PeopleFeedback()
    @State private var flow = PeopleFlowInput()
    @State private var step = PeopleZoom.defaultStep
    private var zoom: CGFloat { PeopleZoom.scale(step) }
    private var visible: [MemoryRecord] { Array(rows.prefix(PeopleZoom.levels[step])) }
    @GestureState private var transient: CGFloat = 1
    @State private var help = false
    @State private var editingPerson: MemoryRecord?
    @State private var removingPerson: MemoryRecord?
    private var dark: Bool { scheme == .dark }
    private func clampedZoom(_ scale: CGFloat) -> CGFloat { max(0.78, min(scale, 1.38)) }

    var body: some View {
        GeometryReader { geometry in
            let rows = visible
            let ids = rows.map(\.id)
            let activities = rows.map { $0.activity(counts, sample: preview) }
            let layout = layouts.get(
                size: geometry.size, scores: activities.map(\.score),
                zoom: clampedZoom(zoom * transient))
            ZStack {
                PeopleFlow(dark: dark, input: flow, managedVisibility: managedVisibility).allowsHitTesting(false)
                ScrollView([.horizontal, .vertical], showsIndicators: false) {
                    ZStack(alignment: .topLeading) {
                        Color.clear.contentShape(Rectangle()).onTapGesture { select(nil) }
                        if rows.count > 10 {
                            ForEach([0.43, 0.69, 0.96], id: \.self) { ratio in
                                let size = min(layout.size.width, layout.size.height) * ratio
                                Circle().strokeBorder(
                                    PeopleInk.iris.opacity(dark ? 0.19 : 0.13),
                                    style: StrokeStyle(lineWidth: 1, dash: [3, 6])
                                )
                                .frame(width: size, height: size).position(layout.center).allowsHitTesting(false)
                            }
                        }
                        PeopleSpokes(
                            layout: layout, ids: ids, active: selected, feedback: feedback, dark: dark
                        )
                        .allowsHitTesting(false)
                        PeopleCenter().position(layout.center)
                        ForEach(Array(rows.enumerated()), id: \.element.id) { i, row in
                            person(row, index: i, activity: activities[i], diameter: layout.diameter)
                                .position(layout.positions[i])
                        }
                    }
                    .frame(width: layout.size.width, height: layout.size.height)
                    .onContinuousHover { phase in track(phase, layout: layout) }
                    .onChange(of: layout.positions) { _, _ in feedback.pointer = nil }
                }.defaultScrollAnchor(.center)
            }
            .simultaneousGesture(
                MagnifyGesture().updating($transient) { value, state, _ in
                    state = value.magnification
                }.onEnded { value in setStep(PeopleZoom.nearest(zoom * value.magnification)) }
            )
            .overlay(alignment: .bottomLeading) { legend.padding(12) }
            .overlay(alignment: .bottomTrailing) { controls.padding(12) }
            .clipShape(RoundedRectangle(cornerRadius: 15, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 15).strokeBorder(MemoryStyle.line).allowsHitTesting(false))
        }
        .onChange(of: visible.map(\.id)) { _, ids in
            feedback.pointer = nil
            flow.reset()
            if let selected, !ids.contains(selected) { select(nil) }
        }
        .onAppear { step = PeopleZoom.defaultStep }
        .sheet(item: $editingPerson) { PersonNameEditor(row: $0) }
        .background {
            if let row = removingPerson {
                Color.clear.allowsHitTesting(false)
                    .modifier(PersonRemoval(row: row, confirm: Binding(
                        get: { removingPerson != nil }, set: { if !$0 { removingPerson = nil } })))
            }
        }
        .onChange(of: reduce) { _, reduced in if reduced { flow.reset() } }
    }

    private func track(_ phase: HoverPhase, layout: ContactLayout) {
        guard case .active(let p) = phase else {
            if feedback.pointer != nil { feedback.pointer = nil }
            flow.endStroke()
            return
        }
        if !reduce { flow.record(p, size: layout.size, at: Date.timeIntervalSinceReferenceDate) }
        let hit = layout.target(at: p, previous: feedback.pointer)
        if hit != feedback.pointer { feedback.pointer = hit }
    }

    private func person(_ row: MemoryRecord, index: Int, activity: PeopleActivity, diameter d: CGFloat) -> some View {
        let chosen = selected == row.id
        let details = activity.label(app.english)
        return Button {
            select(chosen ? nil : row.id)
        } label: {
            PeopleBadge(
                feedback: feedback, index: index, row: row, d: d, dark: dark, chosen: chosen)
        }
        .accessibilityLabel(row.personName)
        .accessibilityValue(details)
        .accessibilityAddTraits(chosen ? .isSelected : [])
        .contextMenu {
            if !preview {
                Button { editingPerson = row } label: {
                    Label(app.t("重命名与分组", "Rename and group"), systemImage: "pencil")
                }
                Button(role: .destructive) { removingPerson = row } label: {
                    Label(app.t("删除人物", "Delete person"), systemImage: "trash")
                }
            }
        }
        .help(row.title + "  ·  " + details + "\n" + activity.basis(app.english))
        .buttonStyle(.plain)
    }

    private var legend: some View {
        Button {
            help = true
        } label: {
            Image(systemName: "info.circle").font(.system(size: 15, weight: .medium))
                .foregroundStyle(.secondary).frame(width: 27, height: 27)
                .background(.thinMaterial, in: Circle())
        }.buttonStyle(.plain)
            .help(app.t("联系频率", "Contact frequency"))
            .accessibilityLabel(app.t("联系频率", "Contact frequency"))
            .popover(isPresented: $help) {
                VStack(alignment: .leading, spacing: 9) {
                    Text(app.t("联系频率", "Contact frequency")).font(.headline)
                    Text(
                        app.t(
                            "默认显示近 30 天联系最密切的 50 人。点减号可看到更多人，最多 100 人。点加号可聚焦最近的 20 人。点中间的数字恢复默认。",
                            "The map opens with up to 50 frequent contacts from the past 30 days. Zoom out to see up to 100 or zoom in to focus on 20. Click the number to reset."
                        ))
                    Text(
                        app.t(
                            "联系频率来自已授权的飞书和微信私聊。缺少近期数据时，沿用导入时的 30 天统计。搜索和列表可以查看全部人物。",
                            "Uses authorized direct message counts from Feishu or WeChat and falls back to 30-day import counts. Search and list view include everyone."
                        )
                    )
                    .foregroundStyle(.secondary)
                    Text(
                        app.t(
                            "手动位置会覆盖统计结果。示例人物使用虚构数据。", "Manual positions override counts. Sample data is fictional.")
                    ).font(.caption)
                }.fixedSize(horizontal: false, vertical: true).frame(width: 290).padding(18)
            }
    }
    private var controls: some View {
        let limit = PeopleZoom.levels[step]
        let count = min(rows.count, limit)
        return HStack(spacing: 3) {
            Button { setStep(step - 1) } label: {
                Image(systemName: "minus").frame(width: 26, height: 26)
            }
            .disabled(step == 0).help(app.t("缩小，显示更多人", "Zoom out to see more people"))
            .accessibilityIdentifier("people.zoom.out")
            Button { setStep(PeopleZoom.defaultStep) } label: {
                Label(app.t("\(count) 人", "\(count)"), systemImage: "person.2")
                    .monospacedDigit().padding(.horizontal, 4).frame(height: 26)
            }
            .help(app.t("显示前 \(limit) 人，点此恢复默认 50 人", "Top \(limit) contacts. Click to reset to 50."))
            .accessibilityIdentifier("people.zoom.reset")
            Button { setStep(step + 1) } label: {
                Image(systemName: "plus").frame(width: 26, height: 26)
            }
            .disabled(step == PeopleZoom.levels.count - 1).help(app.t("放大，聚焦常联系人", "Zoom in on frequent contacts"))
            .accessibilityIdentifier("people.zoom.in")
        }
        .font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
        .buttonStyle(.plain).padding(3).background(.thinMaterial, in: Capsule())
        .overlay(Capsule().strokeBorder(.primary.opacity(0.06)))
    }
    private func setStep(_ next: Int) {
        guard PeopleZoom.levels.indices.contains(next) else { return }
        withAnimation(reduce ? nil : .smooth(duration: 0.23)) { step = next }
    }
}

/// Pointer events never invalidate geometry, labels, the avatar or the backdrop.
/// Only the edge layer and badge wrappers observe focus. Background motion samples its own input.
@Observable private final class PeopleFeedback {
    @ObservationIgnored var pointer: ContactLayout.Target? {
        didSet { focused = pointer?.inside == true ? pointer?.index : nil }
    }
    private(set) var focused: Int?
}

/// The shape and the two .position modifiers interpolate the same centers in
/// the same transaction. Re-trim the segment using the presented diameter on
/// every frame, including when a selection animation reverses mid-flight.
struct ContactSpoke: Shape {
    var center: CGPoint
    var person: CGPoint
    var diameter: CGFloat

    typealias AnimatableData = AnimatablePair<CGPoint.AnimatableData, AnimatablePair<CGPoint.AnimatableData, CGFloat>>
    var animatableData: AnimatableData {
        get { .init(center.animatableData, .init(person.animatableData, diameter)) }
        set {
            center.animatableData = newValue.first
            person.animatableData = newValue.second.first
            diameter = newValue.second.second
        }
    }
    var segment: (start: CGPoint, end: CGPoint)? {
        let x = person.x - center.x
        let y = person.y - center.y
        let length = hypot(x, y)
        let trim = diameter / 2 + 6
        guard length > 40 + trim else { return nil }
        return (
            CGPoint(x: center.x + x * 40 / length, y: center.y + y * 40 / length),
            CGPoint(x: person.x - x * trim / length, y: person.y - y * trim / length)
        )
    }
    func path(in rect: CGRect) -> Path {
        var line = Path()
        if let segment {
            line.move(to: segment.start)
            line.addLine(to: segment.end)
        }
        return line
    }
}

private struct PeopleSpokes: View {
    let layout: ContactLayout
    let ids: [UUID]
    let active: UUID?
    let feedback: PeopleFeedback
    let dark: Bool

    var body: some View {
        let focused = feedback.focused
        ZStack(alignment: .topLeading) {
            ForEach(Array(ids.enumerated()), id: \.element) { index, id in
                let target = layout.positions[index]
                let selected = active == id
                let color = Color.primary.opacity(
                    focused == index ? 0.52 : (ids.count > 10 ? (dark ? 0.18 : 0.13) : (dark ? 0.23 : 0.20)))
                let endpoint = UnitPoint(
                    x: target.x / max(1, layout.size.width), y: target.y / max(1, layout.size.height))
                ContactSpoke(center: layout.center, person: target, diameter: layout.diameter)
                    .stroke(
                        LinearGradient(
                            colors: selected ? [PeopleInk.sky, PeopleInk.iris] : [color, color],
                            startPoint: .center, endPoint: endpoint),
                        style: StrokeStyle(
                            lineWidth: selected ? 1.45 : 1, lineCap: .round, dash: selected ? [] : [2, 5]))
            }
        }
        .frame(width: layout.size.width, height: layout.size.height, alignment: .topLeading)
        .accessibilityHidden(true)
    }
}

private struct PeopleBadge: View {
    @Environment(\.accessibilityReduceMotion) private var reduce
    let feedback: PeopleFeedback
    let index: Int
    let row: MemoryRecord
    let d: CGFloat
    let dark, chosen: Bool

    var body: some View {
        let raised = feedback.focused == index
        PeopleFace(row: row, d: d, dark: dark, chosen: chosen, raised: raised)
            .equatable()
            .animation(reduce ? nil : .easeOut(duration: 0.16), value: raised)
    }
}

private struct PeopleFace: View, Equatable {
    let row: MemoryRecord
    let d: CGFloat
    let dark, chosen, raised: Bool

    var body: some View {
        let top = dark ? Color(red: 0.26, green: 0.27, blue: 0.31) : Color.white
        let bottom = dark ? Color(red: 0.16, green: 0.16, blue: 0.19) : Color(red: 0.92, green: 0.93, blue: 0.97)
        let rim: [Color] = [
            .white.opacity(0.88), PeopleInk.sky.opacity(0.36), PeopleInk.graphite.opacity(0.25),
            PeopleInk.iris.opacity(0.60), .white.opacity(0.7),
        ]
        return Circle()
            .fill(LinearGradient(colors: [top, bottom], startPoint: .topLeading, endPoint: .bottomTrailing))
            .opacity(dark ? 0.91 : 0.94)
            .frame(width: d, height: d)
            .shadow(color: .black.opacity(dark ? 0.22 : 0.08), radius: 8, y: 4)
            .shadow(color: PeopleInk.iris.opacity(chosen ? 0.30 : raised ? 0.20 : 0.04), radius: chosen ? 16 : 9)
            .overlay { PersonNameLabel(row: row, diameter: d) }
            .overlay {
                Circle().strokeBorder(
                    AngularGradient(
                        colors: chosen || raised ? [PeopleInk.sky, PeopleInk.iris, PeopleInk.sky] : rim,
                        center: .center, angle: .degrees(-120)),
                    lineWidth: chosen ? 1.85 : raised ? 1.45 : 1.05
                )
                .allowsHitTesting(false)
            }
            .contentShape(Circle())
    }
}

private struct PeopleCenter: View {
    @EnvironmentObject private var app: JarvisStore
    @Environment(\.colorScheme) private var scheme
    @ObservedObject private var profile = GitHubIdentity.shared
    var body: some View {
        let dark = scheme == .dark
        let name = app.t("我", "Me")
        ZStack {
            Circle().strokeBorder(.primary.opacity(0.08), lineWidth: 1).frame(width: 87, height: 87)
            Circle().fill(.primary.opacity(0.045))
                .overlay(
                    Circle().strokeBorder(
                        AngularGradient(
                            colors: [PeopleInk.sky, .clear, PeopleInk.iris, .clear, PeopleInk.sky], center: .center),
                        lineWidth: 1)
                )
                .frame(width: 73, height: 73)
            if profile.avatar != nil {
                IdentityAvatar(size: 58)
                    .overlay(alignment: .bottom) {
                        Text(name).font(.caption.weight(.semibold))
                            .padding(.horizontal, 8).padding(.vertical, 3)
                            .background(.regularMaterial, in: Capsule()).offset(y: 16)
                    }
            } else {
                Circle().fill(
                    LinearGradient(
                        colors: dark ? [.white, Color(white: 0.86)] : [Color(white: 0.29), Color(white: 0.10)],
                        startPoint: .topLeading, endPoint: .bottomTrailing)
                ).frame(width: 58, height: 58)
                    .shadow(color: .black.opacity(0.14), radius: 9, y: 5)
                Text(name).font(.system(size: 18, weight: .semibold, design: .rounded))
                    .foregroundStyle(dark ? Color.black.opacity(0.8) : Color.white)
            }
        }.allowsHitTesting(false)
    }
}
