import Foundation

/// The sheet owns this value until the user confirms. It is consumed even on
/// failure. Neither a scheduler tick, a saved ticket nor a retry can mint it.
@MainActor final class MaterialApproval: Identifiable {
    let id = UUID()
    let files: [MaterialRecord]
    let skipped: [MaterialRecord]
    let repairs: Set<String>
    let version: Int
    let account: String
    let provider: String
    private var used = false

    init(_ files: [MaterialRecord], history: DreamHistory, app: JarvisStore, skipped: [MaterialRecord] = []) {
        self.files = files
        self.skipped = skipped
        version = history.mutationVersion ?? 0
        account = DreamCompletion.generationForScope
        provider = app.account?.plan ?? "Codex"
        repairs = Set(history.repairQueue ?? []).intersection(files.map { MaterialDream.reference($0) })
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
