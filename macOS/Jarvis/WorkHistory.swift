import SwiftUI

struct RailScroll: Equatable {
    var offset: CGFloat = 0
    var fraction: CGFloat = 1
    init() {}
    init(_ value:ScrollGeometry) {
        let viewport=value.containerSize.height
        let size=max(1,value.contentSize.height)
        fraction=min(1,viewport/size)
        offset=min(1,max(0,(value.contentOffset.y+value.contentInsets.top)/max(1,size-viewport)))
    }
}
struct RailIndicator: View {
    let progress:RailScroll
    @State private var visible=false
    var body:some View {
        GeometryReader { view in
            let size=max(22,view.size.height*progress.fraction)
            Capsule().fill(.secondary.opacity(0.52)).frame(width:3,height:size)
                .offset(y:progress.offset*(view.size.height-size))
        }.frame(width:4).allowsHitTesting(false)
         .opacity(visible && progress.fraction<1 ? 1:0)
         .task(id:progress) {
            visible=true
            try? await Task.sleep(for:.milliseconds(850))
            if !Task.isCancelled { withAnimation(.easeOut(duration:0.2)){visible=false} }
         }
    }
}

extension WorkSession {
    var busyClosing:Bool {
        active || sending || pendingTransfers>0 || !followUps.isEmpty || !inbox.isEmpty || desktop.locked
    }
}

struct DesktopBookmark:Codable,Equatable {
    var owner:UUID
    var route:String
    var stable:String?
    var orcaHost:String?
    var windowMode:Bool
    var receipt:ReplyDestination { .desktop(owner,route) }
    @MainActor func matches(_ target:WorkDesktopSession.Target)->Bool {
        if let stable {return (target.channel?.record ?? target.indexed)?.managedID==stable}
        return target.id==route
    }
}

struct WorkRecent:Identifiable,Codable,Equatable {
    var id:UUID
    var title:String
    var agent:WorkAgent
    var folder:URL?
    var cli:Bool
    var time:Date
    var archived:Bool?
    var desktop:DesktopBookmark?
    var peerGroup: WorkPeerGroup?
    var groupIndexed: Bool?
    var customTitle:String?
    var fromJarvis:Bool?
    var displayTitle:String { customTitle ?? title }
}

/// A work address is stable across moving a tab, closing it, or restarting.
/// Only committed conversation state is restored. No processes or grants are launched.
@MainActor final class WorkHistory:ObservableObject {
    static let shared=WorkHistory()
    private(set) var rowsRevision: UInt64 = 0
    @Published private(set) var rows:[WorkRecent]=[] {
        didSet { rowsRevision &+= 1 }
    }
    private var directory:URL?
    private var pending=[UUID:Task<Void,Never>]()
    private let writer=DispatchQueue(label:"local.jarvis.work-history",qos:.utility)
    private func location(_ home:URL)->URL { home.appendingPathComponent("work-history-v1",isDirectory:true) }
    // Earlier releases stored the group in the transcript but not its index.
    // Decode only the header, without reviving a session, grant or process.
    private struct SavedGroup: Decodable {
        struct Header: Decodable {
            let address: UUID?
            let peerGroup: WorkPeerGroup?
        }
        let current: Header
    }
    private func recoverGroupIndex(_ dir: URL) {
        let ids = rows.filter { $0.desktop == nil && $0.groupIndexed != true }.map(\.id)
        guard !ids.isEmpty else { return }
        writer.async { [weak self] in
            let headers = ids.compactMap { id -> SavedGroup.Header? in
                let url = dir.appendingPathComponent(id.uuidString + ".json")
                guard let bytes = try? Data(contentsOf:url,options:.mappedIfSafe),
                      let saved = try? JSONDecoder().decode(SavedGroup.self,from:bytes),
                      saved.current.address == id else { return nil }
                return saved.current
            }
            Task { @MainActor [weak self] in
                guard let self, self.directory == dir else { return }
                var index = self.rows
                var changed = false
                for header in headers {
                    guard let i = index.firstIndex(where: { $0.id == header.address }),
                          index[i].groupIndexed != true else { continue }
                    index[i].peerGroup = index[i].peerGroup ?? header.peerGroup
                    index[i].groupIndexed = true
                    changed = true
                }
                if changed { self.rows = index; self.saveIndex() }
            }
        }
    }
    func load(_ home:URL) {
        let dir=location(home)
        guard directory != dir else{return}
        directory=dir
        rows=(try? JSONDecoder().decode([WorkRecent].self,from:Data(contentsOf:dir.appendingPathComponent("index.json")))) ?? []
        recoverGroupIndex(dir)
    }
    func changed(_ work:WorkSession) {
        guard !work.homeEditor,work.homeThread == nil,work.memoryApp != nil else{return}
        let id=work.tab
        pending[id]?.cancel()
        pending[id]=Task { [weak work] in
            await Task.yield()
            guard !Task.isCancelled,let work else{return}
            self.pending[id]=nil
            self.remember(work)
        }
    }
    private func saveIndex() {
        guard let directory else{return}
        let index=rows
        writer.async {
            do {
                try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
                try JSONEncoder().encode(index).write(to:directory.appendingPathComponent("index.json"),options:.atomic)
            } catch {NSLog("Jarvis: work history index write failed")}
        }
    }
    func renameSession(_ id:UUID,to name:String,in app:JarvisStore) {
        guard directory==location(app.home),let index=rows.firstIndex(where:{$0.id==id}) else{return}
        rows[index].customTitle=name.isEmpty ? nil:name
        saveIndex()
    }
    func rename(_ group: WorkPeerGroup, in app: JarvisStore) {
        // Save the label even for dormant members. Renaming never grants access.
        for i in rows.indices where rows[i].peerGroup?.id == group.id { rows[i].peerGroup = group }
        saveIndex()
        var next = app.desk
        var changed = false
        for i in next.chats.indices where next.chats[i].peerGroup?.id == group.id {
            next.chats[i].peerGroup = group
            changed = true
        }
        if changed { app.desk = next }
        for member in WorkTabs.shared.participants where member.memoryApp === app && member.peerGroup?.id == group.id {
            member.peerGroup = group
        }
    }
    func isArchived(_ id: UUID) -> Bool { rows.first { $0.id == id }?.archived == true }

