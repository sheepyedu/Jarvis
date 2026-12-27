import SwiftUI

extension WorkJournal {
    // The primary task may contain the assembled Home prompt. It is neither
    // a child message nor part of the conversation's execution transcript.
    var homeActivity: WorkJournal? {
        guard !children.isEmpty else { return nil }
        var copy = WorkJournal(primary?.name ?? JarvisLanguage.text("奇异点", "Oddot"))
        copy.identify(root)
        copy.members[0].phase = primary?.phase ?? .unknown
        copy.members[0].started = primary?.started ?? copy.members[0].started
        copy.members[0].finished = primary?.finished
        copy.members[0].model = primary?.model ?? ""
        for step in activity?.steps ?? [] {
            let title = step.kind == .tool ? step.text : step.kind.rawValue
            copy.members[0].record(title, step.detail ?? step.text, step.state, id: step.id)
        }
        copy.tokens = tokens
        copy.members += children
        return copy
    }
}

extension JarvisStore {
    func collaborationEndpoint(_ id: UUID) -> WorkSession {
        let tabs = WorkTabs.shared
        let chat = desk.chats.first { $0.id == id }
        let team: WorkSession
        if let saved = tabs.homeTeams[id], saved.memoryApp === self {
            team = saved
        } else {
            team = WorkSession(defaults: chatInput.defaults)
            team.address = id
            team.homeThread = id
            team.surface = .chat
            team.peerGroup = chat?.peerGroup
            team.memoryApp = self
            tabs.homeTeams[id] = team
        }
        if !team.active && team.inbox.isEmpty {
            if team.folder == nil || chatID == id || chatInput.address == id {
                team.folder = chatID == id || chatInput.address == id ? chatInput.folder ?? projectRoot : projectRoot
            }
            team.bindConfiguration(chat?.boundConfiguration)
            if !team.configurationLocked { team.agent = chatInput.agent }
            if team.links.isEmpty, team.peerGroup != nil { team.rejoinLocalGroup() }
        }
        return team
    }

    func setHomeGroup(_ group: WorkPeerGroup?, chat id: UUID) {
        if let index = desk.chats.firstIndex(where: { $0.id == id }) {
            if desk.chats[index].peerGroup != group { desk.chats[index].peerGroup = group }
        } else if let group, chatID == nil && chatInput.address == id {
            desk.chats.insert(ChatLog(id: id, peerGroup: group), at: 0)
            chatID = id
        }
    }

    func recordPeer(_ mail: WorkNote, chat: UUID, response: String?, journal: WorkJournal?) {
        guard let i = desk.chats.firstIndex(where: { $0.id == chat }),
            !desk.chats[i].entries.contains(where: { $0.id == mail.id })
        else { return }
        let message = Entry(
            id: mail.id, user: false, text: mail.text, time: mail.date, scope: HomeAccess.full.rawValue,
            provider: mail.stamp.provider.rawValue, peer: mail.stamp)
        let answer = Entry(
            user: false, text: response ?? t("协作请求未完成。", "Collaboration request did not finish."),
            scope: HomeAccess.full.rawValue, provider: mail.provider.rawValue,
            activity: journal?.activity, team: journal?.homeActivity)
        desk.chats[i].entries.append(contentsOf: [message, answer])
    }
}

struct HomeTeamSheet: Identifiable {
    let id = UUID()
    let work: WorkSession
    let board: Bool
}

struct HomeTeamButtons: View {
    @EnvironmentObject private var app: JarvisStore
    @ObservedObject private var tabs = WorkTabs.shared
    let chat: UUID
    let show: (Bool) -> Void
    var body: some View {
        if let team = tabs.homeTeams[chat], team.memoryApp === app {
            HomeTeamStatus(work: team, show: show)
        } else {
            ToolGlyph("person.2", app.t("多智能体", "Multi-agent")) { show(false) }
            ToolGlyph("list.bullet.rectangle", app.t("公告板", "Board")) { show(true) }
        }
    }
}

private struct HomeTeamStatus: View {
    @EnvironmentObject private var app: JarvisStore
    @ObservedObject var work: WorkSession
    let show: (Bool) -> Void
    var body: some View {
        HStack(spacing: 6) {
            Button {
                show(false)
            } label: {
                HStack(spacing: 3) {
                    Image(systemName: "person.2")
                    if !work.links.isEmpty { Text("\(work.links.count)").monospacedDigit().font(.caption) }
                }.frame(minWidth: 26, minHeight: 28)
            }.buttonStyle(.plain).help(work.peerGroup == nil ? app.t("多智能体", "Multi-agent") : work.groupCaption)
            ToolGlyph("list.bullet.rectangle", app.t("公告板", "Board")) { show(true) }
                .overlay(alignment: .topTrailing) {
                    if work.documentUnread > 0 || work.boardSyncIssue {
                        Circle().fill(work.boardSyncIssue ? Aizuri.warning : Aizuri.lake).frame(width: 7, height: 7)
                    }
                }
        }
        .task(id: work.sharing) {
            while work.sharing && !Task.isCancelled {
                _ = await work.unreadSummary()
                try? await Task.sleep(for: .seconds(work.collaborationHost.isEmpty ? 12 : 45))
            }
        }
    }
}

