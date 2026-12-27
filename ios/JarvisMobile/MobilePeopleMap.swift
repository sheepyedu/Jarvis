import SwiftUI
import JarvisMobileCore

/// The gateway projects the manual setting and compatible 30-day statistics.
/// An unknown count sorts last. The modification date only breaks ties.
private extension MobileMemory {
    var proximity: Double? {
        if let heatOverride { return min(1, max(0, Double(heatOverride) / 100)) }
        guard let interactions, interactions >= 0 else { return nil }
        return 1 - pow(1 + Double(interactions) / 9, -0.58)
    }

    func activityText(_ english: Bool) -> String {
        if let heatOverride {
            let value = min(100, max(0, heatOverride))
            return english ? "Manual · \(value)" : "手动 · \(value)"
        }
        guard let interactions, interactions >= 0 else { return english ? "No data" : "暂无统计" }
        return english ? "\(interactions) msgs · 30d" : "30 天 · \(interactions) 条"
    }
}

struct PeopleView: View {
    @Environment(MobileAppStore.self) private var app
    @Environment(\.accessibilityReduceMotion) private var reduce
    @State private var group: MobilePeopleGroup = .friends
    @State private var list = false
    @State private var selected: String?
    @State private var edit: MobileMemory?
    @State private var query = ""

    private var rows: [MobileMemory] {
        app.data.memories.filter { item in
            item.category == .people && !item.isPrivate && item.circle == group
                && (!list || query.isEmpty || item.title.localizedCaseInsensitiveContains(query)
                    || item.previewText.localizedCaseInsensitiveContains(query))
        }.sorted { left, right in
            let lhs = left.proximity ?? -1
            let rhs = right.proximity ?? -1
            if lhs != rhs { return lhs > rhs }
            let a = left.lastActivity ?? left.updated
            let b = right.lastActivity ?? right.updated
            return a != b ? a > b : left.id < right.id
        }
    }
    var body: some View {
        let people = rows
        VStack(spacing: 8) {
            SheetHeader(app.t("人物关系", "People map"))
            HStack {
                Picker(app.t("人物分组", "People group"), selection: $group) {
                    ForEach(MobilePeopleGroup.allCases) { g in Text(g.name(app.english)).tag(g) }
                }.pickerStyle(.segmented)
                GlyphButton(list ? "point.3.connected.trianglepath.dotted" : "list.bullet",
                            list ? app.t("关系图", "Show map") : app.t("人物列表", "Show list"), floating: true) {
                    list.toggle()
                }.accessibilityIdentifier("people.layout")
            }.padding(.horizontal, 18)
            ScrollPage {
                if list {
                    HStack {
                        Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                        TextField(app.t("搜索人物", "Find someone"), text: $query)
                            .accessibilityIdentifier("people.search")
                        if !query.isEmpty { GlyphButton("xmark.circle.fill", app.t("清除", "Clear")) { query = "" } }
                    }.field()
                }
                if people.isEmpty {
                    EmptyHint(list && !query.isEmpty ? app.t("没有匹配的人物。", "No matching people.")
                              : app.t("还没有这一组人物。", "No people in this group."))
                } else if list {
                    ForEach(people) { person in
                        Button {
                            selected = person.id
                            list = false
                        } label: {
                            HStack(spacing: 10) {
                                PeopleFace(title: person.title, diameter: 44, chosen: person.id == selected)
                                VStack(alignment: .leading, spacing: 5) {
                                    Text(person.title).font(.headline)
                                    Text(person.activityText(app.english)).font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Text(person.stateName(app.english)).pill(.indigo)
                                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
                            }.tile(padding: 12)
                        }.buttonStyle(.plain).accessibilityIdentifier("people.list." + person.id)
                    }
                } else if let person = people.first(where: { $0.id == selected }) ?? people.first {
                    MobilePeopleMap(people: people, focus: person.id) { id in
                        withAnimation(reduce ? nil : .glide) { selected = id }
                        haptic(.soft)
                    }.id(group)
                    profile(person)
                }
            }
        }
        .onChange(of: group) { _, _ in selected = nil; query = "" }
        .sheet(item: $edit) { person in MemoryEditor(record: person).jarvisSheet() }
    }

    private func profile(_ person: MobileMemory) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(person.title).font(.title3.weight(.semibold))
                    Label(person.activityText(app.english), systemImage: person.heatOverride == nil ? "bubble.left" : "slider.horizontal.3")
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                Text(person.stateName(app.english)).pill(.indigo)
                if !app.queue.showingPreview {
                    GlyphButton("pencil", app.t("编辑", "Edit"), floating: true) { edit = person }
                        .accessibilityIdentifier("people.edit")
                }
            }
            if !person.previewText.isEmpty {
                Text(person.previewText).font(.subheadline).foregroundStyle(.secondary)
                    .lineSpacing(3).textSelection(.enabled)
            }
        }.tile()
    }
}

