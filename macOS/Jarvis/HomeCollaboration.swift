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
                        Circle().fill(work.boardSyncIssue ? Color.orange : Color.blue).frame(width: 7, height: 7)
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
