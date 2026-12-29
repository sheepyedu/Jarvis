import Foundation

/// A projection of the active library. Search people without filtering away
/// their project or task endpoints. Never infer a membership from free text,
/// a contact name, or another person's links.
struct PeopleProjectIndex {
    enum Link: Equatable {
        case direct
        case task(String)
    }

    struct Project: Identifiable {
        let id: UUID
        let title: String
        let isPrivate: Bool
        let links: [UUID: Link]
        var count: Int { links.count }
    }

    let library: [MemoryRecord]
    let people: [MemoryRecord]
    let projects: [Project]
    let unlinked: [MemoryRecord]
    let suggested: [UUID]
    let includesPrivate: Bool

    init(_ records: [MemoryRecord], query: String, english: Bool, includePrivate: Bool = false) {
        includesPrivate = includePrivate
        // Filter every endpoint, including intermediate tasks and reverse links.
        let hidden = Set(records.lazy.filter { $0.isFrozen || ($0.isPrivate && !includePrivate) }.map(\.id))
        var seen = Set<UUID>()
        let library = records.filter { !hidden.contains($0.id) && seen.insert($0.id).inserted }
        self.library = library
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let people = library.filter {
            $0.category == .people && (term.isEmpty || $0.searchText(english).localizedCaseInsensitiveContains(term))
        }.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        self.people = people
        let matches = Set(people.map(\.id))
        let graph = TopicIndex(library.filter { $0.category == .projects || $0.category == .tasks || matches.contains($0.id) })
        let rows = library.filter { $0.category == .projects }
        var titles = [UUID: String]()
        for group in Dictionary(grouping: rows, by: \.title).values where group.count > 1 {
            let duplicates = group.sorted { $0.id.uuidString < $1.id.uuidString }
            for (i, project) in duplicates.enumerated() {
                titles[project.id] = "\(project.title) · \(i + 1)"
            }
        }
        var linked = Set<UUID>()
        var shared = Set<UUID>()
        var projects = [Project]()
        for row in rows {
            var links = [UUID: Link]()
            for neighbor in graph[row] {
                if neighbor.category == .people {
                    links[neighbor.id] = .direct
                } else if neighbor.category == .tasks {
                    for person in graph[neighbor] where person.category == .people && links[person.id] == nil {
                        links[person.id] = .task(neighbor.title)
                    }
                }
            }
            for id in links.keys where !linked.insert(id).inserted { shared.insert(id) }
            projects.append(Project(id: row.id, title: titles[row.id] ?? row.title, isPrivate: row.isPrivate, links: links))
        }
        self.unlinked = people.filter { !linked.contains($0.id) }
        projects.sort {
            if $0.count != $1.count { return $0.count > $1.count }
            return $0.title.localizedStandardCompare($1.title) == .orderedAscending
        }
        self.projects = projects

        // Start with a real overlap when one exists. Count shared IDs against
        // just the first set instead of constructing a quadratic pair table.
        if let first = projects.first(where: { !shared.isDisjoint(with: $0.links.keys) }) {
            var best = 0
            var second: UUID?
            for project in projects where project.id != first.id {
                let common = project.links.keys.count { first.links[$0] != nil }
                if common > best {
                    best = common
                    second = project.id
                }
            }
            suggested = [first.id] + [second].compactMap { $0 }
        } else if let first = projects.first, first.count > 0 {
            suggested = [first.id]
        } else {
            suggested = []
        }
    }

    func comparison(_ selection: [UUID]?) -> PeopleProjectComparison {
        let byID = Dictionary(uniqueKeysWithValues: projects.map { ($0.id, $0) })
        var seen = Set<UUID>()
        let ids = selection ?? suggested
        let chosen = ids.filter { seen.insert($0).inserted }.compactMap { byID[$0] }
        return PeopleProjectComparison(projects: chosen, people: chosen.isEmpty ? unlinked : people)
    }
}

struct PeopleProjectComparison {
    let projects: [PeopleProjectIndex.Project]
    let members: [MemoryRecord]
    let membership: [UUID: [Int]]
    let regions: [[Int]: [MemoryRecord]]

    // A region is an exact subset of the selection, in selection order.
    // Index arrays have no bit-width ceiling. Only occupied regions cost space.
    init(projects: [PeopleProjectIndex.Project], people: [MemoryRecord]) {
        self.projects = projects
        var membership = [UUID: [Int]]()
        for (index, project) in projects.enumerated() {
            for id in project.links.keys { membership[id, default: []].append(index) }
        }
        self.membership = membership
        let members = projects.isEmpty ? people : people.filter { membership[$0.id] != nil }
        self.members = members
        regions = Dictionary(grouping: members) { membership[$0.id] ?? [] }
    }

    var orderedRegions: [[Int]] {
        regions.keys.sorted {
            if $0.count != $1.count { return $0.count > $1.count }
            let a = regions[$0]?.count ?? 0, b = regions[$1]?.count ?? 0
            return a == b ? $0.lexicographicallyPrecedes($1) : a > b
        }
    }

    func title(_ region: [Int]) -> String {
        region.map { projects[$0].title }.joined(separator: " ∩ ")
    }
}