/// Keep frequently contacted people nearest. Every map node has a 44pt hit target.
/// Larger circles use the Mac's deterministic packing and pan from the center.
private struct MobileContactLayout {
    let extent: CGFloat
    let diameter: CGFloat
    let positions: [CGPoint]
    var center: CGPoint { CGPoint(x: extent / 2, y: extent / 2) }

    init(side: CGFloat, scores: [Double?], scale: CGFloat) {
        let count = max(1, scores.count)
        let d = max(44, min(66, side * 0.161 * min(1, sqrt(6 / CGFloat(count)))) * scale)
        diameter = d
        if count <= 10 {
            let spacing = 2 * CGFloat.pi / CGFloat(count)
            let clearance = max(44 + d / 2 + 12, (d + 9) / (2 * sin(.pi / CGFloat(max(count, 2)))))
            let size = max(side, 2 * (clearance + d / 2 + 26))
            extent = size
            let start: CGFloat = [-18, -18, -155, -143, -132, -149][min(5, count)]
            let span = size / 2 - d / 2 - 12 - clearance
            positions = scores.indices.map { i in
                let angle = start * .pi / 180 + CGFloat(i) * spacing
                let radius = clearance + span * CGFloat(1 - (scores[i] ?? 0))
                return CGPoint(x: size / 2 + cos(angle) * radius, y: size / 2 + sin(angle) * radius)
            }
        } else {
            let pitch = d + 10
            let size = max(side, ceil(sqrt(CGFloat(count + 9))) * pitch * 1.32)
            let packed = Self.cloud(count: count, size: size, pitch: pitch)
            extent = packed.0
            positions = packed.1
        }
    }

    private static func cloud(count: Int, size: CGFloat, pitch: CGFloat) -> (CGFloat, [CGPoint]) {
        // The caller already sorted the rows. Bucketed candidate placement avoids
        // pairwise scans as a large contact list is refreshed.
        let cell = pitch / 2
        for factor in [1.0, 1.3, 1.6] {
            let width = size * factor
            let columns = Int(width / cell) + 6
            var occupied: [Int: CGPoint] = [:]
            for i in 1...(count * 24) {
                let x = (CGFloat(i) * 0.7548776662466927).truncatingRemainder(dividingBy: 1)
                let y = (CGFloat(i) * 0.5698402909980532).truncatingRemainder(dividingBy: 1)
                let p = CGPoint(x: 8 + cell + x * (width - pitch - 16), y: 8 + cell + y * (width - pitch - 16))
                guard hypot(p.x - width / 2, p.y - width / 2) > 51 + cell else { continue }
                let key = Int(p.y / cell) * columns + Int(p.x / cell)
                var clear = true
                neighbors: for dy in -2...2 {
                    for dx in -2...2 {
                        if let q = occupied[key + dy * columns + dx], hypot(q.x - p.x, q.y - p.y) < pitch {
                            clear = false
                            break neighbors
                        }
                    }
                }
                if clear { occupied[key] = p }
                if occupied.count >= count + count / 4 { break }
            }
            if occupied.count >= count {
                let mid = width / 2
                let sorted = occupied.values.sorted { hypot($0.x - mid, $0.y - mid) < hypot($1.x - mid, $1.y - mid) }
                return (width, Array(sorted.prefix(count)))
            }
        }
        // A bounded spiral guarantees distinct slots even in an extreme viewport.
        let turn = CGFloat.pi * (3 - sqrt(5.0))
        let radius = pitch * sqrt(CGFloat(count + 4))
        let center = radius + pitch
        let points = (0..<count).map { i -> CGPoint in
            let r = pitch * sqrt(CGFloat(i + 4))
            let a = CGFloat(i) * turn
            return CGPoint(x: center + r * cos(a), y: center + r * sin(a))
        }
        return (2 * center, points)
    }
}

