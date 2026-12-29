import CoreGraphics
import Foundation
import SwiftUI

/// Exercise all contact counts, zoom limits and compact/detail widths without real contacts.
/// Compare the fast bounding-box rejection against the previous circular hit test, including
/// the exit allowance and preference for the preceding contact where hover zones overlap.
func checkPeopleLayout() {
    checkPeopleProjects()
    var person = MemoryRecord(title: "Dana", body: "", category: .people, source: "Manual")
    precondition(!person.usesWeChatFrequency)
    person.evidenceTrail = ["wechat#" + String(repeating: "b", count: 24)]
    precondition(person.usesWeChatFrequency)
    precondition(person.activity([person.id.uuidString: 25]) == .chat(25))
    person.evidenceTrail = nil
    person.source = "Dreaming · wechat#" + String(repeating: "c", count: 24)
    precondition(person.usesWeChatFrequency)
    person.source = "Dreaming-001 · P-W123"
    precondition(person.usesWeChatFrequency)
    person.source = "Dreaming-001 · P-F01"
    precondition(!person.usesWeChatFrequency)
    let sizes = [(490, 477), (734, 532), (930, 561), (1208, 759), (400, 413), (700, 350), (840, 390), (1100, 570)]
    for count in [11, 14, 25, 33, 70, 150, 500] {
        let scores = (0..<count).map { Optional(Double(($0 * 17) % count) / Double(count)) }
        for (width, height) in sizes {
            let size = CGSize(width: width, height: height)
            let layout = ContactLayout(size: size, scores: scores, zoom: 1)
            precondition(layout.positions == ContactLayout(size: size, scores: scores, zoom: 1).positions)
            precondition(layout.positions.count == count)
            checkPortraitClearance(layout)
            var previous = CGFloat.zero
            for index in scores.indices.sorted(by: { scores[$0]! > scores[$1]! }) {
                let p = layout.positions[index]
                let r = hypot(p.x - layout.center.x, p.y - layout.center.y)
                precondition(r >= previous)
                previous = r
            }
        }
    }
    var layouts = 0
    var points = 0
    for count in 1...10 {
        let mixed: [Double?] = (0..<count).map { $0 == 0 ? nil : Double($0) / Double(count) }
        for scores in [mixed, Array(repeating: 1.0, count: count), Array(repeating: nil, count: count)] {
            for (width, height) in sizes {
                for zoom: CGFloat in [0.78, 1, 1.28, 1.38] {
                    let layout = ContactLayout(size: CGSize(width: width, height: height), scores: scores, zoom: zoom)
                    layouts += 1
                    checkPortraitClearance(layout)
                    let center = layout.center
                    let radius = layout.diameter / 2
                    precondition(layout.target(at: center, previous: nil) == nil)
                    for (i, c) in layout.positions.enumerated() {
                        let hit = ContactLayout.Target(index: i, inside: true)
                        precondition(layout.target(at: c, previous: nil) == hit)
                        precondition(layout.target(at: CGPoint(x: c.x + radius + 1, y: c.y), previous: hit) == hit)
                        precondition(c.x > radius && c.x < CGFloat(width) - radius)
                        precondition(c.y > radius && c.y < CGFloat(height) - radius)
                        for j in (i + 1)..<count {
                            let b = layout.positions[j]
                            precondition(hypot(c.x - b.x, c.y - b.y) > layout.diameter)
                            if (scores[i] ?? 0) < (scores[j] ?? 0) {
                                precondition(
                                    hypot(c.x - center.x, c.y - center.y) > hypot(b.x - center.x, b.y - center.y))
                            }
                        }
                        let margin = min(27, layout.diameter * 0.40)
                        for direction in [CGPoint(x: 1, y: 0), CGPoint(x: 0, y: -1), CGPoint(x: -0.6, y: 0.8)] {
                            var previous: ContactLayout.Target?
                            for gap in [margin + 6, margin, 1, 0, -1, 2, 3, margin + 4, margin + 5, margin + 6] {
                                let point = CGPoint(
                                    x: c.x + direction.x * (radius + gap), y: c.y + direction.y * (radius + gap))
                                let result = layout.target(at: point, previous: previous)
                                precondition(result == originalHit(layout, point, previous))
                                previous = result
                                points += 1
                            }
                        }
                    }
                }
            }
        }
    }
    checkFlow()
    checkSpokeMotion()
    print("People map passed \(layouts) layouts and \(points) hover checks")
}

