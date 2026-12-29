import SwiftUI

/// Three equidistant centers give every one of the seven disjoint regions
/// space for a separate count. Labels and hit paths use the same coordinates.
struct PeopleProjectLayout {
    struct Region: Identifiable {
        let id: [Int]
        let point: CGPoint
        let path: Path
    }

    let size: CGSize
    let circles: [Path]
    let regions: [Region]

    func region(at point: CGPoint) -> [Int] {
        circles.indices.filter { circles[$0].contains(point) }
    }

    // Only the highlight uses boolean paths. Test taps directly against the
    // original circles so that even coincident edges yield a single answer.
    private static let pair = PeopleProjectLayout(triple: false)
    private static let triple = PeopleProjectLayout(triple: true)

    init(count: Int, width: CGFloat) {
        let base = count == 3 ? Self.triple : Self.pair
        let scale = width / 300
        let transform = CGAffineTransform(scaleX: scale, y: scale)
        size = CGSize(width: width, height: base.size.height * scale)
        circles = base.circles.map { $0.applying(transform) }
        regions = base.regions.map {
            Region(id: $0.id, point: $0.point.applying(transform), path: $0.path.applying(transform))
        }
    }

    private init(triple: Bool) {
        size = CGSize(width: 300, height: triple ? 284 : 194)
        var centers: [CGPoint] = [.init(x: 98, y: 97), .init(x: 202, y: 97)]
        var labels: [([Int], CGFloat, CGFloat)] = [([0], 56, 97), ([0, 1], 150, 97), ([1], 244, 97)]
        if triple {
            centers.append(CGPoint(x: 150, y: 187))
            labels = [
                ([0], 66, 77), ([0, 1], 150, 59), ([1], 234, 77),
                ([0, 2], 91, 161), ([0, 1, 2], 150, 127), ([1, 2], 209, 161),
                ([2], 150, 224),
            ]
        }
        let paths = centers.map {
            CGPath(ellipseIn: CGRect(x: $0.x - 94, y: $0.y - 94, width: 188, height: 188), transform: nil)
        }
        circles = paths.map { Path($0) }
        regions = labels.map { indices, x, y in
            var path = paths[indices[0]]
            for index in paths.indices where index != indices[0] {
                path = indices.contains(index)
                    ? path.intersection(paths[index], using: .winding)
                    : path.subtracting(paths[index], using: .winding)
            }
            return Region(id: indices, point: CGPoint(x: x, y: y), path: Path(path))
        }
    }
}

struct PeopleProjectDiagram: View {
    @EnvironmentObject private var app: OddotStore
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var hover = [Int]()
    let comparison: PeopleProjectComparison
    let active: [Int]?
    let width: CGFloat
    let choose: ([Int]) -> Void

    static let letters = ["A", "B", "C"]
    static let inks = [Aizuri.lake, Aizuri.jade, Aizuri.warning]

    var body: some View {
        let layout = PeopleProjectLayout(count: comparison.projects.count, width: width)
        ZStack(alignment: .topLeading) {
            Color.clear.contentShape(Rectangle())
                .onTapGesture { point in
                    let key = layout.region(at: point)
                    if !key.isEmpty { choose(key) }
                }.accessibilityHidden(true)
            ForEach(layout.circles.indices, id: \.self) { i in
                layout.circles[i]
                    .fill(Self.inks[i].opacity(0.115))
                    .stroke(Self.inks[i].opacity(contrast == .increased ? 1 : 0.78), lineWidth: 1.3)
                    .allowsHitTesting(false).accessibilityHidden(true)
            }
            ForEach(layout.regions) { region in
                let chosen = active == region.id
                let count = comparison.regions[region.id]?.count ?? 0
                let name = comparison.title(region.id)
                let total = count == 1 ? "1 member" : "\(count) members"
                let description = app.t("仅 \(name)，\(count) 人", "Only \(name), \(total)")
                if chosen || hover == region.id {
                    region.path.fill(Aizuri.accent.opacity(chosen ? 0.22 : 0.11))
                        .allowsHitTesting(false).accessibilityHidden(true)
                }
                // Native buttons keep the regions individually keyboard and
                // VoiceOver accessible even when a region has zero members.
                Button { choose(region.id) } label: {
                    VStack(spacing: 0) {
                        Text(region.id.map { Self.letters[$0] }.joined())
                            .font(.system(size: 10, weight: .semibold))
                        Text(String(count)).monospacedDigit()
                            .font(.system(size: 16, weight: .semibold, design: .rounded))
                            .lineLimit(1).minimumScaleFactor(0.55)
                    }
                    .foregroundStyle(chosen ? Aizuri.onAction : count == 0 ? Aizuri.caption : Aizuri.ink)
                    .frame(width: 38, height: 38)
                    .background(chosen ? Aizuri.action : .clear, in: Circle()).contentShape(Circle())
                }
                .buttonStyle(.plain)
                .help(description).accessibilityLabel(description)
                .accessibilityHint(chosen ? app.t("显示全部成员", "Show all members") : app.t("查看区域成员", "Show members in this region"))
                .accessibilityAddTraits(chosen ? .isSelected : [])
                .accessibilityIdentifier("people.projects.region." + region.id.map(String.init).joined(separator: "-"))
                .position(region.point)
            }
        }
        .frame(width: layout.size.width, height: layout.size.height)
        .onContinuousHover { phase in
            if case .active(let point) = phase {
                let key = layout.region(at: point)
                if key != hover { hover = key }
            } else if !hover.isEmpty { hover = [] }
        }
    }
}