private struct MobilePeopleMap: View {
    @Environment(MobileAppStore.self) private var app
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduce
    @Environment(\.scenePhase) private var scene
    let people: [MobileMemory]
    let focus: String
    var choose: (String) -> Void
    @State private var step = 5
    @State private var legend = false
    @State private var wave: PeopleFlowWave?
    private var dark: Bool { scheme == .dark }
    private var capacity: Int { 100 - step * 10 }
    private var scale: CGFloat { 1 + CGFloat(step - 5) * 0.05 }
    private var visible: [MobileMemory] {
        var result = Array(people.prefix(capacity))
        // A person found via search outside the default 50 should still be visible.
        if let person = people.first(where: { $0.id == focus }), !result.contains(where: { $0.id == focus }) {
            result.removeLast()
            result.append(person)
        }
        return result
    }

    var body: some View {
        let contacts = visible
        VStack(spacing: 0) {
            Color.clear.aspectRatio(1, contentMode: .fit).overlay {
                GeometryReader { geometry in
                    let side = max(1, min(geometry.size.width, geometry.size.height))
                    let layout = MobileContactLayout(side: side, scores: contacts.map(\.proximity), scale: scale)
                    ScrollViewReader { proxy in
                        ScrollView([.horizontal, .vertical], showsIndicators: false) {
                            mapContent(layout, contacts)
                        }.defaultScrollAnchor(.center)
                            .scrollDisabled(layout.extent <= side + 0.5)
                            .onAppear {
                                if let index = contacts.firstIndex(where: { $0.id == focus }), index > 0 {
                                    proxy.scrollTo(focus, anchor: .center)
                                }
                            }
                            .onChange(of: step) { _, _ in proxy.scrollTo("center", anchor: .center) }
                    }
                }
            }
            controls
        }
        .background {
            TimelineView(.animation(minimumInterval: 1.0 / 24, paused: reduce || scene != .active)) { frame in
                PeopleFlowBackdrop(dark: dark, time: reduce ? 1.2 : frame.date.timeIntervalSinceReferenceDate,
                                   waves: reduce ? [] : wave.map { [$0] } ?? [])
            }.allowsHitTesting(false).accessibilityHidden(true)
        }
        .clipShape(.rect(cornerRadius: 25))
        .overlay(RoundedRectangle(cornerRadius: 25).strokeBorder(.primary.opacity(0.065)).allowsHitTesting(false))
    }

