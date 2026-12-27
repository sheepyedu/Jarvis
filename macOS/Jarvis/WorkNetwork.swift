import Foundation
import SwiftUI

enum OrcaConsent {
    static var allowed: Bool {
        #if JARVIS_WORK_TEST && JARVIS_ASSISTANT_FIXTURE
        true
        #else
        guard let rule = try? ConnectorTiming.load(ConnectorBridge.home)["orca"] else { return false }
        return rule.enabled && rule.orcaLink == true &&
          !FileManager.default.fileExists(atPath: ConnectorBridge.home.appendingPathComponent("local_agents/paused").path)
        #endif
    }
}

struct WorkHost: Identifiable, Hashable {
    let id: String
    let name: String
    static let local = Self(id: "local", name: "Mac")
}
struct WorkRoute: Identifiable, Hashable, Codable, Sendable {
    let environment: String
    let session: String
    var id: String {
        if !external { return session }
        return "jarvis_session_id:" + String(WorkLaunch.digest(["orca",environment,"chat",session]).prefix(32))
    }
    static func native(_ uuid: UUID) -> Self {
        .init(environment: "jarvis", session: "jarvis_session_id:" + uuid.uuidString)
    }
    var external: Bool { session.hasPrefix("orca_session_id:") }
}

struct WorkDelivery: Identifiable, Codable, Sendable {
    let id: String
    let route: WorkRoute
    var state: String
    var detail: String
    var waiting: Bool { ["accepted", "timed_out"].contains(state) }
    var success: Bool { state == "done" && detail.hasPrefix("success") }
    static func accepted(_ obj: WorkBridge.Dict, _ route: WorkRoute) throws -> Self {
        guard route.external,obj["status"] as? String == "accepted", let receipt = obj["receipt"] as? WorkBridge.Dict,
            let target = receipt["orcaSessionId"] as? String, "orca_session_id:" + target == route.session,
            let ticket = receipt["requestId"] as? String, !ticket.isEmpty
        else { throw WorkIssue.failed }
        return .init(id: ticket, route: route, state: "accepted", detail: receipt["delivery"] as? String ?? "")
    }
    func checked(_ obj: WorkBridge.Dict) throws -> Self {
        guard let status = obj["status"] as? String,
            ["done", "timed_out", "fenced", "unproven", "refused"].contains(status),
            obj["requestId"] as? String == id,
            let recipient=obj["orcaSessionId"] as? String,route.session=="orca_session_id:"+recipient
        else { throw WorkIssue.failed }
        let outcome = obj["outcome"] as? String ?? obj["stage"] as? String ?? obj["reason"] as? String ?? ""
        return .init(
            id: id, route: route, state: status,
            detail: outcome + (obj["turn"] as? String == "shared" ? " · shared" : ""))
    }
    func label(_ en: Bool) -> String {
        switch state {
        case "accepted": return en ? "Accepted" : "已接收，等待执行"
        case "timed_out": return en ? "Still pending" : "仍在等待"
        case "done" where success: return en ? "Completed" : "已完成"
        case "done": return en ? "Turn ended" : "本轮已结束"
        case "fenced": return en ? "Session replaced" : "会话已更换"
        case "refused": return en ? "Refused" : "已拒绝"
        default: return en ? "Delivery unconfirmed" : "投递未确认"
        }
    }
}

extension WorkBridge {
    static func environments() async throws -> [WorkHost] {
        let data = try await invoke("orca", ["environment", "list", "--json"])
        guard let result = dict(data)?["result"] as? Dict, let rows = result["environments"] as? [Dict] else {
            throw WorkIssue.failed
        }
        return [.local]
            + rows.compactMap {
                guard let id = $0["id"] as? String, let name = $0["name"] as? String, !id.isEmpty && id != "local"
                else { return nil }
                return WorkHost(id: id, name: name)
            }
    }
    static func deliver(_ message: String, to route: WorkRoute, now: Bool = false) async throws -> WorkDelivery {
        guard route.external, !message.isEmpty, !message.utf8.contains(0), message.utf8.count < 32000 else {
            throw WorkIssue.failed
        }
        let args = ["agent", "send", "--id", route.session, "--text=" + message] + (now ? ["--now"] : [])
        let response = try await orca(args, environment: route.environment)
        return try WorkDelivery.accepted(response, route)
    }
    static func wait(_ receipt: WorkDelivery, seconds:Int=5) async throws -> WorkDelivery {
        guard receipt.route.external, receipt.waiting else { return receipt }
        let response = try await orca(
            ["agent", "wait", receipt.id, "--timeout", String(seconds)], environment: receipt.route.environment, wait: true)
        return try receipt.checked(response)
    }
}