/// Only fictional records. A contact can be in several projects, but can have
/// only one exact signature for any particular selection.
func checkPeopleProjects() {
    for english in [false, true] {
        let index = PeopleProjectIndex(MemoryPreview.records(english), query: "", english: english)
        let comparison = index.comparison(nil)
        precondition(comparison.projects.map(\.count) == [5, 2])
        precondition(comparison.members.count == 6 && index.unlinked.count == 2)
        precondition(comparison.regions[[0]]?.count == 4 && comparison.regions[[1]]?.count == 1)
        precondition(comparison.regions[[0, 1]]?.map(\.circle) == [.family])
    }

    var a = MemoryRecord(title: "Twin", body: "", category: .projects)
    var b = MemoryRecord(title: "Twin", body: "", category: .projects)
    let c = MemoryRecord(title: "Cloud", body: "", category: .projects)
    let empty = MemoryRecord(title: "Empty", body: "Dana", category: .projects, fields: ["1": "Dana"])
    var dana = MemoryRecord(title: "Dana", body: "", category: .people, formerNames: ["Old name"])
    let other = MemoryRecord(title: "Dana", body: "", category: .people, links: [a.id])
    let task = MemoryRecord(title: "Review", body: "", category: .tasks, links: [c.id, c.id])
    dana.links = [a.id, a.id, task.id, dana.id, UUID()]
    a.links = [task.id, dana.id, b.id]
    b.links = [task.id, task.id]
    let outside = MemoryRecord(title: "Unlinked", body: "", category: .people, links: [dana.id])
    let privatePerson = MemoryRecord(title: "Hidden", body: "", category: .people, isPrivate: true, links: [a.id])
    let privateProject = MemoryRecord(title: "Hidden", body: "", category: .projects, isPrivate: true, links: [outside.id])
    let privateTask = MemoryRecord(title: "Hidden", body: "", category: .tasks, isPrivate: true, links: [outside.id, c.id])
    let frozen = MemoryRecord(title: "Hidden", body: "", category: .tasks, links: [outside.id, b.id], frozenAt: Date())
    let note = MemoryRecord(title: "Note", body: "", category: .knowledge, links: [outside.id, c.id])
    let library = [a, b, c, empty, dana, other, task, outside, privatePerson, privateProject, privateTask, frozen, note, dana]
    let index = PeopleProjectIndex(library, query: "", english: true)
    precondition(index.projects.count == 4 && index.people.count == 3)
    precondition(!index.library.contains { $0.title == "Hidden" })
    precondition(index.unlinked.map(\.id) == [outside.id] && index.comparison([]).members == index.unlinked)
    let local = PeopleProjectIndex(library, query: "", english: false, includePrivate: true)
    let expanded = local.comparison([a.id, b.id, c.id, privateProject.id])
    precondition(local.includesPrivate && expanded.projects.last?.isPrivate == true)
    precondition(expanded.membership[privatePerson.id] == [0])
    precondition(expanded.membership[outside.id] == [2, 3]) // Private task and project, never the frozen task.
    precondition(!local.library.contains { $0.isFrozen } && index.comparison(nil).members.allSatisfy { !$0.isPrivate })
    precondition(index.comparison([empty.id]).members.isEmpty)
    let selection = [a.id, b.id, c.id, a.id, privateProject.id, UUID()]
    let comparison = index.comparison(selection)
    precondition(comparison.projects.map(\.id) == [a.id, b.id, c.id])
    precondition(Set(comparison.projects.map(\.title)).count == 3)
    precondition(comparison.projects[0].links[dana.id] == .direct)
    precondition(comparison.projects[1].links[dana.id] == .task(task.title))
    precondition(comparison.projects[2].links[dana.id] == .task(task.title))
    precondition(comparison.regions[[0, 1, 2]] == [dana] && comparison.regions[[0]] == [other])
    precondition(comparison.regions[[0, 1]] == nil)
    precondition(index.comparison([b.id, a.id]).regions[[0, 1]] == [dana])
    let search = PeopleProjectIndex(library, query: " old NAME ", english: true)
    precondition(search.comparison(selection).regions[[0, 1, 2]] == [dana])
    precondition(search.people == [dana] && search.unlinked.isEmpty)
    precondition(PeopleProjectIndex(library, query: "Hidden", english: true).people.isEmpty)
    precondition(PeopleProjectIndex([], query: "", english: false).comparison(nil).members.isEmpty)

    // Include more than a machine word of projects. Enumerate every subset
    // of the first four and make the final project a common member of each key.
    let many = (0..<80).map { MemoryRecord(title: "Set \($0)", body: "", category: .projects) }
    let people = (0..<16).map { mask in
        let indices = (0..<4).filter { mask & (1 << $0) != 0 } + [79]
        return MemoryRecord(title: "Person \(mask)", body: "", category: .people, links: indices.map { many[$0].id })
    }
    let groups = PeopleProjectIndex(many + people, query: "", english: true).comparison(many.map(\.id))
    precondition(groups.orderedRegions.count == people.count && groups.members.count == people.count)
    for (mask, person) in people.enumerated() {
        let key = (0..<4).filter { mask & (1 << $0) != 0 } + [79]
        precondition(groups.regions[key] == [person])
    }

    for count in [2, 3] {
        for width: CGFloat in [220, 231, 257.5, 278] {
            let layout = PeopleProjectLayout(count: count, width: width)
            precondition(Set(layout.regions.map(\.id)).count == (1 << count) - 1)
            for region in layout.regions {
                precondition(layout.region(at: region.point) == region.id && region.path.contains(region.point))
                // Entire circular button must stay inside its labeled region.
                for step in 0..<36 {
                    let angle = CGFloat(step) * .pi / 18
                    let point = CGPoint(x: region.point.x + 19 * cos(angle), y: region.point.y + 19 * sin(angle))
                    precondition(layout.region(at: point) == region.id)
                    precondition(region.path.contains(point))
                }
            }
        }
    }
    print("People projects passed explicit links, privacy, search, 80 sets and 1,440 region checks")
}