struct HomeIncomingMessages: View {
    @EnvironmentObject private var app: JarvisStore
    @ObservedObject private var tabs = WorkTabs.shared
    let chat: UUID?
    var body: some View {
        if let chat, let work = tabs.homeTeams[chat], work.memoryApp === app {
            HomePeerProgress(work: work)
        }
    }
}

private struct HomePeerProgress: View {
    @ObservedObject var work: WorkSession
    @EnvironmentObject private var app: JarvisStore
    var body: some View {
        if work.active, let message = work.peerTurn {
            WorkPeerMessage(stamp: message.stamp, text: message.text)
            if let journal = work.journals[message.id] {
                if let activity = journal.activity { ChatActivityView(value: activity, en: app.english) }
                if !journal.children.isEmpty { WorkRunGroup(journal: journal, en: app.english, driver: work.live) }
            }
            if work.liveText.isEmpty {
                ProgressView().controlSize(.small)
            } else {
                StreamText(text: work.liveText, compact: false, english: app.english).environment(\.chatMediaRoot,work.folder)
            }
        }
        WorkWaitingPeerRows(work: work)
    }
}

extension WorkChain {
    // Deterministic per-origin identities let a retry find a tab even when
    // the app lost the acknowledgement after the runtime committed an add.
    private func memberAddress(_ request: String, _ index: Int) -> UUID {
        let chars = Array(WorkLaunch.digest([WorkLaunch.profileID(home),chat.uuidString,request,String(index)]).prefix(32))
        let hex = [0..<8,8..<12,12..<16,16..<20,20..<32].map { String(chars[$0]) }.joined(separator:"-")
        return UUID(uuidString:hex)!
    }

    private func memberInfo(_ value:Object, app:JarvisStore) -> Object {
        var result = value
        var rows = value["members"] as? [Object] ?? []
        for i in rows.indices {
            let key = rows[i]["id"] as? String
            rows[i]["name"] = rows[i]["display_name"]
            if let target = rows[i]["target_id"] as? String {
                let bound = NativeDestinations.shared.targets[target]
                rows[i]["status"] = bound?.available == true ? "bound" : "unavailable"
                rows[i]["board_channel"] = "explicit_delivery_only"
            } else if let member = WorkTabs.shared.participants.first(where: { $0.memoryApp === app && $0.node.actorID == key }) {
                if member.remoteLiveness == .unverifiable { rows[i]["status"] = "unverifiable" }
                else if member.active { rows[i]["status"] = "running" }
                else if member.remoteServerID != nil && member.remoteProfile?.contact != .live {
                    rows[i]["status"] = member.remoteProfile?.contact.rawValue ?? "unavailable"
                } else { rows[i]["status"] = "ready" }
            } else { rows[i]["status"] = "closed" }
        }
        result["members"] = rows
        return result
    }

    func routeWork(_ name:String, arguments:Object, app:JarvisStore) async throws -> Object {
        guard name == "work_send", let target = arguments["target_id"] as? String, accepts(app),
              NativeDestinations.shared.targets[target] == nil else {
            return try invoke(name,arguments:arguments,app:app)
        }
        // Later rounds may address existing SSH members, never create or alter a team.
        let inventory = round == 1 ? try await team(["action":"list"], app:app)
            : try await JarvisNode(id:chat,remote:"").call("team.list")
        let groups = inventory["items"] as? [Object] ?? []
        guard accepts(app), !Task.isCancelled else { return blocked("inactive") }
        guard let group = groups.first(where:{ row in
            (row["members"] as? [Object] ?? []).contains(where:{ $0["id"] as? String == target })
        }), let data = (group["members"] as? [Object])?.first(where:{ $0["id"] as? String == target }),
              let key = group["id"] as? String else { return blocked("unknown_team_member") }
        if let native = data["target_id"] as? String {
            guard round == 1, let bound = NativeDestinations.shared.targets[native], bound.available,
                  bound.provider.rawValue == data["provider"] as? String else { return blocked("binding_expired") }
            var args = arguments; args["target_id"] = native
            return try invoke(name,arguments:args,app:app)
        }
        guard let member = WorkTabs.shared.all.first(where:{ $0.node.actorID == target && $0.memoryApp === app }),
              member.peerGroup?.runtimeID == key, member.agent.rawValue == data["provider"] as? String,
              member.executionHost == data["host"] as? String, member.memoryScope.mode.rawValue == data["memory_scope"] as? String,
              member.canCollaborate else { return blocked("team_member_closed_or_changed") }
        return try invoke(name,arguments:arguments,app:app,member:member)
    }

