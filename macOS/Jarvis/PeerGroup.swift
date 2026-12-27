import Foundation

/// Work conversations and scoped Home endpoints form local groups. Imported Orca routes remain explicitly linked
/// with their own permissions. A caption never doubles as an address or a permission.
struct WorkPeerGroup: Codable, Hashable, Sendable {
    var id = UUID()
    var name = ""
    var runtimeID: String?
    var owner: UUID?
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

    static func schedule(_ members: [WorkSession], ensure: Bool, enroll: Set<UUID> = []) {
        guard !members.isEmpty else { return }
        // The execution host is member metadata. Group ACLs live on this Mac,
        // including when every member runs on a different SSH server.
        let localHub = members.count > 1 || members.contains { $0.remoteServerID != nil || $0.peerGroup != nil }
        let participants = members.map { (localHub ? JarvisNode(id:$0.address,remote:"") : $0.node, $0.agent, $0) }
        let prior = tail, token = UUID()
        generation = token
        tail = Task { @MainActor in
            defer { if generation == token { tail = nil } }
            await prior?.value
            let host = participants[0].0
            do {
                for (node, agent, member) in participants {
                    guard member.address == node.id, member.canCollaborate else { throw WorkIssue.authorization }
                    if !member.sharing || member.node != node {
                        try await member.startSharing(node.remote)
                    } else {
                        try await node.register(provider: agent.rawValue, title: member.teamName, host:member.executionHost, kind:member.teamKind, memory:member.memoryScope.mode.rawValue)
                    }
                }
                let list = participants.map { $0.0.actorID }
                guard participants.allSatisfy({ $0.2.node == $0.0 && $0.2.canCollaborate }) else { throw WorkIssue.authorization }
                var args: JarvisNode.Object = ["members":list,"ensure":ensure]
                if ensure, var group = members.first?.peerGroup,
                   group.runtimeID != nil || members.contains(where:{ $0.remoteServerID != nil || $0.memoryScope != members[0].memoryScope }) {
                    let ownerID = group.owner ?? members.first(where:{ $0.homeThread != nil })?.address
                        ?? members.first(where:{ $0.remoteServerID == nil })?.address ?? host.id
                    let owner = JarvisNode(id:ownerID,remote:host.remote)
                    if group.runtimeID == nil {
                        let created = try await owner.call("team.create",["name":group.title(JarvisLanguage.english),
                            "members":members.map(\.teamFields)],request:"group-" + group.id.uuidString,host:true)
                        guard let team = created["id"] as? String else { throw WorkIssue.failed }
                        group.runtimeID = team; group.owner = ownerID
                        for member in members where member.peerGroup?.id == group.id { member.peerGroup = group }
                    }
                    guard let team = group.runtimeID else { throw WorkIssue.failed }
                    let info = try await owner.call("team.show",["team":team],host:true)
                    let existing = (info["members"] as? [JarvisNode.Object] ?? []).compactMap { $0["id"] as? String }
                    for member in members where !existing.contains(member.node.actorID) && member.peerGroup?.id == group.id {
                        // Viewing a stale snapshot or reopening a board is never
                        // authority to restore a previously revoked membership.
                        guard enroll.contains(member.address) else { throw WorkIssue.authorization }
                        var fields = member.teamFields
                        fields["team"] = team
                        _ = try await owner.call("team.member.add",fields,host:true)
                    }
                    args["team"] = team
                }
                let result = try await host.call("session.boards",args,host:true)
                guard result["boards"] is [String] else { throw WorkIssue.failed }
                for (node, _, member) in participants where member.node == node {
                    member.boardSyncIssue = false
                }
            } catch {
                for (node, _, member) in participants where member.address == node.id {
                    member.boardSyncIssue = true
                }
            }
        }
    }