/// Session addresses belong to a conversation, not to a CLI binary or a working directory.
/// No process/session is resumed just because an ID was read.
@MainActor final class WorkTabs: ObservableObject {
    static let shared = WorkTabs()
    @Published var other: [WorkSession] = []
    @Published var selected: UUID?
    let paneDrag = PaneDrag()
    @Published var split = WorkSplit()
    @Published var homeTeams: [UUID: WorkSession] = [:]
    var participants: [WorkSession] { all + homeTeams.values.filter { $0.memoryApp != nil } }
    var all: [WorkSession] { [WorkSession.shared] + other }
    var visible: [WorkSession] {
        let first = WorkSession.shared
        return selected == nil || other.isEmpty || !first.lines.isEmpty || first.unsettled ||
            first.memoryApp?.workDraft.isEmpty == false || !first.desktop.turns.isEmpty || !first.links.isEmpty ? all : other
    }
    var current: WorkSession { other.first { $0.tab == selected } ?? .shared }
    var busy: Bool {
        all.contains { $0.unsettled }
    }

    @discardableResult func add(from parent: WorkSession, team: Bool = false) -> WorkSession {
        let child = WorkSession(defaults: parent.defaults)
        child.memoryApp = parent.memoryApp
        child.surface=parent.surface
        child.update(agent: parent.agent, directory: parent.folder)
        other.append(child)
        selected = child.tab
        if team { parent.connect(child) }
        return child
    }
    func close(_ tab: WorkSession) {
        guard !tab.busyClosing else { return }
        let wasCurrent=current === tab
        let survivor = panes.first { $0 !== tab }
        split.remove(tab.tab)
        let next=survivor ?? visible.first { $0 !== tab }
        tab.desktop.cancel()
        tab.tty.discard()
        tab.disconnect()
        WorkHistory.shared.remember(tab)
        tab.dropAllAttachments()
        if tab === WorkSession.shared {tab.clearClosedTab()}
        else {other.removeAll { $0 === tab }}
        if wasCurrent { selected = next === WorkSession.shared ? nil : next?.tab }
    }
    func target(_ route: WorkRoute) -> WorkSession? { participants.first { $0.route == route } }
}

struct WorkLocalReceipt {
    let from: WorkRoute
    var state: String
    var reply: String = ""
    var request: String = ""
    var digest: String = ""
}

struct WorkNote: Identifiable {
    let id = UUID()
    let date = Date()
    let from: WorkRoute
    let text: String
    let stamp: WorkPeerStamp
    let visited: Set<UUID>
    let access: WorkAccess
    let provider: WorkAgent
}

extension WorkSession {
    var route: WorkRoute { WorkRoute.native(address) }
    var tabTitle: String {
        if !displayName.isEmpty { return displayName }
        if let homeThread { return JarvisLanguage.text("奇异点", "Oddot") + " · " + String(homeThread.uuidString.prefix(8)) }
        return lines.first(where: { $0.mine })?.text.components(separatedBy: "\n").first ?? folder?.lastPathComponent
            ?? agent.title
    }
    var latest: WorkJournal? { lines.reversed().lazy.compactMap { self.journals[$0.id] }.first }

    /// The sender is authenticated by the local turn, never parsed from the text.
    func receive(_ text: String, from source: WorkRoute, request: String = "") -> String {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, text.utf8.count <= 8192,
              request.utf8.count <= 128, !text.utf8.contains(0) else { return "refused" }
        guard links[source] != nil, let sender = WorkTabs.shared.target(source),
              sender !== self, sender.links[route] != nil else { return "not linked" }
        guard !groupConflict(with: sender), sender.toolsEnabled, toolsEnabled else { return "scope mismatch or tools disabled" }
        if let homeThread {
            guard let app = memoryApp, app.effectiveHomeAccess == .full,
                  app.desk.chats.contains(where:{ $0.id == homeThread && !$0.archived }) else { return "unavailable" }
        }
        guard !WorkHistory.shared.isArchived(address), !WorkHistory.shared.isArchived(sender.address)
        else { return "unavailable" }
        guard folder != nil else { return "recipient needs a working folder" }
        let signature = WorkLaunch.digest([source.id, text])
        if !request.isEmpty, let (ticket, receipt) = receipts.first(where: {
            $0.value.from == source && $0.value.request == request
        }) {
            guard receipt.digest == signature else { return "request ID conflict" }
            return receipt.state + " · request " + ticket.uuidString
        }
        var visited = sender.peerTurn?.visited ?? []
        visited.insert(sender.address)
        guard !visited.contains(address), visited.count <= 8 else {
            return "Already in this exchange. Reply directly and your answer will be in the original receipt."
        }
        guard inbox.count < 30 else { return "busy" }
        let stamp = WorkPeerStamp(sender: sender.address, provider: sender.agent,
                                  title: String(sender.tabTitle.prefix(120)), group: peerGroup?.id)
        let mail = WorkNote(from: source, text: text, stamp: stamp, visited: visited, access: access, provider: agent)
        if receipts.count >= 96 {
            guard let old = receipts.first(where: { !["running","queued"].contains($0.value.state) }) else { return "busy" }
            receipts[old.key] = nil
        }
        receipts[mail.id] = WorkLocalReceipt(from: source, state: "queued", request: request, digest: signature)
        inbox.append(mail)
        processMail()
        return (receipts[mail.id]?.state ?? "failed") + " · request " + mail.id.uuidString
    }

