import ApplicationServices
import CryptoKit
import Foundation

/// One bounded result for the Work task list. Ordinary restarts never relaunch these tasks.
struct WorkLaunch: Identifiable, Codable {
    enum Status: String, Codable { case running, succeeded, cancelled, failed }
    let id: UUID
    let parent: UUID
    let chat: UUID
    let profile: String
    let question: UUID
    let round: Int
    let request: String?
    let signature: String
    let provider: String
    let directory: URL
    let level: String
    let text: String
    var started = Date()
    var finished: Date?
    var status: Status = .running
    var failure: String?
    var result: String?
    var journal: WorkJournal?
    var truncated = false
    var memoryScope: WorkMemoryScope?
    var targetID: String?
    var attachmentIDs: [String]?
    var pairedTarget: Bool?
    var remoteServerID: String?
    var remoteDirectory: String?
    var memberID: String?
    var agent: WorkAgent? { WorkAgent(rawValue: provider) }

    // Keep the user's original task for display and idempotency. Only the
    // local worker receives this execution envelope; external chats never do.
    static let executionContext = """
        You are the Work session already started by Jarvis. Perform the assignment here and return the result directly.
        Do not start another Work session or prepare an unsent handoff in place of doing the task.
        Respect the task's limits. If an essential input is missing, begin your reply with [NEEDS_INPUT] and ask for it.
        Assignment:
        """
    mutating func classifyReply(_ reply: String) {
        guard targetID == nil else { return }
        let value = reply.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.hasPrefix("[NEEDS_INPUT]") {
            status = .failed
            failure = "needs_input"
            result = String(value.dropFirst("[NEEDS_INPUT]".count).prefix(65536)).trimmingCharacters(in:.whitespacesAndNewlines)
            return
        }
        let draftRequested = text.range(of:#"(?i)(只.{0,4}草稿|写.{0,4}草稿|起草|拟稿|draft (?:a |an |the )?|prepare a draft)"#, options:.regularExpression) != nil
        guard !draftRequested, value.count < 1500,
            value.range(of:#"(?i)(任务草稿|work.{0,16}草稿|unsent (?:work |task )?draft|work draft)"#, options:.regularExpression) != nil,
            value.range(of:#"(?i)([未没].{0,4}(发送|启动|执行)|unsent|not (?:been )?(?:started|sent|executed))"#, options:.regularExpression) != nil
        else { return }
        status = .failed
        failure = "draft_only"
    }

    func matches(_ home: URL, chat id: UUID) -> Bool {
        chat == id && profile == Self.profileID(home)
    }
    static func profileID(_ home: URL) -> String {
        digest([home.standardizedFileURL.path])
    }
    static func digest(_ fields: [String]) -> String {
        SHA256.hash(data: Data(fields.joined(separator: "\u{0}").utf8)).map { String(format: "%02x", $0) }.joined()
    }
    func page(offset: Int) -> [String: Any] {
        var out: [String: Any] = [
            "id": id.uuidString, "agent": provider, "directory": directory.path, "access": level,
            "sender": "jarvis", "jarvis_id": targetID ?? WorkRoute.native(id).session,
            "transport": targetID == nil ? "cli" : (pairedTarget == true ? "jarvis" : "desktop"),
            "memory_scope": memoryScope?.mode.rawValue ?? "off",
            "memory_sources": memoryScope?.sources.sorted() ?? [],
            "round": round, "status": status.rawValue, "started_at": started.ISO8601Format(),
        ]
        if let remoteServerID {
            out["host"] = "remote:" + remoteServerID
            out["directory"] = remoteDirectory ?? "~"
            out["transport"] = "ssh"
            if failure == "unconfirmed_after_restart" { out["status"] = "unverifiable"; out["liveness"] = "unverifiable" }
        }
        if let memberID { out["target_id"] = memberID; out["jarvis_id"] = memberID }
        if let targetID {
            out["target_id"] = targetID
            out["access"] = pairedTarget == true ? "receiver_controlled" : "external"
        }
        if let journal {
            out["workers"] = journal.children.prefix(32).map {
                ["id": $0.id, "name": $0.title, "status": $0.phase.rawValue, "latest": String($0.note.prefix(400))]
            }
        }
        if let request { out["request_id"] = request }
        if let finished { out["finished_at"] = finished.ISO8601Format() }
        if let failure { out["error"] = failure }
        if let result {
            let slice = result.unicodeScalars.dropFirst(offset).prefix(2001)
            out["result"] = String(slice.prefix(2000))
            if slice.count > 2000 { out["next_offset"] = offset + 2000 }
            if truncated { out["truncated"] = true }
        }
        return out
    }
}

extension WorkSession {
    // The original session and its files stay at the provider. Persist only a
    // bounded, profile-local receipt and never replay a job on ordinary launch.
    func storeDispatch(_ launch:WorkLaunch, app:JarvisStore) {
        guard launch.matches(app.home, chat:launch.chat),
              app.desk.chats.contains(where:{ $0.id == launch.chat && $0.entries.contains(where:{ $0.id == launch.question }) }) else {return}
        var receipt = launch
        receipt.journal = nil
        if let text = launch.result, text.count > 4096 {
            receipt.result = String(text.prefix(4096))
            receipt.truncated = true
        }
        var all = (app.desk.dispatchReceipts ?? []).filter { $0.id != launch.id }
        all.append(receipt)
        app.desk.dispatchReceipts = Array(all.suffix(64))
    }
    func restoreDispatches(from app:JarvisStore) {
        var seen = Set(launches.map(\.id))
        for var item in (app.desk.dispatchReceipts ?? []).suffix(64) where item.matches(app.home,chat:item.chat) {
            guard app.desk.chats.contains(where:{ $0.id == item.chat && $0.entries.contains(where:{ $0.id == item.question }) }),
                  item.agent != nil,seen.insert(item.id).inserted else {continue}
            if item.status == .running {item.status = .failed;item.failure = "unconfirmed_after_restart"}
            if item.status == .succeeded, let text = item.result { item.classifyReply(text) }
            launches.append(item)
        }
    }
    func dispatch(_ item: WorkLaunch, english: Bool, member: WorkSession? = nil, settled: @escaping @MainActor (UUID) -> Void) -> Bool {
        guard let agent = item.agent else { return false }
        guard let app = memoryApp, item.profile == WorkLaunch.profileID(app.home) else { return false }
        let worker = member ?? WorkSession(defaults: defaults, execute: execute)
        if let member {
            guard member.memoryApp === app, member.node.actorID == item.memberID, member.homeThread == nil,
                  member.surface != .desktop, !member.active, member.followUps.isEmpty, member.inbox.isEmpty,
                  member.job == nil, member.agent == agent, member.memoryScope == item.memoryScope,
                  member.folder == item.directory, member.remoteServerID == item.remoteServerID else { return false }
        } else {
            worker.update(agent: agent, directory: item.directory)
            worker.memoryApp = memoryApp
            if let server = item.remoteServerID {
                guard let profile = RemoteHostStore.shared.profile(server),
                      worker.selectHost(profile,directory:item.remoteDirectory) === worker else { return false }
            }
            worker.changeMemory(item.memoryScope ?? .init(mode: .off))
            worker.address = item.id
            worker.surface = .chat
            worker.coordinator = self
            worker.job = item
        }
        guard worker.access.rawValue == item.level else { return false }
        // Do not let a background dispatch inherit the manual editor's working context.
        // The worker owns one CLI call and can be cancelled independently.
        let id = item.id
        let accepted = worker.submit(item.text, english: english) { [weak self] result in
            guard let self, let child = self.workers.removeValue(forKey: id),
                let index = self.launches.firstIndex(where: { $0.id == id && $0.status == .running })
            else { return }
            var launch = self.launches[index]
            launch.finished = Date()
            launch.journal = child.latest
            switch result {
            case .success(let line):
                if let text = child.reply(id: line, provider: agent, directory: launch.directory) {
                    launch.status = .succeeded
                    let prefix = text.unicodeScalars.prefix(65536)
                    launch.result = String(prefix)
                    launch.truncated = prefix.endIndex != text.unicodeScalars.endIndex
                    launch.classifyReply(text)
                } else {
                    launch.status = .failed
                    launch.failure = "no_answer"
                }
            case .failure(let error):
                launch.failure = Self.failureCode(error)
                launch.status = error is CancellationError ? .cancelled : .failed
            }
            if launch.status == .cancelled, let home = self.memoryApp?.home {
                WorkHandoff.remove(item.id, home)
            }
            self.launches[index] = launch
            // Detach before consuming any follow-ups in the normal chat queue.
            if member == nil { child.job = nil; child.coordinator = nil }
            if let app = self.memoryApp {
                self.storeDispatch(launch,app:app)
                WorkHistory.shared.remember(child, dispatch: member == nil ? launch : nil)
            }
            settled(id)
        }
        guard accepted else { return false }
        workers[id] = worker
        launches.append(item)
        storeDispatch(item,app:app)
        WorkHistory.shared.remember(worker, dispatch: member == nil ? item : nil)
        while launches.count > 64,
            let index = launches.firstIndex(where: { $0.status != .running && $0.parent != item.parent })
        {
            launches.remove(at: index)
        }
        return true
    }
    static func failureCode(_ error: Error) -> String {
        switch error {
        case is CancellationError: return "cancelled"
        case WorkIssue.notInstalled: return "not_installed"
        case WorkIssue.timeout: return "timeout"
        case WorkIssue.launch: return "launch_failed"
        case WorkIssue.tooLarge: return "too_large"
        case WorkIssue.noAnswer: return "no_answer"
        case WorkIssue.authorization: return "authorization"
        case WorkIssue.contentRestricted: return "content_restricted"
        default: return "provider_failed"
        }
    }

    func cancelLaunch(_ id: UUID) {
        workers[id]?.cancel()
    }
    func cancelChain(_ parent: UUID) {
        for item in launches where item.parent == parent && item.status == .running {
            cancelLaunch(item.id)
        }
    }
    func forgetChat(_ id: UUID, home: URL) {
        for item in launches where item.matches(home, chat: id) && item.status == .running { cancelLaunch(item.id) }
        launches.removeAll { $0.matches(home, chat: id) }
    }
    func dispatchAccess(_ provider: WorkAgent) -> WorkAccess { levels[provider] ?? (provider == .dsh ? .restricted : .full) }
}

/// One Home request owns its parallel Work calls, receipt queue and follow-up allowance.
/// The task remains attached to the originating chat even if another one becomes visible.
@MainActor final class WorkChain {
    typealias Object = [String: Any]
    static let parallel = 3
    nonisolated static let rounds = 3
    let id = UUID()
    let chat: UUID
    let question: UUID
    let defaultAgent: WorkAgent
    let home: URL
    private let defaultDirectory: URL?
    private let session: WorkSession
    private let policy: UUID
    private let events = AsyncStream<UUID>.makeStream()
    private var tickets: [UUID] = []
    private var observed: Set<UUID> = []
    var deliveredTickets: [UUID] {
        session.launches.filter {
            $0.parent == id && $0.targetID != nil && $0.status == .succeeded
                && ($0.round < round || observed.contains($0.id))
        }.map(\.id)
    }
    private var memoryBounds: [URL: [WorkAgent: [WorkMemoryScope]]] = [:]
    private var initialScopes: [URL: Set<WorkAgent>] = [:]
    private(set) var round = 1
    private(set) var cancelled = false
    private(set) var denyContinuation = false
    private var abandoned = false
    private var createdDesktop = [String:String]()
    private var attemptedCreation = Set<String>()

    func newDesktop(_ app: JarvisStore, _ args:Object) async throws -> Object {
        guard let name = args["provider"] as? String else { return blocked("provider_required") }
        let viaOrca = name == "orca"
        let host = args["host"] as? String ?? "local"
        let tree = args["tree"] as? String ?? ""
        let agentName = viaOrca ? (args["agent"] as? String ?? defaultAgent.rawValue) : name
        guard let provider = WorkAgent(rawValue:agentName), !viaOrca || OrcaConsent.allowed else {return blocked("provider_unavailable")}
        let key = viaOrca ? WorkLaunch.digest([name,host,tree,agentName]) : name
        guard round == 1, accepts(app), app.chatID == chat, !Task.isCancelled else { return blocked("inactive") }
        if let id = createdDesktop[key], let entry = NativeDestinations.shared.targets[id], entry.channel?.available ?? entry.desktop?.usable() ?? (viaOrca && OrcaConsent.allowed) {
            return ["status":"ready","target":entry.info,"replayed":true]
        }
        if viaOrca {
            let hosts = try await WorkBridge.environments()
            guard hosts.contains(where: { $0.id == host }) else {return blocked("unknown_environment")}
            let trees = try await WorkBridge.trees(host)
            guard let selected = trees.first(where:{ $0.id == tree }) else {
                return ["status":"choose_workspace","host":host,"hosts":hosts.map{["id":$0.id,"name":$0.name]},
                        "trees":trees.map{["id":$0.id,"name":$0.title]}]
            }
            guard accepts(app), app.chatID == chat, OrcaConsent.allowed, !Task.isCancelled,
                  attemptedCreation.insert(key).inserted else { return blocked("creation_unconfirmed_check_desktop") }
            let linked = try await WorkBridge.newChat(selected,agent:provider,host:host)
            guard accepts(app),app.chatID == chat,!Task.isCancelled,OrcaConsent.allowed else {return blocked("inactive")}
            try await NativeDestinations.shared.bind(linked,name:linked.workspace + " · " + linked.title,to:JarvisNode(id:chat,remote:""))
            createdDesktop[key] = linked.route.id
            guard let target = NativeDestinations.shared.targets[linked.route.id] else { return blocked("binding_failed") }
            return ["status":"ready","target":target.info,"message_sent":false]
        }
        guard attemptedCreation.insert(key).inserted else { return blocked("creation_unconfirmed_check_desktop") }
        if provider == .codex || provider.usesACP {
            let binding=DesktopChannel(provider,folder:app.projectRoot)
            NativeDestinations.shared.bind(binding)
            createdDesktop[key]=binding.id
            return ["status":"ready","target":binding.entry.info,"message_sent":false,
                    "next":"Sending via work_send creates the native desktop conversation."]
        }
        guard AXIsProcessTrusted() else { return blocked("accessibility_required") }
        let route: DesktopRoute
        do { route = try await DesktopRoute.fresh(provider) }
        catch DesktopRoute.NewChatIssue.folder { return blocked("choose_working_folder_in_claude_code") }
        catch DesktopRoute.NewChatIssue.restoredDraft { return blocked(name + "_new_chat_restored_draft") }
        catch DesktopRoute.NewChatIssue.draft { return blocked(name + "_current_chat_unsent_draft") }
        catch DesktopRoute.NewChatIssue.busy { return blocked(name + "_busy_or_unsent_draft") }
        catch DesktopRoute.NewChatIssue.ambiguous { return blocked("select_one_" + name + "_window") }
        catch DesktopRoute.NewChatIssue.unavailable { return blocked("show_one_" + name + "_window_with_new_chat") }
        catch { return blocked("creation_unconfirmed_check_desktop") }
        guard accepts(app), app.chatID == chat, !Task.isCancelled, route.usable() else { return blocked("inactive") }
        NativeDestinations.shared.bind(route)
        createdDesktop[key] = route.id
        guard let bound = NativeDestinations.shared.targets[route.id] else { return blocked("binding_failed") }
        return ["status":"ready","target":bound.info,
                "message_sent":false,"next":"Only send the explicitly requested text via work_send with target_id and request_id."]
    }

    init(chat: UUID, question: UUID, app: JarvisStore, session: WorkSession) {
        self.chat = chat
        self.question = question
        defaultAgent = WorkAgent.dispatchDefault(session.defaults)
        home = app.home
        self.session = session
        session.memoryApp = app
        self.defaultDirectory = session.folder?.standardizedFileURL
        self.policy = session.policyRevision
    }

    var hasWork: Bool { !tickets.isEmpty }
    var policyValid: Bool { policy == session.policyRevision && !abandoned }
    func accepts(_ app: JarvisStore) -> Bool {
        let spokenCallback = app.voice.workCallbacks.owns(self)
        guard policyValid, app.home == home, app.isChatPending(chat) || spokenCallback, app.homeAccess == .full,
            app.account?.signedIn != false, !app.storageProblem,
            let thread = app.desk.chats.first(where: { $0.id == chat })
        else { return false }
        if spokenCallback {
            return app.effectiveHomeAccess == .full && thread.entries.contains { $0.user && $0.id == question }
        }
        return thread.entries.last(where: { $0.user && $0.guidance != true })?.id == question
    }

    func blocked(_ reason: String) -> Object { ["status": "blocked", "error": reason] }
    private func valid(_ text: String, limit: Int) -> Bool {
        !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !text.utf8.contains(0)
            && text.unicodeScalars.count <= limit
    }
    private func present(_ item: WorkLaunch, offset: Int) -> Object {
        var result = item.page(offset: offset)
        if item.status == .running {
            if let child = session.workers[item.id], child.remoteServerID != nil {
                result["liveness"] = child.remoteLiveness.rawValue
                if child.remoteLiveness == .unverifiable { result["status"] = "unverifiable" }
            }
            result["callback"] = "automatic_after_current_turn"
        } else {
            observed.insert(item.id)
        }
        return result
    }

    func invoke(_ tool: String, arguments: Object, app: JarvisStore, member: WorkSession? = nil) throws -> Object {
        guard accepts(app) else { return blocked("request_inactive") }
        try AssistantChannel.validate(tool, arguments)
        let visible = session.launches.filter {
            $0.matches(home, chat: chat) && (round == 1 || $0.parent == id)
        }
        if tool == "work_status" {
            let identifier = arguments["id"] as? String
            let item: WorkLaunch?
            if let identifier {
                guard let uuid = UUID(uuidString: identifier) else { return blocked("invalid_id") }
                item = visible.first(where: { $0.id == uuid })
            } else {
                item = visible.last
            }
            guard let item else { return ["status": "not_found"] }
            return present(item, offset: arguments["offset"] as? Int ?? 0)
        }
        let target = arguments["target_id"] as? String
        let binding = target.flatMap { NativeDestinations.shared.targets[$0] }
        if let member {
            var keys: Set<String> = ["target_id","task","request_id"]
            if member.remoteServerID != nil && arguments["memory_scope"] as? String == "off" { keys.insert("memory_scope") }
            guard target == member.node.actorID, round == 1 || member.remoteServerID != nil,
                  Set(arguments.keys).isSubset(of:keys) else { return blocked("invalid_team_target") }
        } else if target != nil {
            guard binding?.available == true, round == 1,
                Set(arguments.keys).isSubset(
                    of: binding?.paired == nil
                        ? ["task", "target_id", "request_id"]
                        : ["task", "target_id", "request_id", "memory_scope", "memory_sources", "attachment_ids"])
            else { return blocked("native_target_unavailable_or_outside_scope") }
        }
        guard tool == "work_send", let input = arguments["task"] as? String,
            let agent = member?.agent ?? binding?.provider ?? WorkAgent(rawValue: (arguments["agent"] as? String) ?? defaultAgent.rawValue)
        else { return blocked("invalid_arguments") }
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard valid(text, limit: 16000) else { return blocked("invalid_task") }
        let token = arguments["request_id"] as? String
        if let token, !valid(token, limit: 128) { return blocked("invalid_request_id") }
        let path = arguments["directory"] as? String
        let host = member?.remoteServerID ?? arguments["host"] as? String ?? "local"
        let server = host.hasPrefix("remote:") ? String(host.dropFirst(7)) : host
        var remote: RemoteServerProfile?
        let directory: URL
        var remotePath: String?
        if server != "local" {
            guard WorkAgent.remoteCases.contains(agent) else {return blocked("remote_provider_unavailable")}
            guard binding == nil, let profile = RemoteHostStore.shared.profile(server),
                  profile.sshEnabled, profile.allowWorkChat, profile.serverInstanceID != nil || profile.hostKeyFingerprint != nil,
                  profile.contact != .refused, member == nil || profile.allowCollaboration else { return blocked("remote_unavailable") }
            // Initial requests are clamped to off. Follow-ups cannot widen that grant.
            guard arguments["memory_sources"] == nil, member?.memoryGrant == nil,
                  member == nil || member?.memoryScope.mode == .off,
                  round == 1 || arguments["memory_scope"] == nil || arguments["memory_scope"] as? String == "off"
            else { return blocked("outside_memory_grant") }
            let chosen = member?.remoteDirectory ?? path ?? profile.defaultWorkDir
            guard RemoteServerProfile.validPath(chosen), arguments["attachment_ids"] == nil else { return blocked("invalid_remote_directory_or_files") }
            remote = profile; remotePath = chosen
            directory = WorkSession.remoteMarker(server,chosen)
        } else {
            if let path, !path.hasPrefix("/") || !valid(path, limit:4096) { return blocked("invalid_directory") }
            directory = member?.folder ?? (path.map { URL(fileURLWithPath:$0,isDirectory:true).standardizedFileURL }
                ?? defaultDirectory ?? app.projectRoot).resolvingSymlinksInPath()
            var folder: ObjCBool = false
            guard directory.isFileURL, FileManager.default.fileExists(atPath:directory.path,isDirectory:&folder),folder.boolValue
            else { return blocked("invalid_directory") }
        }
        let scope = remote != nil ? WorkMemoryScope(mode:.off) : member?.memoryScope
        guard
            let memory = scope ?? WorkMemoryScope(
                arguments: target == nil || binding?.paired != nil ? arguments : ["memory_scope": "off"],
                enabled: WorkMemoryGrant.enabled)
        else {
            return blocked("invalid_memory_scope")
        }
        let refs = arguments["attachment_ids"] as? [String] ?? []
        guard
            arguments["attachment_ids"] == nil
                || (binding?.paired != nil && !refs.isEmpty && refs.count <= 32 && Set(refs).count == refs.count
                    && refs.allSatisfy({ valid($0, limit: 128) }))
        else { return blocked("invalid_attachments") }
        let signature = WorkLaunch.digest(
            [agent.rawValue, directory.path, text, memory.signature, target ?? ""] + refs)
        if let token, let prior = visible.last(where: { $0.request == token && $0.question == question }) {
            guard prior.signature == signature else { return blocked("request_id_conflict") }
            var status = present(prior, offset: 0)
            status["replayed"] = true
            return status
        }
        if let prior = visible.last(where: { $0.parent == id && $0.signature == signature }) {
            var status = present(prior, offset: 0)
            status["replayed"] = true
            return status
        }
        if cancelled || denyContinuation { return blocked("workflow_stopped") }
        guard round <= Self.rounds else { return blocked("round_limit") }
        guard tickets.count < Self.parallel else { return blocked("parallel_limit") }
        var plannedAgents = Set<WorkAgent>()
        if round == 1 {
            let values = arguments["follow_up_agents"] as? [String] ?? []
            let planned = Set(values.compactMap(WorkAgent.init(rawValue:)))
            guard values.count <= WorkAgent.allCases.count, planned.count == values.count,
                arguments["follow_up_agents"] == nil || arguments["follow_up_agents"] is [String]
            else { return blocked("invalid_agent_plan") }
            plannedAgents = planned.union([agent])
        } else if member != nil && remote != nil {
            guard memory.mode == .off else { return blocked("outside_memory_grant") }
        } else {
            guard arguments["follow_up_agents"] == nil, initialScopes[directory]?.contains(agent) == true
            else { return blocked("outside_initial_plan") }
            guard memoryBounds[directory]?[agent]?.contains(where: { $0.contains(memory) }) == true
            else { return blocked("outside_memory_grant") }
        }
        var launch = WorkLaunch(
            id: UUID(), parent: id, chat: chat, profile: WorkLaunch.profileID(home), question: question, round: round,
            request: token, signature: signature, provider: agent.rawValue, directory: directory,
            level: (member?.access ?? session.dispatchAccess(agent)).rawValue, text: text, memoryScope: memory, targetID: target,
            attachmentIDs: refs, pairedTarget: binding?.paired != nil)
        launch.remoteServerID = remote?.id; launch.remoteDirectory = remotePath; launch.memberID = member?.node.actorID
        if member != nil { launch.targetID = nil }
        guard session.dispatch(launch, english: app.english, member:member, settled: { [weak self] id in self?.settled(id) }) else {
            return blocked("work_unavailable")
        }
        if round == 1 && target == nil {
            initialScopes[directory, default: []].formUnion(plannedAgents)
            for provider in plannedAgents {
                memoryBounds[directory, default: [:]][provider, default: []].append(memory)
            }
        }
        tickets.append(launch.id)
        return present(launch, offset: 0)
    }

    func document(_ args: Object, app: JarvisStore) async throws -> Object {
        guard accepts(app), let action = args["action"] as? String,
            ["list", "read", "update", "ack","create"].contains(action)
        else { return blocked("request_inactive") }
        let owner = JarvisNode(id: chat, remote: "")
        try await owner.register(provider: "jarvis", title: "Home · " + String(chat.uuidString.prefix(8)))
        var packet = args
        packet.removeValue(forKey: "action")
        let request = packet.removeValue(forKey: "request_id") as? String
        if action == "create", packet["team"] as? String == nil || packet["title"] as? String == nil { return blocked("team_and_title_required") }
        if ["create","update", "ack"].contains(action) && request == nil { return blocked("missing_request_id") }
        if action == "read" { packet["pageBytes"] = 12000 }
        guard accepts(app), !Task.isCancelled else { return blocked("request_inactive") }
        let result = try await owner.call("doc." + action, packet, request: request ?? UUID().uuidString,host:action == "create")
        guard accepts(app) else { return blocked("request_inactive") }
        return result
    }

    private func settled(_ ticket: UUID) {
        guard let item = session.launches.first(where: { $0.id == ticket }) else { return }
        if item.status == .cancelled { cancelled = true }
        if ["content_restricted", "authorization"].contains(item.failure ?? "") { denyContinuation = true }
        events.continuation.yield(ticket)
    }

    /// Wait for the exact tickets in this group. A terminal work_status response already
    /// delivered to this same Home turn counts as its callback.
    func collect() async throws -> String? {
        guard !tickets.isEmpty else { return nil }
        defer {
            tickets.removeAll()
            observed.removeAll()
            round += 1
        }
        var iterator = events.stream.makeAsyncIterator()
        var remaining = Set(tickets)
        while !remaining.isEmpty {
            guard let value = await iterator.next() else { throw CancellationError() }
            remaining.remove(value)
        }
        try Task.checkCancellation()
        guard policyValid else { throw CancellationError() }
        let terminal = tickets.compactMap { id in session.launches.first(where: { $0.id == id }) }
        guard terminal.count == tickets.count else { throw WorkIssue.noAnswer }
        let updates = terminal.filter { !observed.contains($0.id) }
        guard !updates.isEmpty else { return nil }
        // Each Home invocation is ephemeral. Keep all results for this request available,
        // including earlier rounds and parallel results already read via work_status.
        let previous = session.launches.filter { $0.parent == id && $0.round < round }
        let payload = (terminal + previous).map { item -> Object in
            var page = item.page(offset: 0)
            page["task_excerpt"] = String(item.text.unicodeScalars.prefix(800))
            page["earlier_round"] = item.round < round
            page["permitted_follow_up_agents"] = (initialScopes[item.directory] ?? []).map(\.rawValue).sorted()
            return page
        }
        let bytes = try JSONSerialization.data(
            withJSONObject: payload, options: [.sortedKeys, .withoutEscapingSlashes])
        return String(decoding: bytes, as: UTF8.self)
    }
    func abandon() {
        guard !abandoned else { return }
        abandoned = true
        events.continuation.finish()
        session.cancelChain(id)
    }
}
