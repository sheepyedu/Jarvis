import AppKit
import CryptoKit
import Foundation

/// A user-created exchange directory is the only surface shared with external
/// tools. No external process receives a memory tool or a database path.
@MainActor final class SharedDirectory: ObservableObject {
    struct Export: Identifiable, Codable {
        // Missing channel is a build-48 export. Its sentinel remains valid.
        var channel: UUID?
        var id: String { channel?.uuidString ?? (owner.uuidString + "|" + doc) }
        let owner: UUID
        let doc: String
        let remote: String
        let folder: URL
        var through: Int
        var node: JarvisNode { JarvisNode(id: owner, remote: remote) }
    }
    static let shared = SharedDirectory()
    private static let preference = "jarvis.workspace.exports"
    @Published private(set) var bindings = [String: Export]()
    @Published private(set) var failures = [String: String]()
    private var refreshing = Set<String>()
    private var polling: Task<Void, Never>?
    private init() {}
    func resume() {
        guard polling == nil else { return }
        if let bytes = UserDefaults.standard.data(forKey: Self.preference),
            let records = try? JSONDecoder().decode([String: Export].self, from: bytes)
        {
            bindings = records
        }
        polling = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                if let self {
                    for row in self.bindings.values { await self.refresh(row) }
                }
                try? await Task.sleep(for: .seconds(30))
            }
        }
    }
    private func save() {
        guard let bytes = try? JSONEncoder().encode(bindings) else { return }
        UserDefaults.standard.set(bytes, forKey: Self.preference)
    }
    func stop(_ id: String) {
        bindings[id] = nil
        failures[id] = nil
        save()
    }
    func stopAll(_ node: JarvisNode) {
        for row in bindings.values where row.node == node { stop(row.id) }
    }
    func records(_ node: JarvisNode, doc: String) -> [Export] {
        bindings.values.filter { $0.node == node && $0.doc == doc }.sorted { $0.folder.path < $1.folder.path }
    }
    func share(_ node: JarvisNode, doc: String, in parent: URL, reveal: Bool = true) async throws {
        let dir = parent.resolvingSymlinksInPath().appendingPathComponent("Jarvis-" + UUID().uuidString)
        guard !dir.path.hasPrefix(ConnectorBridge.home.resolvingSymlinksInPath().path + "/") else {
            throw JarvisNode.Failure.service("protected_directory")
        }
        try FileManager.default.createDirectory(
            at: dir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        try FileManager.default.createDirectory(
            at: dir.appendingPathComponent("Updates"), withIntermediateDirectories: false,
            attributes: [.posixPermissions: 0o700])
        let item = Export(channel: UUID(), owner: node.id, doc: doc, remote: node.remote, folder: dir, through: -1)
        try Data(item.id.utf8).write(to: dir.appendingPathComponent(".jarvis-share"), options: .withoutOverwriting)
        bindings[item.id] = item
        save()
        await refresh(item)
        if let failure = failures[item.id] { throw JarvisNode.Failure.service(failure) }
        guard bindings[item.id] != nil else { throw WorkIssue.authorization }
        if reveal { NSWorkspace.shared.activateFileViewerSelecting([dir]) }
    }
    private func valid(_ item: Export) -> Bool {
        guard bindings[item.id]?.folder == item.folder,
            item.folder.lastPathComponent.hasPrefix("Jarvis-"),
            item.folder.resolvingSymlinksInPath().standardizedFileURL.path == item.folder.standardizedFileURL.path,
            (try? LocalConnector.read(item.folder.appendingPathComponent(".jarvis-share"), max: 1024))
                == Data(item.id.utf8)
        else { return false }
        let updates = item.folder.appendingPathComponent("Updates")
        return (try? updates.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == false
    }
    func refresh(_ item: Export) async {
        guard refreshing.insert(item.id).inserted else { return }
        defer { refreshing.remove(item.id) }
        do {
            guard valid(item) else { throw JarvisNode.Failure.service("shared_directory_changed") }
            let node = item.node
            let list = try await node.call("doc.list")
            guard
                let info = (list["items"] as? [JarvisNode.Object])?.first(where: { $0["id"] as? String == item.doc }),
                (info["roles"] as? [String: String])?[node.actorID] == "owner"
            else {
                stop(item.id)
                return
            }
            let root = item.folder
            if info["rev"] as? Int != item.through {
                var through = 0
                var chapters = [String: (Int, String)]()
                repeat {
                    let page = try await node.call(
                        "doc.read", ["doc": item.doc, "after": through, "reader": "export"], host: true)
                    for change in page["changes"] as? [JarvisNode.Object] ?? [] {
                        guard let section = change["section"] as? String, !section.hasPrefix("attachment:"),
                            let body = change["body"] as? String, let rev = change["rev"] as? Int
                        else { continue }
                        chapters[section] = (rev, body)
                    }
                    let last = page["through"] as? Int ?? 0
                    if through == last { break }
                    through = last
                } while through < (info["rev"] as? Int ?? 0)
                let title = info["title"] as? String ?? JarvisLanguage.text("奇异点", "Oddot")
                let flat = chapters.sorted { $0.value.0 < $1.value.0 }.map { "## " + $0.key + "\n\n" + $0.value.1 }
                let markdown =
                    "# " + title + "\n\nRevision " + String(through) + "\n\n" + flat.joined(separator: "\n\n") + "\n"
                guard valid(item) else { return }
                let snapshot = root.appendingPathComponent("Workspace.md")
                if (try? snapshot.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true {
                    throw JarvisNode.Failure.service("unsafe_snapshot")
                }
                try Data(markdown.utf8).write(to: snapshot, options: .atomic)
                try FileManager.default.setAttributes([.posixPermissions: 0o400], ofItemAtPath: snapshot.path)
                bindings[item.id]?.through = through
                save()
            }
            let incoming = root.appendingPathComponent("Updates")
            let files = try FileManager.default.contentsOfDirectory(
                at: incoming, includingPropertiesForKeys: [.isRegularFileKey])
            for file in files.filter({ $0.pathExtension == "ready" }).sorted(by: { $0.path < $1.path }).prefix(32) {
                guard valid(item), UUID(uuidString: file.deletingPathExtension().lastPathComponent) != nil,
                    let raw = try? LocalConnector.read(file, max: 64000),
                    let text = String(data: raw, encoding: .utf8),
                    !text.isEmpty
                else { continue }
                var packet: JarvisNode.Object = [
                    "doc": item.doc, "section": JarvisLanguage.text("外部 · 待核对","External · Review needed"), "body": text, "append": true,
                ]
                let key: String
                if let channel = item.channel {
                    packet["exchange"] = channel.uuidString
                    key = WorkLaunch.digest([item.id, file.lastPathComponent])
                } else {
                    key = WorkLaunch.digest([item.id, file.lastPathComponent, text])
                }
                let response = try await node.call("doc.update", packet, request: "exchange-" + key, host: true)
                if response["status"] as? String == "saved", valid(item),
                    (try? LocalConnector.read(file, max: 64000)) == raw
                {
                    let received = file.appendingPathExtension("received")
                    if FileManager.default.fileExists(atPath: received.path) {
                        guard (try? LocalConnector.read(received, max: 64000)) == raw else {
                            throw JarvisNode.Failure.service("receipt_mismatch")
                        }
                        // Preserve the second copy separately if the user resubmits.
                        try FileManager.default.moveItem(
                            at: file, to: file.appendingPathExtension(UUID().uuidString + ".received"))
                    } else {
                        try FileManager.default.moveItem(at: file, to: received)
                    }
                }
            }
            failures[item.id] = nil
        } catch { failures[item.id] = error.localizedDescription }
    }
}