    func discard(_ mail: WorkNote) {
        receipts[mail.id]?.state = "dismissed"
        inbox.removeAll { $0.id == mail.id }
    }

    /// Agent mail is a separate input channel. Never take user draft text, queued cards or
    /// attachments from the composer. Partner authorization is rechecked at hand-off.
    func processMail() {
        guard !active, !acceptingDelivery, handling == nil, pendingTransfers == 0, followUps.isEmpty else { return }
        while !inbox.isEmpty {
            let mail = inbox.removeFirst()
            guard toolsEnabled, access == mail.access, agent == mail.provider,
                  homeThread == nil || memoryApp?.effectiveHomeAccess == .full,
                  links[mail.from] != nil, let other = WorkTabs.shared.target(mail.from),
                  !groupConflict(with: other), other.toolsEnabled, other.links[route] != nil
            else {
                receipts[mail.id]?.state = "refused"
                continue
            }
            peerTurn = mail
            handling = mail.id
            let accepted = submit(mail.text, english: memoryApp?.english ?? JarvisLanguage.english) { [weak self] result in
                guard let self else { return }
                self.handling = nil
                self.peerTurn = nil
                guard self.links[mail.from] != nil else { return }
                switch result {
                case .success(let line):
                    self.receipts[mail.id]?.state = "done"
                    let value = self.lines.first(where: { $0.id == line })?.text ?? ""
                    self.receipts[mail.id]?.reply = String(value.prefix(12000))
                    if let chat = self.homeThread {
                        self.memoryApp?.recordPeer(mail, chat: chat, response: value, journal: self.journals[mail.id])
                    }
                case .failure(let error):
                    self.receipts[mail.id]?.state = error is CancellationError ? "cancelled" : "failed"
                    if let chat = self.homeThread { self.memoryApp?.recordPeer(mail, chat: chat, response: nil, journal: nil) }
                }
            }
            if accepted {
                receipts[mail.id]?.state = "running"
                return
            }
            peerTurn = nil
            handling = nil
            receipts[mail.id]?.state = "failed"
        }
    }

