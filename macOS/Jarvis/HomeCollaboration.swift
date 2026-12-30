import SwiftUI

extension WorkJournal {
    // The primary task may contain the assembled Home prompt. It is neither
    // a child message nor part of the conversation's execution transcript.
    var homeActivity: WorkJournal? {
        guard !children.isEmpty else { return nil }
        var copy = WorkJournal(primary?.name ?? "Jarvis")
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
