import Foundation

/// The sheet owns this value until the user confirms. It is consumed even on
/// failure. Neither a scheduler tick, a saved ticket nor a retry can mint it.
@MainActor final class MaterialApproval: Identifiable {
    let id = UUID()
    let selectedFiles: [MaterialRecord]
    var files: [MaterialRecord] { includeOriginals ? selectedFiles + related : selectedFiles }
    private var includeOriginals = false
    struct Comparison: Identifiable {
        let id: UUID
        let title, previous, excerpt: String
    }
    let comparisons: [Comparison]
    let related: [MaterialRecord]
    let skipped: [MaterialRecord]
    let repairs: Set<String>
    let version: Int
    let account: String
    let provider: String
    private var used = false

    init(_ files: [MaterialRecord], history: DreamHistory, app: JarvisStore, skipped: [MaterialRecord] = [],
         projects: [MemoryRecord] = [], excerpts: [String: String] = [:], available: [MaterialRecord] = []) {
        selectedFiles = files
        self.skipped = skipped
        let selected = Set(files.map { MaterialDream.reference($0) })
        let candidates = available.filter { file in
            let ref = MaterialDream.reference(file)
            return !selected.contains(ref) && !history.blocksRead(ref) &&
                history.seen[ref]?.source == MaterialDream.source && history.seen[ref]?.at == file.dreamChangedAt
        }
        let eligible = selected.union(candidates.map { MaterialDream.reference($0) })
        let imports = history.materialSources
        var required = Set<String>()
        comparisons = projects.compactMap { project in
            guard let excerpt = excerpts[project.title] else { return nil }
            let sources = project.sourceReferences.intersection(imports)
            guard !sources.isEmpty, sources.isSubset(of: eligible) else { return nil }
            required.formUnion(sources)
            return Comparison(id: project.id, title: project.title, previous: project.body, excerpt: excerpt)
        }
        related = candidates.filter { required.contains(MaterialDream.reference($0)) }
        version = history.mutationVersion ?? 0
        account = DreamCompletion.generationForScope
        provider = app.account?.plan ?? "Codex"
        repairs = Set(history.repairQueue ?? []).intersection(files.map { MaterialDream.reference($0) })
    }

    /// Only the explicit opt-in on the confirmation sheet adds prior versions
    /// to this one-shot grant. All added files undergo the same live checks.
    func includeRelated() {
        guard !used else { return }
        includeOriginals = true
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
