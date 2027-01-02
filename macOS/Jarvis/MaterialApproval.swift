import Foundation

/// The sheet owns this value until the user confirms. It is consumed even on
/// failure. Neither a scheduler tick, a saved ticket nor a retry can mint it.
@MainActor final class MaterialApproval: Identifiable {
    let id = UUID()
    let selectedFiles: [MaterialRecord]
    private(set) var files: [MaterialRecord]
    private(set) var target: UUID?
    struct Comparison: Identifiable {
        let id: UUID
        let title, previous: String
        let sources: Set<String>
    }
    let comparisons: [Comparison]
    let excerpts: [UUID: String]
    private let originals: [String: MaterialRecord]
    let skipped: [MaterialRecord]
    let repairs: Set<String>
    let version: Int
    let account: String
    let provider: String
    private var used = false

    init(_ files: [MaterialRecord], history: DreamHistory, app: JarvisStore, skipped: [MaterialRecord] = [],
         projects: [MemoryRecord] = [], excerpts: [UUID: String] = [:], available: [MaterialRecord] = []) {
        selectedFiles = files
        self.files = files
        self.excerpts = excerpts
        self.skipped = skipped
        let selected = Set(files.map { MaterialDream.reference($0) })
        var candidates = [String: MaterialRecord]()
        for file in available {
            let ref = MaterialDream.reference(file)
            if !selected.contains(ref), !history.blocksRead(ref), history.seen[ref]?.source == MaterialDream.source,
               history.seen[ref]?.at == file.dreamChangedAt { candidates[ref] = file }
        }
        originals = candidates
        let eligible = selected.union(candidates.keys)
        let imports = history.materialSources
        comparisons = projects.compactMap { project in
            guard project.category == .projects, !project.isPrivate, !project.isFrozen else { return nil }
            let sources = project.sourceReferences.intersection(imports)
            guard !sources.isEmpty, sources.isSubset(of: eligible) else { return nil }
            return Comparison(id: project.id, title: project.title, previous: project.body, sources: sources)
        }.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        version = history.mutationVersion ?? 0
        account = DreamCompletion.generationForScope
        provider = app.account?.plan ?? "Codex"
        repairs = Set(history.repairQueue ?? []).intersection(files.map { MaterialDream.reference($0) })
    }

    /// Only the explicit opt-in on the confirmation sheet adds prior versions
    /// to this one-shot grant. All added files undergo the same live checks.
    func originals(for id: UUID?) -> [MaterialRecord] {
        guard let item = comparisons.first(where: { $0.id == id }) else { return [] }
        return item.sources.sorted().compactMap { originals[$0] }
    }

    func compare(with id: UUID?) {
        guard !used else { return }
        target = id
        files = selectedFiles + originals(for: id)
    }

    // Return all projects backed by the approved versions, even those not
    // named by a single-subject correction. Attaching them is a separate choice.
    func reviewIDs(_ receipt: DreamEntry) -> Set<UUID> {
        let scope = Set(files.map { MaterialDream.reference($0) })
        let existing = comparisons.filter { $0.sources.isSubset(of: scope) }.map(\.id)
        return Set(existing).union((receipt.inserted + receipt.updated).compactMap(UUID.init(uuidString:)))
    }

    func valid(_ app: JarvisStore, history: DreamHistory) -> Bool {
        used && !Task.isCancelled && !files.isEmpty && app.homeAccess == .full && app.account?.signedIn == true
            && account == DreamCompletion.generationForScope && provider == (app.account?.plan ?? "Codex")
            && version == (history.mutationVersion ?? 0) && !DreamTransaction.hasPending(home: app.home)
            && app.materials.store.current(files)
    }

    func consume(_ app: JarvisStore, history: DreamHistory) throws {
        guard !used else { throw MemoryTools.Issue.unavailable }
        used = true
        guard valid(app, history: history), Set(files.map(\.id)).count == files.count,
              files.allSatisfy({ record in
                  let ref = MaterialDream.reference(record)
                  return MaterialDream.supports(record) && record.dreamChangedAt != nil &&
                      history.revokedRefs?.contains(ref) != true && !history.isSuspended(ref)
                      && repairs.contains(ref) == (history.repairQueue?.contains(ref) == true)
              }) else { throw MemoryTools.Issue.unavailable }
    }
}