    static func mutate(_ node: JarvisNode, _ group: WorkPeerGroup, _ op:String, _ fields:JarvisNode.Object,
                       remaining:[WorkSession] = []) {
        guard let key = group.runtimeID, let owner = group.owner else { return }
        let prior = tail, token = UUID()
        generation = token
        tail = Task { @MainActor in
            defer { if generation == token { tail = nil } }
            await prior?.value
            var authority = JarvisNode(id:owner,remote:node.remote)
            do {
                if op == "team.member.remove" && owner == node.id {
                    guard let successor = remaining.first else { return }
                    _ = try await authority.call("team.transfer",["team":key,"member":successor.node.actorID],host:true)
                    authority = successor.node
                }
                _ = try await authority.call(op, fields.merging(["team":key]) { _,new in new }, host:true)
            } catch {
                for member in WorkTabs.shared.participants where member.peerGroup?.id == group.id { member.boardSyncIssue = true }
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
    var restrictedPeerTurn: Bool {
        guard let note = peerTurn else { return false }
        guard let sender = WorkTabs.shared.target(note.from) else { return true }
        return sender.memoryScope != memoryScope || sender.executionHost != executionHost
    }
    var teamKind: String { homeThread != nil ? "home" : (remoteServerID == nil ? "local_work" : "remote_ssh") }
    var teamFields: JarvisNode.Object {
        ["member":node.actorID, "display_name":teamName, "host":executionHost, "provider":agent.rawValue,
         "directory":remoteDirectory ?? folder?.path ?? "", "memory_scope":memoryScope.mode.rawValue,"kind":teamKind]
    }
    func renameMember(_ name:String) {
        displayName = String(name.trimmingCharacters(in:.whitespacesAndNewlines).prefix(80))
        for peer in localGroup where peer !== self { peer.links[route] = teamName }
        if let group = peerGroup {
            WorkGroupBoards.mutate(node,group,"team.member.rename",["member":node.actorID,"display_name":teamName])
        }
    }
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
        other.homeEditor || homeEditor || !canCollaborate || !other.canCollaborate
            || (peerGroup?.runtimeID != nil && other.peerGroup?.runtimeID != nil && peerGroup?.id != other.peerGroup?.id)
    }

    @discardableResult func connect(_ other: WorkSession, restoring:Bool = false) -> Bool {
        guard other !== self, other.address != address else { return false }
        var seen = Set<UUID>()
        let participants = (localGroup + other.localGroup).filter { seen.insert($0.address).inserted }
        guard participants.count <= 25, participants.allSatisfy({ !groupConflict(with: $0) }) else { return false }
        let group = other.peerGroup?.runtimeID != nil ? other.peerGroup! : peerGroup ?? other.peerGroup ?? WorkPeerGroup()
        for member in participants {
            member.peerGroup = group
            for participant in participants where participant !== member {
                member.links[participant.route] = participant.tabTitle
            }
        }
        WorkGroupBoards.schedule(participants, ensure:true,enroll:restoring ? [] : Set(participants.map(\.address)))
        return true
    }

    func renameGroup(_ name: String) {
        guard var group = peerGroup else { return }
        group.name = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(56))
        for member in localGroup { member.peerGroup = group }
        WorkGroupBoards.mutate(node,group,"team.rename",["name":group.title(JarvisLanguage.english)])
    }

    /// Snapshot hand-offs rejoin only exact local identities persisted with a common group.
    func rejoinLocalGroup() {
        guard let group = peerGroup else { return }
        if let peer = WorkTabs.shared.participants.first(where: {
            $0 !== self && $0.peerGroup?.id == group.id && $0.address != address
        }) {
            _ = peer.connect(self,restoring:true)
        }
    }

    private func dropPeer(_ peer: WorkRoute) {
        links[peer] = nil
        inbox.removeAll { $0.from == peer }
        receipts = receipts.filter { $0.value.from != peer }
    }

    func leaveGroup(runtimeUpdated:Bool = false) {
        if remoteServerID != nil { RemoteRuntimeClient.shared.closePeer(address) }
        let previous = localGroup
        let remaining = previous.filter { $0 !== self }
        let hadMembership = peerGroup != nil || links.keys.contains(where: { !$0.external })
        if !runtimeUpdated, let group = peerGroup, group.runtimeID != nil {
            WorkGroupBoards.mutate(node,group,"team.member.remove",["member":node.actorID],remaining:remaining)
            if group.owner == address {
                for peer in remaining { peer.peerGroup?.owner = remaining.first?.address }
            }
        }
        for member in remaining {
            member.dropPeer(route)
            if remaining.count == 1 && member.peerGroup?.runtimeID == nil { member.peerGroup = nil }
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
        let initial = address
        WorkGroupBoards.schedule(localGroup, ensure: true)
        await WorkGroupBoards.flush()
        guard !Task.isCancelled, address == initial, !boardSyncIssue, sharing else {
            throw JarvisNode.Failure.service(JarvisLanguage.text(
                "公告板同步失败，请检查本机服务和协作权限。", "Check the local service and collaboration access, then retry."))
        }
    }
}