private func originalHit(_ layout: ContactLayout, _ point: CGPoint, _ previous: ContactLayout.Target?)
    -> ContactLayout.Target?
{
    var best: ContactLayout.Target?
    var nearest = CGFloat.infinity
    for (i, center) in layout.positions.enumerated() {
        let distance = hypot(point.x - center.x, point.y - center.y)
        let current = previous?.index == i
        let gap = distance - layout.diameter / 2
        guard gap <= min(27, layout.diameter * 0.40) + (current ? 5 : 0) else { continue }
        let inside = gap <= (current && previous?.inside == true ? 2 : 0)
        let priority = distance - (current ? 3 : 0)
        if priority < nearest {
            nearest = priority
            best = .init(index: i, inside: inside)
        }
    }
    return best
}

private func checkPortraitClearance(_ layout: ContactLayout) {
    let levels = layout.positions
    let radius = layout.diameter / 2
    let width = ContactLayout.captionWidth(layout.diameter)
    let frame = CGRect(origin: .zero, size: layout.size)
    let zoom = CGRect(x: frame.width - 89, y: frame.height - 39, width: 77, height: 27)
    let info = CGRect(x: 12, y: frame.height - 39, width: 27, height: 27)
    let labels = levels.map { p in
        CGRect(x: p.x - width / 2, y: p.y + radius + 4, width: width, height: 16)
    }
    func outside(_ box: CGRect, _ point: CGPoint, _ radius: CGFloat) -> Bool {
        let dx = max(0, box.minX - point.x, point.x - box.maxX)
        let dy = max(0, box.minY - point.y, point.y - box.maxY)
        return hypot(dx, dy) > radius
    }
    for (i, label) in labels.enumerated() {
        precondition(frame.contains(label) && outside(label, layout.center, 43.5))
        for control in [info, zoom] {
            precondition(!control.intersects(label) && outside(control, levels[i], radius))
        }
        for (j, p) in levels.enumerated() where i != j {
            precondition(outside(label, p, radius) && !label.intersects(labels[j]))
        }
    }
}