    private var controls: some View {
        HStack(spacing: 4) {
            Button {
                legend = true
            } label: {
                Image(systemName: "info.circle").hitArea()
            }.accessibilityLabel(app.t("联系频率", "Contact frequency"))
                .accessibilityIdentifier("people.info")
                .popover(isPresented: $legend) {
                    VStack(alignment: .leading, spacing: 9) {
                        Text(app.t("联系频率", "Contact frequency")).font(.headline)
                        Text(app.t("越常联系，距离中心越近。优先采用手动设置，其次采用 Mac 同步的 30 天统计。暂无统计的人物排在外侧。",
                                   "Frequent contacts are closer. Manual positions take priority over the Mac’s 30-day counts. Contacts without data appear farther out."))
                        if people.count > 20 {
                            Text(app.t("点减号查看更多人物，点加号聚焦常联系人。列表可搜索所有人物。",
                                       "Zoom out to see more people or in to focus on frequent contacts. Search everyone in the list."))
                        }
                    }.font(.subheadline).padding(18).frame(idealWidth: 284, maxWidth: 310)
                        .presentationCompactAdaptation(.popover)
                }
            Text(app.t("近 30 天", "Last 30 days")).font(.caption)
            Spacer()
            if people.count > 20 {
                HStack(spacing: 0) {
                    Button { step = max(0, step - 1) } label: { Image(systemName: "minus").hitArea() }
                        .disabled(step == 0 || capacity >= people.count).accessibilityLabel(app.t("显示更多", "Show more"))
                    Button { step = 5 } label: { Text("\(min(people.count, capacity))").monospacedDigit().hitArea() }
                        .accessibilityLabel(app.t("恢复默认范围", "Reset view"))
                    Button { step = min(8, step + 1) } label: { Image(systemName: "plus").hitArea() }
                        .disabled(step == 8).accessibilityLabel(app.t("聚焦常联系人", "Focus on frequent contacts"))
                }.font(.subheadline.weight(.medium)).glass(22)
            } else {
                Text(app.t("\(people.count) 人", "\(people.count) \(people.count == 1 ? "person" : "people")"))
                    .font(.caption.monospacedDigit()).padding(.trailing, 9)
            }
        }.buttonStyle(.plain).foregroundStyle(.secondary).padding(.horizontal, 9).padding(.bottom, 6)
    }

    private func mapContent(_ layout: MobileContactLayout, _ contacts: [MobileMemory]) -> some View {
        ZStack(alignment: .topLeading) {
            if contacts.count > 10 {
                ForEach([0.43, 0.69, 0.96], id: \.self) { ratio in
                    Circle().strokeBorder(PeopleInk.iris.opacity(dark ? 0.19 : 0.13),
                                          style: StrokeStyle(lineWidth: 1, dash: [3, 6]))
                        .frame(width: ratio * layout.extent, height: ratio * layout.extent).position(layout.center)
                }
            }
            ForEach(Array(contacts.enumerated()), id: \.element.id) { i, person in
                let target = layout.positions[i]
                let focused = focus == person.id
                let color = Color.primary.opacity(dark ? 0.23 : 0.20)
                ContactSpoke(center: layout.center, person: target, diameter: layout.diameter)
                    .stroke(LinearGradient(colors: focused ? [PeopleInk.sky, PeopleInk.iris] : [color, color],
                                           startPoint: .center, endPoint: UnitPoint(x: target.x / layout.extent, y: target.y / layout.extent)),
                            style: StrokeStyle(lineWidth: focused ? 1.6 : 1, lineCap: .round, dash: focused ? [] : [2, 5]))
                    .allowsHitTesting(false).accessibilityHidden(true)
            }
            PeopleCenter(name: app.t("我", "Me")).id("center").position(layout.center)
            ForEach(Array(contacts.enumerated()), id: \.element.id) { i, person in
                let target = layout.positions[i]
                Button {
                    if !reduce {
                        wave = PeopleFlowWave(point: CGPoint(x: target.x / layout.extent, y: target.y / layout.extent),
                                              born: Date.timeIntervalSinceReferenceDate, strength: target.y < layout.center.y ? 1 : -1)
                    }
                    choose(person.id)
                } label: {
                    PeopleFace(title: person.title, diameter: layout.diameter, chosen: person.id == focus)
                }.buttonStyle(.plain)
                    .accessibilityLabel(person.title).accessibilityValue(person.activityText(app.english))
                    .accessibilityAddTraits(person.id == focus ? .isSelected : [])
                    .accessibilityIdentifier("people.node." + person.id)
                    .id(person.id).position(target)
            }
        }.frame(width: layout.extent, height: layout.extent)
    }
}


// Renderer adapted from the native Mac PeopleMap, PersonPortrait and PeopleFlow.
// Touch selection supplies wave origins instead of Mac pointer tracking.
private enum PeopleInk {
    static let graphite = Color(red: 0.34, green: 0.36, blue: 0.42)
    static let iris = Color(red: 0.61, green: 0.56, blue: 1.0)
    static let sky = Color(red: 0.38, green: 0.75, blue: 1.0)
    static let haze = Color(red: 0.81, green: 0.80, blue: 1.0)
}

