import SwiftUI
import UserNotifications

/// Persist only the opaque route and completed turn, never the reply or title.
struct ReplyDestination: Codable, Hashable {
    enum Kind: String, Codable { case home, work, cli, desktop }
    var kind: Kind
    var id: UUID
    var target: String?
    static func home(_ id: UUID) -> Self { Self(kind: .home, id: id) }
    static func desktop(_ id: UUID, _ route: String) -> Self {
        Self(kind: .desktop, id: id, target: DreamCompletion.digest(Data(route.utf8)))
    }
    @MainActor func reveal(in app: JarvisStore) -> Bool {
        guard !app.firstRunning else { return false }
        if kind == .home {
            guard app.desk.chats.contains(where: { $0.id == id }) else { return false }
            if app.chatID != id || app.mode != .chat || app.section != .jarvis {
                if app.chatID == nil { app.parkLandingDraft() }
                app.openChat(id)
            }
        } else {
            WorkHistory.shared.load(app.home)
            let tabs = WorkTabs.shared
            if kind == .desktop, let row=WorkHistory.shared.rows.first(where:{$0.desktop?.receipt==self}) {
                return WorkHistory.shared.open(row.id,in:app) != nil
            }
            guard let work = tabs.all.first(where: { $0.address == id }) ?? (kind == .desktop ? nil : WorkHistory.shared.open(id,in:app)) else { return false }
            if kind == .desktop {
                let session = work.desktop
                guard let found = session.turns.keys.first(where: { Self.desktop(id, $0) == self }),
                    session.selected == found || session.targets.contains(where: { $0.id == found && $0.available })
                else { return false }
                session.selected = found
                work.surface = .desktop
            } else {
                work.surface = kind == .cli ? .cli : .chat
            }
            tabs.selected = work === WorkSession.shared ? nil : work.tab
            app.section = .work
        }
        app.showSearch = false
        app.showSettings = false
        app.reportArchive = false
        app.weeklyPopup = nil
        app.chatInput.panel = nil
        DispatchQueue.main.async {
            NotificationCenter.default.post(name:.revealJarvisReply,object:self)
        }
        return true
    }
}

@MainActor final class ReplyInbox: ObservableObject {
    static let shared = ReplyInbox()
    struct Receipt: Codable {
        let destination: ReplyDestination
        let turn: UUID
        var read = false
    }
    @Published private(set) var receipts = [Receipt]() {
        didSet {
            // One pass per receipt batch rather than a full scan per sidebar
            // row on every streamed delta. Preserve newest-first semantics.
            latestUnread.removeAll(keepingCapacity: true)
            unreadWork.removeAll(keepingCapacity: true)
            hasUnreadWorker = false
            for item in receipts where !item.read {
                let route = item.destination
                if latestUnread[route] == nil { latestUnread[route] = item.turn }
                if route.kind != .home {
                    hasUnreadWorker = true
                    if route.kind != .desktop { unreadWork.insert(route.id) }
                }
            }
        }
    }
    private var latestUnread = [ReplyDestination: UUID]()
    private var unreadWork = Set<UUID>()
    private var hasUnreadWorker = false
    private var file: URL?
    func restore(_ home: URL) {
        let url = home.appendingPathComponent("reply-receipts.json")
        guard file != url else { return }
        file = url
        receipts = (try? JSONDecoder().decode([Receipt].self, from: Data(contentsOf: url))) ?? []
    }
    private func save() {
        if let file { try? JSONEncoder().encode(receipts).write(to: file, options: .atomic) }
    }
    func complete(_ target: ReplyDestination, _ turn: UUID) -> Bool {
        guard !receipts.contains(where: { $0.turn == turn }) else { return false }
        var next = Array(receipts.prefix(2047))
        next.insert(.init(destination: target, turn: turn), at: 0)
        receipts = next
        save()
        return true
    }
    func seen(_ target: ReplyDestination, through turn: UUID) {
        guard latest(target) == turn else { return }
        var next = receipts
        for i in next.indices where next[i].destination == target && !next[i].read {
            next[i].read = true
        }
        receipts = next
        save()
    }
    func latest(_ target: ReplyDestination) -> UUID? { latestUnread[target] }
    func unread(home: UUID?, work: UUID?) -> Bool {
        if let home { return latestUnread[.home(home)] != nil }
        if let work { return unreadWork.contains(work) }
        return hasUnreadWorker
    }
}

struct ReplyDot: View {
    @ObservedObject private var inbox = ReplyInbox.shared
    @EnvironmentObject private var app: JarvisStore
    var home: UUID? = nil
    var work: UUID? = nil
    var body: some View {
        if inbox.unread(home: home, work: work) {
            Circle().fill(Aizuri.lake).frame(width: 8, height: 8)
                .accessibilityLabel(app.t("有未读回复", "Unread reply"))
        }
    }
}

/// Wait one layout pass after the final message, in case a streamed
/// paragraph has moved the bottom marker out of the viewport.
private struct ReplyVisibility: ViewModifier {
    let stillVisible: @MainActor () -> Bool
    let route: ReplyDestination?
    @ObservedObject private var inbox = ReplyInbox.shared
    @Environment(\.scenePhase) private var phase
    @Environment(\.controlActiveState) private var active
    @State private var visible = false
    func body(content: Content) -> some View {
        let turn = visible && phase == .active && active != .inactive ? route.flatMap(inbox.latest) : nil
        content.onScrollVisibilityChange(threshold: 0.5) { visible = $0 }
            .task(id: turn) {
                guard let turn, let route else { return }
                try? await Task.sleep(for: .milliseconds(180))
                guard !Task.isCancelled, visible, stillVisible(), NSApp?.isActive == true, NSApp?.keyWindow?.isMiniaturized == false
                else { return }
                inbox.seen(route, through: turn)
            }
    }
}
extension View {
    func replyTail(_ route: ReplyDestination?, stillVisible: @escaping @MainActor () -> Bool = { true }) -> some View {
        modifier(ReplyVisibility(stillVisible:stillVisible,route:route))
    }
}