    func team(_ args:Object, app:JarvisStore) async throws -> Object {
        guard accepts(app), round == 1, let action = args["action"] as? String else { return blocked("inactive") }
        let owner = JarvisNode(id:chat,remote:"")
        try await owner.register(provider:"jarvis",title:"Home · " + String(chat.uuidString.prefix(8)),kind:"home")
        guard accepts(app), !Task.isCancelled else { return blocked("inactive") }
        if action == "list" {
            let items = try await owner.call("team.list")["items"] as? [Object] ?? []
            return ["items":items.map{ memberInfo($0,app:app) }]
        }
        guard let token = args["request_id"] as? String, !token.isEmpty, token.utf8.count <= 128 else {
            return blocked("missing_request_id")
        }
        let request = "home-team-" + WorkLaunch.digest([token])
        let plan = WorkLaunch.digest([String(decoding:try JSONSerialization.data(withJSONObject:args,options:.sortedKeys),as:UTF8.self)])
        let sections = args["sections"] as? [String] ?? []
        guard args["sections"] == nil || args["sections"] is [String], sections.count <= 64 else { return blocked("invalid_sections") }
        let teamID: String
        if action == "create" {
            guard let name = args["name"] as? String, !name.isEmpty, args["members"] == nil || args["members"] is [Object],
                  (args["members"] as? [Object] ?? []).count <= 24 else { return blocked("invalid_team") }
            let initial = try await owner.call("team.create",["name":name,"board_title":args["board_title"] ?? name,
                "sections":sections,"plan":plan,"members":[String]()],request:request,host:true)
            guard let key = initial["id"] as? String else { return blocked("creation_unconfirmed") }
            teamID = key
        } else if let key = args["team"] as? String { teamID = key }
        else { return blocked("team_required") }
        guard accepts(app), !Task.isCancelled else { return blocked("inactive") }
        let current = try await owner.call("team.show",["team":teamID])
        guard current["owner"] as? String == owner.actorID else { return blocked("owner_required") }
        let groupName = current["name"] as? String ?? ""
        let group = WorkPeerGroup(id:UUID(uuidString:String(teamID.dropFirst(5))) ?? UUID(),name:groupName,runtimeID:teamID,owner:chat)
        let tabs = WorkTabs.shared
        let endpoint = app.collaborationEndpoint(chat)
        if action == "create_board" {
            let title = args["title"] as? String ?? args["board_title"] as? String ?? groupName
            return try await document(["action":"create","team":teamID,"title":title,"sections":sections,"request_id":token],app:app)
        }
        if action == "rename" || action == "rename_member" || action == "remove_member" {
            var packet: Object = ["team":teamID]
            let op: String
            if action == "rename" { op = "team.rename"; packet["name"] = args["name"] }
            else {
                op = action == "rename_member" ? "team.member.rename" : "team.member.remove"
                packet["member"] = args["member"]
                if action == "rename_member" { packet["display_name"] = args["display_name"] }
            }
            let changes = try await owner.call(op,packet,request:request,host:true)
            if changes["replayed"] as? Bool != true {
                if action == "rename" {
                    var next = group; next.name = changes["name"] as? String ?? groupName
                    WorkHistory.shared.rename(next,in:app)
                } else if let member = tabs.participants.first(where:{ $0.node.actorID == args["member"] as? String &&
                    $0.memoryApp === app && $0.peerGroup?.runtimeID == teamID }) {
                    if action == "remove_member" { member.leaveGroup(runtimeUpdated:true) }
                    else { member.displayName = args["display_name"] as? String ?? "" }
                }
            }
            return memberInfo(changes,app:app)
        }
        guard action == "create" || action == "add_member" else { return blocked("unsupported") }
        if endpoint.peerGroup == nil && endpoint.links.isEmpty { endpoint.peerGroup = group }
        var attached = tabs.participants.filter { $0.peerGroup?.runtimeID == teamID && $0.memoryApp === app }
        var failures = [Object]()
        let requested = action == "create" ? args["members"] as? [Object] ?? [] : [args]
        for (index,spec) in requested.enumerated() {
            guard accepts(app), !Task.isCancelled else { return blocked("inactive") }
            let id = memberAddress(token,index)
            let node = JarvisNode(id:id,remote:"")
            let addKey = action == "create" ? request + "-\(index)" : request
            do {
                let existing = try await owner.call("request.show",["id":addKey],host:true)
                if existing["known"] as? Bool == true {
                    guard let receipt = existing["receipt"] as? Object, receipt["id"] as? String == teamID,
                          (receipt["members"] as? [Object] ?? []).contains(where:{ $0["id"] as? String == node.actorID }),
                          action == "create" || receipt["request_plan"] as? String == plan else { return blocked("request_id_conflict") }
                    continue
                }
                var fields: Object
                var child: WorkSession?
                if let target = spec["target_id"] as? String {
                    guard let native = NativeDestinations.shared.targets[target], native.available, native.paired == nil,
                          native.desktop?.usable() ?? true else { throw JarvisNode.Failure.service("binding_required") }
                    let label = spec["display_name"] as? String ?? native.name
                    let host = native.orca.map { "orca:" + $0.environment } ?? "local"
                    let kind = native.orca == nil ? "desktop" : "orca"
                    try await node.register(provider:native.provider.rawValue,title:label,host:host,kind:kind,memory:"off")
                    fields = ["member":node.actorID,"display_name":label,"kind":kind,"host":host,
                              "provider":native.provider.rawValue,"target_id":target,"memory_scope":"off"]
                } else {
                    guard tabs.other.count < 24, let provider = WorkAgent(rawValue:spec["agent"] as? String ?? spec["provider"] as? String ?? defaultAgent.rawValue),
                          !["orca","desktop","home"].contains(spec["kind"] as? String ?? "") else { throw JarvisNode.Failure.service("invalid_member_or_capacity") }
                    let item = WorkSession(defaults:app.chatInput.defaults)
                    item.memoryApp = app; item.agent = provider
                    let host = spec["server_id"] as? String ?? spec["host"] as? String ?? "local"
                    if host != "local" {
                        let server = host.hasPrefix("remote:") ? String(host.dropFirst(7)) : host
                        guard let profile = RemoteHostStore.shared.profile(server), profile.allowWorkChat, profile.allowCollaboration,
                              profile.sshEnabled, profile.contact != .refused else { throw JarvisNode.Failure.service("remote_unavailable") }
                        let ready = profile.serverInstanceID == nil ? try await RemoteRuntimeClient.shared.ensureReady(profile) : profile
                        guard accepts(app), !Task.isCancelled, tabs.other.count < 24,
                              item.selectHost(ready,directory:spec["directory"] as? String) === item else { throw JarvisNode.Failure.service("remote_unavailable") }
                    } else {
                        guard spec["kind"] as? String != "remote_ssh" else { throw JarvisNode.Failure.service("server_required") }
                        let path = spec["directory"] as? String ?? app.projectRoot.path
                        var directory: ObjCBool = false
                        guard path.hasPrefix("/"), FileManager.default.fileExists(atPath:path,isDirectory:&directory),directory.boolValue,
                              ["work","off"].contains(spec["memory_scope"] as? String ?? "work") else { throw JarvisNode.Failure.service("invalid_local_scope_or_path") }
                        item.folder = URL(fileURLWithPath:path,isDirectory:true)
                        if spec["memory_scope"] as? String == "off" { item.changeMemory(.init(mode:.off)) }
                    }
                    item.address = id; item.displayName = spec["display_name"] as? String ?? provider.title
                    try await item.startSharing("")
                    fields = item.teamFields; child = item
                }
                guard accepts(app), !Task.isCancelled else { return blocked("inactive") }
                fields["team"] = teamID; fields["request_plan"] = plan
                let added = try await owner.call("team.member.add",fields,request:addKey,host:true)
                if let child, added["replayed"] as? Bool != true {
                    child.peerGroup = group
                    tabs.other.append(child)
                    for peer in attached where peer.peerGroup?.runtimeID == teamID {
                        peer.links[child.route] = child.teamName
                        child.links[peer.route] = peer.teamName
                    }
                    attached.append(child); WorkHistory.shared.remember(child)
                }
            } catch { failures.append(["index":index,"reason":error.localizedDescription]) }
        }
        if endpoint.peerGroup?.runtimeID == teamID && !endpoint.sharing { try await endpoint.startSharing("") }
        var result = memberInfo(try await owner.call("team.show",["team":teamID]),app:app)
        result["status"] = failures.isEmpty ? "ready" : "partial"
        result["failures"] = failures
        return result
    }
}