private struct ContactSpoke: Shape {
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

private struct PeopleFace: View {
    let title: String
    let diameter: CGFloat
    let chosen: Bool
    @Environment(\.colorScheme) private var scheme

    static func lines(_ name: String) -> [String] {
        guard name.count > 4 else { return [name] }
        let words = name.split(whereSeparator: \.isWhitespace).map(String.init)
        if words.count > 1 {
            let split =
                (1..<words.count).min {
                    abs(words.prefix($0).joined(separator: " ").count * 2 - name.count)
                        < abs(words.prefix($1).joined(separator: " ").count * 2 - name.count)
                } ?? 1
            return [words.prefix(split).joined(separator: " "), words.dropFirst(split).joined(separator: " ")]
        }
        let half = (name.count + 1) / 2
        return [String(name.prefix(half)), String(name.dropFirst(half))]
    }

    var body: some View {
        let d = diameter
        let dark = scheme == .dark
        let lines = Self.lines(title)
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
            .shadow(color: PeopleInk.iris.opacity(chosen ? 0.30 : 0.04), radius: chosen ? 16 : 9)
            .overlay {
                Text(verbatim: lines.joined(separator: "\n"))
                    .font(.system(size: min(16, d * (lines.count == 1 ? 0.25 : 0.21)), weight: .semibold))
                    .lineLimit(lines.count).minimumScaleFactor(0.70).multilineTextAlignment(.center)
                    .foregroundStyle(.primary).frame(width: d * 0.83)
            }
            .overlay {
                Circle().strokeBorder(
                    AngularGradient(
                        colors: chosen ? [PeopleInk.sky, PeopleInk.iris, PeopleInk.sky] : rim,
                        center: .center, angle: .degrees(-120)),
                    lineWidth: chosen ? 1.85 : 1.05
                )
                .allowsHitTesting(false)
            }
            .contentShape(Circle())
    }
}

private struct PeopleCenter: View {
    let name: String
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        let dark = scheme == .dark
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
            Circle().fill(
                LinearGradient(
                    colors: dark ? [.white, Color(white: 0.86)] : [Color(white: 0.29), Color(white: 0.10)],
                    startPoint: .topLeading, endPoint: .bottomTrailing)
            ).frame(width: 58, height: 58)
                .shadow(color: .black.opacity(0.14), radius: 9, y: 5)
            Text(name).font(.system(size: 18, weight: .semibold, design: .rounded))
                .foregroundStyle(dark ? Color.black.opacity(0.8) : Color.white)
        }.allowsHitTesting(false)
    }
}

/// A short, signed tug in map coordinates. Only the existing strands are displaced.
private struct PeopleFlowWave {
    let point: CGPoint
    let born: Double
    let strength: Double

    static let lifetime = 1.45
}

/// The static wash is independent of the frame clock. The canvas draws two ribbons
/// in the corners, leaving the center free for names and relationship lines.
private struct PeopleFlowBackdrop: View {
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
                        layer.opacity = (dark ? 0.34 : 0.30) * silk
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
private struct PeopleRibbon {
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
            let sky = PeopleInk.sky
            let violet = PeopleInk.iris
            let wash: [(CGPoint, Color, CGFloat)] = [
                (CGPoint(x: w * 0.08, y: h * 0.88), sky, h * 0.54),
                (CGPoint(x: w * 0.96, y: h * 0.12), violet, h * 0.58),
                (CGPoint(x: w * 0.5, y: h * 0.5), PeopleInk.haze, min(w, h) * 0.21),
            ]
            for (point, color, radius) in wash {
                let light = Gradient(colors: [color.opacity(dark ? 0.12 : 0.19), color.opacity(0)])
                ctx.fill(stage, with: .radialGradient(light, center: point, startRadius: 0, endRadius: radius))
            }
        }
    }
}