private func checkFlow() {
    let size = CGSize(width: 900, height: 410)
    let clock = 1.08
    let waves = [PeopleFlowWave(point: CGPoint(x: 0.82, y: 0.14), born: 1, strength: 1)]
    let bends = PeopleRibbon.bends(size: size, time: clock, waves: waves)
    let calm = PeopleRibbon(size: size, time: clock, top: true, bends: [])
    let moving = PeopleRibbon(size: size, time: clock, top: true, bends: bends)
    let later = PeopleRibbon(size: size, time: clock + 1.7, top: true, bends: [])
    let displacement = zip(calm.columns, moving.columns).map { abs($0.baseline - $1.baseline) }
    precondition(displacement.prefix(10).allSatisfy { $0 == 0 })
    precondition((displacement.max() ?? 0) > 9 && calm.columns[6].baseline != later.columns[6].baseline)
    precondition(PeopleRibbon.bends(size: size, time: 2.5, waves: waves).isEmpty)
    let trail = PeopleFlowInput()
    for i in 0..<1000 {
        trail.record(CGPoint(x: Double(i % 400), y: 56), size: size, at: Double(i) * 0.01)
    }
    precondition(!trail.waves.isEmpty && trail.waves.count <= 16)
    let last = trail.waves.last?.born
    for i in 0..<100 {
        trail.record(CGPoint(x: 199, y: 56), size: size, at: 10.5 + Double(i) * 0.01)
    }
    precondition(trail.waves.last?.born == last)
    trail.endStroke()
    precondition(PeopleRibbon.bends(size: size, time: 12, waves: trail.waves).isEmpty)
    trail.reset()
    precondition(trail.waves.isEmpty)
}

/// Sample the same map sizes used when the inspector opens, and verify both
/// endpoint clearances while interrupted zoom and layout animations reverse.
private func checkSpokeMotion() {
    var checks = 0
    for width: CGFloat in [700, 880, 1230, 1720] {
        let inset = min(304, max(228, width * 0.305)) + 14
        for height: CGFloat in [350, 435, 541] {
            for count in [1, 3, 5, 10] {
                let scores = (0..<count).map { Optional(Double($0) / Double(count)) }
                for step in 0...32 {
                    let progress = CGFloat(step) / 32
                    let size = CGSize(width: width - inset * progress, height: height)
                    let layout = ContactLayout(size: size, scores: scores, zoom: 1)
                    let zoomed = ContactLayout(size: size, scores: scores, zoom: 1.38)
                    for index in scores.indices {
                        let start = layout.positions[index]
                        let end = zoomed.positions[index]
                        let a = ContactSpoke(center: layout.center, person: start, diameter: layout.diameter)
                        let b = ContactSpoke(center: zoomed.center, person: end, diameter: zoomed.diameter)
                        for t in [0.0, 0.25, 0.7, 1.0, 0.52, 0.03] {
                            var delta = b.animatableData - a.animatableData
                            delta.scale(by: t)
                            var current = a
                            current.animatableData += delta
                            let p = CGPoint(x: start.x + t * (end.x - start.x), y: start.y + t * (end.y - start.y))
                            let c = CGPoint(x: size.width / 2, y: size.height / 2)
                            let d = layout.diameter + t * (zoomed.diameter - layout.diameter)
                            guard let line = current.segment else { preconditionFailure("Missing edge") }
                            func distance(_ x: CGPoint, _ y: CGPoint) -> CGFloat { hypot(x.x - y.x, x.y - y.y) }
                            precondition(abs(distance(c, line.start) - 40) < 0.0001)
                            precondition(abs(distance(p, line.end) - d / 2 - 6) < 0.0001)
                            precondition(abs(distance(line.start, line.end) + 46 + d / 2 - distance(c, p)) < 0.0001)
                            checks += 1
                        }
                    }
                }
            }
        }
    }
    print("Spokes passed \(checks) interpolated geometry checks")
}