    // Do not hide a live worker while it owns pending input, a schedule or a link.
    @discardableResult func archive(_ id: UUID, _ value: Bool, in app: JarvisStore? = nil) -> Bool {
        guard let index = rows.firstIndex(where: { $0.id == id }) else { return false }
        if value {
            let mark = rows[index].desktop
            let live = WorkTabs.shared.all.first { $0.address == (mark?.owner ?? id) }
            if let live, live.unsettled || live.handling != nil || live.peerTurn != nil
                || live.remoteOperation != nil || live.acceptingDelivery || !live.links.isEmpty { return false }
            if let owner = app ?? live?.memoryApp,
               owner.planner.jobs.contains(where: { $0.work?.session == id && ($0.enabled || $0.running) }) {
                return false
            }
        }
        rows[index].archived = value
        saveIndex()
        return true
    }
    // The launch list is bounded and belongs to Home. Work history survives independently.
    // An existing transcript may already contain user follow-ups, so never replace it from a receipt.
    func importDispatches(_ launches: [WorkLaunch], in app: JarvisStore) {
        guard directory == location(app.home) else { return }
        for item in launches where item.matches(app.home, chat: item.chat) &&
            item.status != .running && !rows.contains(where: { $0.id == item.id }) {
            guard app.desk.chats.contains(where: { $0.id == item.chat && $0.entries.contains(where: { $0.id == item.question }) }) else { continue }
            let work = WorkSession(defaults: .standard)
            work.restoreReceipt(item, app: app)
            remember(work, dispatch: item)
        }
    }

