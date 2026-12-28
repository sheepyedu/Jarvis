import Foundation

extension MemoryRecord {
    var isFrozen: Bool { frozenAt != nil }
}

/// One in-memory snapshot, rebuilt only after a successful load or atomic save.
/// The complete array is the authority for revisions and persistence. Ordinary
/// views receive active records with links into the archive hidden as well.
struct FrozenMemoryIndex {
    let allRecords: [MemoryRecord]
    let active: [MemoryRecord]
    let frozenIDs: Set<UUID>
    let frozenContactKeys: Set<String>
    let managedCount: Int
    var activeCount: Int { active.count }
    var frozenCount: Int { frozenIDs.count }

    init(_ entries: [MemoryRecord]) {
        allRecords = entries
        managedCount = entries.count { $0.dreamManaged == true }
        let archive = entries.filter(\.isFrozen)
        let hidden = Set(archive.map(\.id))
        frozenIDs = hidden
        frozenContactKeys = Set(archive.compactMap(\.contactKey))
        if hidden.isEmpty {
            active = entries
        } else {
            active = entries.compactMap { entry in
                guard !entry.isFrozen else { return nil }
                var visible = entry
                visible.links.removeAll(where: hidden.contains)
                return visible
            }
        }
    }

    // Replacing links in a partial view must not delete invisible relationships.
    // The assistant can still remove a specific archived link via removeLinks.
    func mergingVisibleLinks(_ proposed: [UUID], previous: [UUID]) -> [UUID] {
        guard !frozenIDs.isEmpty, proposed != previous else { return proposed }
        if proposed == previous.filter({ !frozenIDs.contains($0) }) { return previous }
        let present = Set(proposed)
        return proposed + previous.filter { frozenIDs.contains($0) && !present.contains($0) }
    }
}