    func peer(_ action: String, _ target: String, _ text: String, _ request: String) async -> String {
        guard active, toolsEnabled, !Task.isCancelled else { return "expired" }
        if remoteServerID != nil || restrictedPeerTurn {
            guard canCollaborate, peerGroup?.runtimeID != nil,
                  ["list","send","wait","doc_list","doc_read","doc_update","doc_ack"].contains(action)
            else { return "Not shared" }
            if action == "list" {
                return localGroup.filter { $0 !== self && $0.peerGroup?.runtimeID == peerGroup?.runtimeID }.map { $0.route.id + " · " + $0.teamName }.joined(separator:"\n")
            }
            if !action.hasPrefix("doc_") {
                guard localGroup.contains(where:{ $0 !== self && $0.peerGroup?.runtimeID == peerGroup?.runtimeID && $0.route.id == target }) else { return "Not linked" }
            }
        }
        // A dispatched turn cannot inherit the local user's broader linked conversations or mail.
        if incomingGrant != nil && !action.hasPrefix("doc_") && action != "memory_search" && action != "runtime" {
            return "No peer context granted for this task."
        }
        if peerTurn != nil && action == "runtime" { return "Reply directly to return your result." }
        if action.hasPrefix("doc_") || action == "runtime" {
            let grant = node
            await WorkGroupBoards.flush()
            guard !boardSyncIssue, active, grant == node, toolsEnabled, !Task.isCancelled else {
                return "Board membership unavailable. Retry after reconnecting."
            }
            return await collaborate(action,target,text,request)
        }
        if action == "memory_search" { return await memoryQuery(target, text, request) }
        if peerTurn != nil && action == "send" && WorkTabs.shared.participants.allSatisfy({ $0.route.id != target }) {
            return "Reply directly to return your result."
        }
        if action == "list" {
            var names = links.map { entry -> String in
                guard let member = WorkTabs.shared.target(entry.key) else { return entry.key.id + " · Orca · " + entry.value }
                return "\(entry.key.id) · \(member.agent.title) · \(member.active ? "busy" : "ready") · \(member.tabTitle.prefix(120))"
            }
            names += siblings.map { $0.id.uuidString + " · " + $0.provider + " · " + $0.status.rawValue }
            return names.sorted().joined(separator: "\n")
        }
        if let relative = siblings.first(where: { $0.id.uuidString == target }), let group = coordinator {
            if action == "read" {
                return group.workers[relative.id]?.latest?.primary?.report ?? relative.result ?? relative.text
            }
            if action == "send", let sibling = group.workers[relative.id], let rpc = sibling.live,
                !text.isEmpty, text.utf8.count <= 8192,
                rpc.control(rpc.snapshot.root, body: "[Peer \(job?.id.uuidString ?? "")] " + text)
            {
                return "submitted"
            }
            return "unavailable"
        }
        guard let destination = links.keys.first(where: { $0.id == target }) else { return "not linked" }
        if !destination.external {
            guard let session = WorkTabs.shared.target(destination), session.links[route] != nil else {
                return "disconnected"
            }
            if action == "read" {
                guard memoryScope.contains(session.memoryScope) else { return "Peer memory scope exceeds this grant" }
                return session.latest?.primary?.report ?? session.lines.last?.text ?? "no activity"
            }
            if action == "send" {
                guard !groupConflict(with:session) else { return "Group unavailable" }
                return session.receive(text, from: route, request: request)
            }
            if action == "wait", let id = UUID(uuidString: request) {
                for _ in 0..<30 {
                    guard active, toolsEnabled, session.toolsEnabled, !groupConflict(with:session), !Task.isCancelled, links[destination] != nil, session.links[route] != nil,
                        let current = session.receipts[id], current.from == route
                    else { return "unknown receipt" }
                    if current.state != "running" && current.state != "queued" { return current.state + " " + current.reply }
                    try? await Task.sleep(for: .milliseconds(160))
                }
                return session.receipts[id]?.state ?? "unknown receipt"
            }
            return "unsupported"
        }
        do {
            switch action {
            case "read":
                let rows = try await WorkBridge.history(destination)
                guard links[destination] != nil else { return "disconnected" }
                return String(
                    rows.suffix(12).map { ($0.mine ? "User: " : "Agent: ") + $0.text }.joined(separator: "\n").suffix(
                        18000))
            case "send":
                guard !text.isEmpty, text.utf8.count <= 8192, !sending, deliveries.count < 50 else {
                    return "refused"
                }
                let token = try await post("[Jarvis Work \(route.id)]\n" + text, to: destination)
                return "accepted · request \(token.id) · use wait"
            case "wait":
                guard let token = deliveries.last(where: { $0.id == request && $0.route == destination }) else {
                    return "unknown receipt"
                }
                let next = try await check(token)
                return next.state + " " + next.detail
            default: return "unsupported"
            }
        } catch { return "outcome unconfirmed; check history, do not resend" }
    }
    var siblings: [WorkLaunch] {
        guard let job, let coordinator else { return [] }
        return coordinator.launches.filter {
            $0.id != job.id && $0.parent == job.parent && $0.profile == job.profile && $0.directory == job.directory
                && $0.memoryScope == job.memoryScope
        }
    }
    func post(_ message: String, to endpoint: WorkRoute, now: Bool = false) async throws -> WorkDelivery {
        guard !sending else { throw WorkIssue.failed }
        sending = true
        defer { sending = false }
        let receipt = try await WorkBridge.deliver(message, to: endpoint, now: now)
        deliveries.append(receipt)
        return receipt
    }
    func check(_ receipt: WorkDelivery) async throws -> WorkDelivery {
        let next = try await WorkBridge.wait(receipt)
        if let i = deliveries.firstIndex(where: { $0.id == receipt.id && $0.route == receipt.route }),
            deliveries[i].waiting
        {
            deliveries[i] = next
        }
        return next
    }
}