    func remember(_ work:WorkSession, dispatch: WorkLaunch? = nil) {
        guard let app=work.memoryApp,!work.homeEditor,work.homeThread == nil,
              !work.lines.isEmpty || work.peerGroup != nil || app.planner.jobs.contains(where:{$0.work?.session==work.address}) || rows.contains(where: { $0.id == work.address }),
              (WorkTabs.shared.all.contains(where:{$0===work}) ||
                (dispatch?.id == work.address && dispatch?.profile == WorkLaunch.profileID(app.home))),
              let directory,directory==location(app.home) else{return}
        let id=work.address
        let old=rows.first{$0.id==id}
        let time=work.lines.last?.sentAt ?? old?.time ?? Date()
        let sent = work.lines.first?.origin?.id == id
        let custom = old == nil && sent ? app.desk.dispatchTitles?[id] : old?.customTitle
        let meta=WorkRecent(id:id,title:String(work.tabTitle.prefix(80)),agent:work.agent,folder:work.folder,
                            cli:work.cli,time:time,archived:old?.archived,peerGroup:work.peerGroup,groupIndexed:true,
                            customTitle:custom,fromJarvis:sent ? true : nil)
        guard let data=try? work.updateSnapshot(includeTabs:false) else{return}
        writer.async {
            do {
                try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
                try JSONEncoder().encode(data).write(to:directory.appendingPathComponent(id.uuidString+".json"),options:.atomic)
            } catch {NSLog("Jarvis: work history write failed")}
        }
        if old != meta {
            rows.removeAll{$0.id==id}
            rows.insert(meta,at:0)
            saveIndex()
        }
    }
    func rememberDesktop(_ session:WorkDesktopSession, target:WorkDesktopSession.Target,text:String,time:Date) {
        guard let owner=WorkTabs.shared.all.first(where:{$0.desktop===session}),
              let app=owner.memoryApp, directory==location(app.home) else{return}
        let stable=(target.channel?.record ?? target.indexed)?.managedID
        let route=DesktopBookmark(owner:owner.address,route:target.id,stable:stable,
            orcaHost:target.orca?.environment,windowMode:target.desktop != nil)
        let old=rows.first { entry in
            guard let saved=entry.desktop else{return false}
            return (saved.owner==route.owner && saved.route==route.route) ||
                (stable != nil && saved.stable==stable) || (target.orca != nil && saved.route==target.id)
        }
        let title=old?.title ?? DesktopCatalog.name(text,fallback:target.name)
        let meta=WorkRecent(id:old?.id ?? UUID(),title:String(title.prefix(80)),
             agent:target.provider,cli:false,time:time,archived:old?.archived,desktop:route,customTitle:old?.customTitle)
        rows.removeAll{$0.id==meta.id}
        rows.insert(meta,at:0)
        saveIndex()
    }
    func flush() {writer.sync{}}
}

enum RecentConversation:Identifiable {
    case home(ChatLog), work(WorkRecent)
    var id:UUID {switch self {case .home(let c): c.id;case .work(let c):c.id}}
    var at:Date {switch self {case .home(let c): c.archivedAt ?? c.lastActive; case .work(let c):c.time}}
    var group: WorkPeerGroup? {
        switch self {case .home(let c): c.peerGroup; case .work(let w): w.peerGroup}
    }
    struct Branch: Identifiable {
        let group: WorkPeerGroup?
        var items: [RecentConversation]
        var id: UUID { group?.id ?? items[0].id }
    }
    // Only explicit peer membership creates branches. Child threads remain
    // inside the originating message and never become independent sessions.
    static func branches(_ entries:[Self]) -> [Branch] {
        var result:[Branch] = []
        var positions:[UUID:Int] = [:]
        for item in entries {
            if let group = item.group, let position = positions[group.id] {
                result[position].items.append(item)
            } else {
                if let group = item.group { positions[group.id] = result.count }
                result.append(Branch(group:item.group,items:[item]))
            }
        }
        return result
    }
    var pin:Date? {if case .home(let c)=self{return c.pinnedAt};return nil}
    static func merged(_ chats:[ChatLog],_ sessions:[WorkRecent],archived:Bool)->[Self] {
        let combined=chats.map(Self.home)+sessions.filter{($0.archived ?? false)==archived}.map(Self.work)
        // Sort compact precomputed keys. A ChatLog retains attachments,
        // transcript and configuration; don't copy it per comparison.
        struct SortKey {
            let index: Int
            let date: Date
            let pin: Date?
            let id: UUID
        }
        var keys = combined.enumerated().map { index, row in
            SortKey(index: index, date: row.at, pin: archived ? nil : row.pin, id: row.id)
        }
        keys.sort { left, right in
            if left.pin != right.pin { return (left.pin ?? .distantPast) > (right.pin ?? .distantPast) }
            if left.date != right.date { return left.date > right.date }
            return left.id.uuidString < right.id.uuidString
        }
        return keys.map { combined[$0.index] }
    }
}
