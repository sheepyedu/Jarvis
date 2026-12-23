import Foundation

/// Work conversations and scoped Home endpoints form local groups. Imported Orca routes remain explicitly linked
/// with their own permissions. A caption never doubles as an address or a permission.
struct WorkPeerGroup: Codable, Hashable, Sendable {
    var id = UUID()
    var name = ""
    func title(_ english: Bool) -> String {
        name.isEmpty ? (english ? "Collaboration group" : "协作组") : name
    }
}

struct WorkPeerStamp: Codable, Hashable, Sendable {
    let sender: UUID
    let provider: WorkAgent
    let title: String
    let group: UUID?
}

/// Serialize host-owned ACL changes. A late completion from an old graph must never
/// reinstall its grants after a newer disconnect. Ordinary board edits do not wake another AI.
@MainActor enum WorkGroupBoards {
    private static var tail: Task<Void, Never>?
    private static var generation = UUID()

    static func schedule(_ members: [WorkSession], ensure: Bool) {
        guard !members.isEmpty else { return }
        let participants = members.map { ($0.node, $0.agent, $0) }
        let prior = tail, token = UUID()
        generation = token
        tail = Task { @MainActor in
            defer { if generation == token { tail = nil } }
            await prior?.value
            let host = participants[0].0
            do {
                guard participants.allSatisfy({ $0.0.remote == host.remote }) else { throw WorkIssue.failed }
                for (node, agent, member) in participants {
                    if member.node == node && !member.sharing {
                        try await member.startSharing(node.remote)
                    } else if member.node == node {
                        try await node.register(provider: agent.rawValue, title: agent.title + " · " + String(node.id.uuidString.prefix(8)))
                    }
                }
                let list = participants.map { $0.0.actorID }
                let result = try await host.call("session.boards", ["members": list, "ensure": ensure], host: true)
                guard result["boards"] is [String] else { throw WorkIssue.failed }
                for (node, _, member) in participants where member.node == node {
                    member.boardSyncIssue = false
                }
            } catch {
                for (node, _, member) in participants where member.node == node {
                    member.boardSyncIssue = true
                }
            }
        }
    }

    static func flush() async {
        while let current = tail {
            await current.value
            if Task.isCancelled { return }
        }
    }
}

@MainActor extension WorkSession {
    /// Read the full component, including a chain created with the old pairwise model.
    var localGroup: [WorkSession] {
        var found = [self]
        var seen: Set<UUID> = [address]
        var next = 0
        while next < found.count {
            let current = found[next]
            next += 1
            for route in current.links.keys where !route.external {
                guard let peer = WorkTabs.shared.target(route), peer.links[current.route] != nil,
                    seen.insert(peer.address).inserted else { continue }
                found.append(peer)
            }
        }
        return found
    }

    var groupCaption: String { (peerGroup ?? WorkPeerGroup()).title(memoryApp?.english ?? JarvisLanguage.english) }

    func groupConflict(with other: WorkSession) -> Bool {
        other.memoryScope != memoryScope || other.collaborationHost != collaborationHost || other.homeEditor || homeEditor
    }

    @discardableResult func connect(_ other: WorkSession) -> Bool {
        guard other !== self, other.address != address else { return false }
        var seen = Set<UUID>()
        let participants = (localGroup + other.localGroup).filter { seen.insert($0.address).inserted }
        guard participants.count <= 25, participants.allSatisfy({ !groupConflict(with: $0) }) else { return false }
        let group = peerGroup ?? other.peerGroup ?? WorkPeerGroup()
        for member in participants {
            member.peerGroup = group
            for participant in participants where participant !== member {
                member.links[participant.route] = participant.tabTitle
            }
        }
        WorkGroupBoards.schedule(participants, ensure: true)
        return true
    }

    func renameGroup(_ name: String) {
        guard var group = peerGroup else { return }
        group.name = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(56))
        for member in localGroup { member.peerGroup = group }
    }

    /// Snapshot hand-offs rejoin only exact local identities persisted with a common group.
    func rejoinLocalGroup() {
        guard let group = peerGroup else { return }
        if let peer = WorkTabs.shared.participants.first(where: {
            $0 !== self && $0.peerGroup?.id == group.id && $0.address != address
        }) {
            _ = peer.connect(self)
        }
    }

    private func dropPeer(_ peer: WorkRoute) {
        links[peer] = nil
        inbox.removeAll { $0.from == peer }
        receipts = receipts.filter { $0.value.from != peer }
    }

    func leaveGroup() {
        let previous = localGroup
        let remaining = previous.filter { $0 !== self }
        let hadMembership = peerGroup != nil || links.keys.contains(where: { !$0.external })
        for member in remaining {
            member.dropPeer(route)
            if remaining.count == 1 { member.peerGroup = nil }
        }
        for removed in Array(links.keys) where !removed.external { dropPeer(removed) }
        peerGroup = nil
        if hadMembership {
            WorkGroupBoards.schedule([self], ensure: false)
            WorkGroupBoards.schedule(remaining, ensure: remaining.count > 1)
        }
    }

    func unlink(_ endpoint: WorkRoute) {
        if endpoint.external {
            NativeDestinations.shared.forget(endpoint.id)
            dropPeer(endpoint)
        } else if let other = WorkTabs.shared.target(endpoint), other.links[route] != nil {
            other.leaveGroup()
        } else {
            dropPeer(endpoint)
        }
    }

    func disconnect() {
        authorizeSender(nil)
        NativeDestinations.shared.removeBindings(for: node)
        leaveGroup()
        for endpoint in Array(links.keys) { unlink(endpoint) }
        inbox.removeAll()
        receipts.removeAll()
    }

    func ensureBoard() async throws {
        let initial = node
        WorkGroupBoards.schedule(localGroup, ensure: true)
        await WorkGroupBoards.flush()
        guard !Task.isCancelled, node == initial, !boardSyncIssue, sharing else {
            throw JarvisNode.Failure.service(JarvisLanguage.text(
                "公告板同步失败，请检查本机连接或 SSH 配置。", "Check the local connection or SSH settings and retry."))
        }
    }
}
