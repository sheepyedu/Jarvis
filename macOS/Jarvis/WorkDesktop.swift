import AppKit
import SwiftUI
import ApplicationServices
import UniformTypeIdentifiers

struct DesktopAwareDrop: ViewModifier {
    @ObservedObject var work: WorkSession
    @ViewBuilder func body(content: Content) -> some View {
        if work.surface == .desktop { content } else { content.chatDrop(work) }
    }
}

/// One controller per Work tab. External windows and receipts are intentionally
/// ephemeral. Only explicit user submissions leave the process.
@MainActor final class WorkDesktopSession: ObservableObject {
    typealias Target = NativeDestinations.Entry
    enum State { case idle, loading, choose, inaccessible, disconnected, unavailable, error }
    enum Outcome { case pending, received, unconfirmed, stopped }
    struct Turn: Identifiable {
        let id: UUID
        let text: String
        var reply: String?
        var partial = ""
        var guidance = [String]()
        var journal:WorkJournal?
        var failure:WorkIssue?
        var nativeQueue = false
        var started = Date()
        var ended:Date?
        var state: Outcome = .pending
    }
    @Published var agent: WorkAgent? = .codex
    @Published var host = WorkHost.local
    @Published var hosts = [WorkHost.local]
    @Published var revision = 0
    @Published var state: State = .idle
    @Published var targets = [Target]()
    @Published var selected = ""
    @Published var history = [String:[WorkLine]]()
    @Published private(set) var nativeFollowups = [UUID:[WorkLine]]()
    @Published var loadingHistory:String?
    @Published private(set) var pagingHistory:String?
    private var codexPages=[String:DesktopCodexHistory]()
    func hasOlder(_ route:String)->Bool {codexPages[route]?.next != nil}
    func installPage(_ page:DesktopCodexHistory.Page,route:String,cursor:String?) -> [WorkLine]? {
        var pages=codexPages[route] ?? DesktopCodexHistory()
        guard pages.apply(page,cursor:cursor) else{return nil}
        codexPages[route]=pages
        return pages.lines
    }
    private var restoreAfterPaging=[String:UUID]()
    func consumeScrollAnchor(_ route:String)->UUID? {restoreAfterPaging.removeValue(forKey:route)}
    func appendEarlier(_ lines:[WorkLine],route:String,visible:UUID?) {
        let old=history[route] ?? []
        let anchor=old.first(where:{$0.id==visible})?.id ?? old.first?.id ?? turns[route]?.first?.id
        reconcileHistory(lines,route:route)
        if let anchor, let current=history[route],current.count>old.count,
           old.isEmpty || current.contains(where:{$0.id==anchor}) {
            restoreAfterPaging[route]=anchor
        }
    }
    func loadEarlier(_ route:String,visible:@MainActor ()->UUID?) async {
        guard route==selected,let record=target?.channel?.record,record.provider == .codex,
              loadingHistory==nil,pagingHistory==nil,!locked,
              let cursor=codexPages[route]?.next else{return}
        let token=historicalRequest, lastLocal=turns[route]?.last?.id
        pagingHistory=route
        historyFailed=nil
        defer {if historicalRequest==token {pagingHistory=nil}}
        do {
            let page=try await DesktopCatalog.codexPage(record,cursor:cursor)
            guard !Task.isCancelled,token==historicalRequest,selected==route,
                  lastLocal==turns[route]?.last?.id, target?.channel?.record?.native==record.native,
                  let lines=installPage(page,route:route,cursor:cursor) else{return}
            appendEarlier(lines,route:route,visible:visible())
        } catch {
            if !Task.isCancelled && token==historicalRequest {historyFailed=route}
        }
    }
    @Published var historyFailed:String?
    @Published var loadingIssue=false
    @Published var windowMode=false
    @Published var models=[WorkModel]()
    @Published var filter=""
    var canToggleWindow:Bool {agent == .codex || agent == .antigravity}
    func toggleWindow() {
        guard !locked else{return}
        selected=""
        lostTarget=false
        loadingIssue=false
        windowMode.toggle()
        state = .loading
        targets=[]
        revision+=1
    }
    var filtered:[Target] {
        let phrase=filter.trimmingCharacters(in:.whitespacesAndNewlines)
        return phrase.isEmpty ? targets : targets.filter{($0.channel?.name ?? $0.name).localizedCaseInsensitiveContains(phrase)}
    }
    @Published var access:WorkAccess = .restricted
    @Published var options=WorkOptions.load(.codex,.standard)
    @Published var showingDSHChoice=false
    private static let dshModelKey="jarvis.desktop.dsh.model"
    private static func dshChoice() -> WorkOptions {
        guard let model=UserDefaults.standard.string(forKey:dshModelKey),model.contains("/"),WorkOptions.valid(model)
        else{return .standard(.dsh)}
        return WorkOptions(model:model,effort:"",tier:"")
    }
    func chooseModel(_ model:WorkModel) {
        guard !locked, models.contains(model) else{return}
        let id=agent == .dsh ? DSHRuntime.explicitID(model) : model.id
        if agent == .dsh {
            guard target?.channel?.record == nil,!id.isEmpty else{return}
            UserDefaults.standard.set(id,forKey:Self.dshModelKey)
            showingDSHChoice=false
        }
        options=WorkOptions(model:id,effort:model.normal,tier:"")
    }
    @Published var folder=ConnectorBridge.home.appendingPathComponent("Workspace",isDirectory:true)
    private var registry=[String:DesktopChannel]()
    private var inflightTarget:Target?
    private var historicalRequest=UUID()
    var workspacePath:URL {target?.channel?.folder ?? target?.indexed?.folder ?? folder}
    var nativeProtocol:Bool {agent == .dsh || (canToggleWindow && !windowMode)}
    var busyElsewhere:Bool {pending != nil && flight != selected}
    var recentRequest: DesktopBookmark?
    var recentTitle:String? {target.map { $0.channel?.name ?? $0.name }}
    func configure(_ provider:WorkAgent?) {
        guard !opening,agent != provider else{return}
        selected=""
        agent=provider
        windowMode=false
        filter=""
        lostTarget=false
        workspace=nil
        issue=false
        loadingIssue=false
        state = .loading
        targets=[]
        if let provider {
            options=provider == .dsh ? Self.dshChoice() : WorkOptions.load(provider,.standard)
            access = .restricted
        }
    }
    func select(_ id:String) {
        recentRequest=nil
        selected=id
        lostTarget=false
        issue=false
        if let channel=target?.channel {
            options=channel.options
            access=channel.access
        }
    }
    func returnToFlight() {
        guard let target=inflightTarget else{return}
        configure(target.orca==nil ? target.provider:nil)
        windowMode=target.desktop != nil && agent != .claude
        if let route=target.orca,host.id != route.environment {host=WorkHost(id:route.environment,name:route.environment)}
        select(target.id)
        revision+=1
    }
    func readHistory() async {
        let token=UUID()
        historicalRequest=token
        restoreAfterPaging.removeAll()
        pagingHistory=nil
        historyFailed=nil
        loadingHistory=nil
        guard let item=target, flight != item.id else{return}
        let lastLocal=turns[item.id]?.last?.id
        loadingHistory=item.id
        defer{if historicalRequest==token {loadingHistory=nil}}
        do {
            let lines:[WorkLine]
            if let record=item.channel?.record ?? item.indexed {
                if record.provider == .codex {
                    let page=try await DesktopCatalog.codexPage(record,cursor:nil)
                    guard !Task.isCancelled,token==historicalRequest,selected==item.id,
                          let joined=installPage(page,route:item.id,cursor:nil) else{return}
                    lines=joined
                } else {
                    lines=try await DesktopCatalog.history(record)
                }
            } else if let orca=item.orca, OrcaConsent.allowed {
                lines=try await WorkBridge.history(orca).map {
                    WorkLine(sentAt:nil,mine:$0.mine,text:DesktopCatalog.clean($0.text))
                }.filter{!$0.text.isEmpty}
            } else{return}
            guard !Task.isCancelled,token==historicalRequest,selected==item.id else{return}
            if lastLocal != turns[item.id]?.last?.id {
                // The first prompt may have been sent while the initial read was in progress.
                if history[item.id]==nil, let first=turns[item.id]?.first {
                    let boundary=lines.lastIndex { $0.mine && $0.text==DesktopCatalog.clean(first.text) }
                    history[item.id]=Array(lines.prefix(boundary ?? lines.count))
                }
                return
            }
            reconcileHistory(lines,route:item.id)
        } catch {
            if !Task.isCancelled && token==historicalRequest {historyFailed=item.id}
        }
    }
    /// Local turns own journals, live UI and retry state. Merge native-only
    /// messages around confirmed pairs without ever clearing old rows on a
    /// partial read. An unmatched snapshot may be stale or paged.
    func reconcileHistory(_ lines:[WorkLine],route:String) {
        guard let local=turns[route], !local.isEmpty else {
            if !lines.isEmpty || history[route] == nil { history[route]=lines }
            return
        }
        guard local.last?.state == .received, lines.count >= 2 else{return}
        var boundary=lines.count
        for i in local.indices.reversed() {
            let turn=local[i]
            guard turn.state == .received, let reply=turn.reply, boundary >= 2 else{return}
            let prompt=DesktopCatalog.clean(turn.text), answer=DesktopCatalog.clean(reply)
            guard let start=(0..<(boundary-1)).last(where:{ j in
                lines[j].mine && !lines[j+1].mine &&
                lines[j].text == prompt && lines[j+1].text == answer
            }) else{return}
            let extra=Array(lines[(start+2)..<boundary])
            if !extra.isEmpty {nativeFollowups[turn.id]=extra}
            boundary=start
            if i==0, boundary > (history[route]?.count ?? 0) {
                history[route]=Array(lines.prefix(boundary))
            }
        }
    }
    private func recoverable(_ entry:Target) -> Bool {
        entry.available && (entry.channel?.available ?? true)
    }
    @Published var turns: [String:[Turn]] = [:]
    @Published var drafts: [String:String] = [:]
    @Published private(set) var pending: UUID?
    struct Card: Identifiable {
        let id = UUID()
        let route: String
        let text: String
        let epoch: String
        var uncertain = false
    }
    @Published private(set) var cards = [Card]()
    @Published private(set) var guiding: UUID?
    @Published private(set) var accepted = false
    @Published private(set) var receipt: WorkDelivery?
    @Published var issue = false
    @Published var opening = false
    @Published var openingError: DesktopRoute.NewChatIssue?
    @Published var trees = [WorkOrcaTree]()
    @Published var showTrees = false
    @Published var workspace: WorkOrcaTree?
    @Published var orcaProvider:WorkAgent = .codex
    @Published var lostTarget = false
    var workspaceName:String? {
        if agent != nil {return workspacePath.lastPathComponent}
        if let target {return chats.first{$0.route==target.orca}?.workspace}
        return workspace?.title
    }
    var draftID:String {selected.isEmpty ? "new:"+(agent?.rawValue ?? "orca")+":"+host.id : selected}
    func composeNew() {
        recentRequest=nil
        guard !opening else{return}
        selected=""
        if agent == .dsh {options=Self.dshChoice()}
        lostTarget=false
        openingError=nil
        issue=false
    }
    /// The original native session and its drafts survive. Changing providers
    /// is a separate, explicit action and never forwards the failed request.
    func recoverDSH(_ turn:Turn, model:WorkModel) -> Bool {
        guard !locked, agent == .dsh, turn.state == .unconfirmed,
              let issue=turn.failure, ChatFailure(issue).canReselectDSH,
              turns[selected]?.contains(where:{$0.id==turn.id}) == true,
              models.contains(model), !DSHRuntime.explicitID(model).isEmpty,
              drafts["new:dsh:"+host.id]?.isEmpty != false else{return false}
        let location=workspacePath
        composeNew()
        folder=location
        chooseModel(model)
        draft=turn.text
        return true
    }
    func insertTextFile(_ url:URL) -> Bool {
        guard !opening, let bytes=try? LocalConnector.read(url,max:28_000),
              let text=String(data:bytes,encoding:.utf8),!text.isEmpty,!text.utf8.contains(0) else{return false}
        let next=draft+(draft.isEmpty ? "":"\n\n")+url.lastPathComponent+"\n"+text
        guard next.utf8.count<=30_000 else{return false}
        draft=next
        return draft == next
    }
    private var chats: [WorkOrcaChat] = []
    private var job: Task<Void,Never>?
    private var steering: Task<Void,Never>?
    private var flight: String?
    private var newRoute: DesktopRoute?
    private var unlisted = [String:(WorkOrcaChat,String)]()
    var locked: Bool { busy || opening || guiding != nil }
    var enqueued: [Card] { cards.filter { $0.route == selected } }
    var canGuide: Bool {
        guard guiding == nil, !opening else {return false}
        if let channel=target?.channel {
            return accepted && busy && flight==selected && channel.live?.canGuide==true
        }
        if target?.desktop != nil { return accepted && busy && flight == selected }
        guard let orca = target?.orca, OrcaConsent.allowed else { return false }
        if !busy { return enqueued.isEmpty }
        guard let receipt, receipt.route == orca, receipt.waiting else { return false }
        return !receipt.detail.lowercased().contains("queu")
    }
    func link(_ node: JarvisNode) async {
        guard let target, !locked else { return }
        issue = false
        let directory = NativeDestinations.shared
        if directory.targets[target.id] != nil { directory.forget(target.id); return }
        if let channel=target.channel,channel.record != nil {directory.bind(channel);return}
        if let route = target.desktop, route.usable() { directory.bind(route); return }
        if let chat = chats.first(where: { $0.route == target.orca }) {
            do { try await directory.bind(chat,name:target.name,to:node); return } catch {}
        }
        issue = true
    }
    func create(tree: WorkOrcaTree? = nil, provider: WorkAgent = .codex) async {
        guard !locked else { return }
        issue = false
        opening = true
        openingError = nil
        scan = UUID()
        let token = scan
        defer { opening = false }
        do {
            if let agent, nativeProtocol {
                if folder.path==ConnectorBridge.home.appendingPathComponent("Workspace").path {
                    try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
                }
                let route=DesktopChannel(agent,folder:folder)
                if agent == .dsh {route.options=options;route.access=access}
                registry[route.id]=route
                targets.insert(route.entry,at:0)
                selected=route.id
                state = .choose
            } else if let agent {
                guard AXIsProcessTrusted() else { state = .inaccessible; return }
                let route = try await DesktopRoute.fresh(agent)
                guard token == scan, visible else { return }
                newRoute = route
                targets.removeAll { $0.desktop?.pid == route.pid }
                targets.insert(Target(id:route.id,name:route.name,provider:agent,orca:nil,desktop:route),at:0)
                selected = route.id
                state = .choose
            } else if agent == nil && OrcaConsent.allowed {
                if let tree {
                    guard trees.contains(where: { $0.id == tree.id }) else { throw WorkIssue.authorization }
                    let chat = try await WorkBridge.newChat(tree,agent:provider,host:host.id)
                    guard scan == token, visible,OrcaConsent.allowed,agent == nil,chat.environment == host.id else { return }
                    let id = chat.route.id
                    unlisted[id] = (chat,NativeDestinations.epoch(id,orca:true))
                    chats.removeAll { $0.route.id == id }
                    chats.append(chat)
                    targets.removeAll { $0.id == id }
                    targets.insert(Target(id:id,name:tree.title + " · " + provider.title,provider:provider,orca:chat.route,desktop:nil),at:0)
                    selected = id
                    state = .choose
                } else {
                    trees = try await WorkBridge.trees(host.id)
                    if token == scan && visible { showTrees = true }
                }
            } else { throw WorkIssue.authorization }
        } catch let why as DesktopRoute.NewChatIssue { openingError = why }
          catch { issue = true }
    }
    private var scan = UUID()
    private var visible = false
    var busy: Bool { pending != nil }
    var unsettled: Bool { locked || !cards.isEmpty || drafts.values.contains { !$0.isEmpty } }
    var key: String { (agent?.rawValue ?? "orca") + "|" + host.id + "|" + String(revision) }
    var target: Target? {
        targets.first {
            guard $0.id == selected, $0.available else { return false }
            if let agent { return $0.orca == nil && $0.provider == agent }
            return $0.orca?.environment == host.id
        }
    }
    var otherDrafts: [String] { drafts.keys.filter { $0 != draftID && drafts[$0]?.isEmpty == false }.sorted() }
    var draft: String {
        get { drafts[draftID] ?? "" }
        set { if !opening && (selected.isEmpty || target != nil) { drafts[draftID] = newValue } }
    }
    var message: String { draft.trimmingCharacters(in: .whitespacesAndNewlines) }
    var composerDraft: TranscriptQuote.Draft {
        get { TranscriptQuote.Draft(draft) }
        set { draft = newValue.message }
    }
    var canSend: Bool {
        let fresh = selected.isEmpty && !lostTarget && !locked && state != .loading &&
            (agent != nil || OrcaConsent.allowed)
        return !opening && !busyElsewhere && cards.count < 24 && (fresh || (target.map(recoverable)==true && state == .choose)) && !message.isEmpty
            && message.utf8.count <= 30000 && !message.utf8.contains(0)
    }
    func revealAndScan() async {
        // Explicit user action only. Activation never opens an application
        // or creates a window. A desktop on another Space may be hidden to AX.
        guard let agent, !locked, AXIsProcessTrusted() else { return }
        let instances = NSRunningApplication.runningApplications(withBundleIdentifier:agent.applicationIdentifier)
        guard instances.count == 1, let client = instances.first else { issue = true; return }
        let prior = scan
        opening = true
        client.activate(options:[])
        try? await Task.sleep(for:.milliseconds(500))
        opening = false
        guard !Task.isCancelled, visible, prior == scan, client.isActive else { return }
        await reload()
        if client.isActive && visible { NSRunningApplication.current.activate(options:[]) }
    }
    func listedChannels(_ list:[DesktopRecord],agent:WorkAgent) -> [Target] {
        var available=[Target]()
        let previous=registry.values.filter{$0.provider == agent}
        var known=[String:DesktopChannel]()
        for entry in previous {if let id=entry.record?.native {known[id]=entry}}
        for row in list where row.provider==agent {
            let channel=known[row.native] ?? DesktopChannel(agent,folder:row.folder,record:row)
            channel.refresh(row)
            registry[channel.id]=channel
            available.append(channel.entry)
        }
        let shown=Set(available.map(\.id))
        // An old turn alone is no authority to resurrect an archived
        // or different-account conversation omitted by the live list.
        for extra in previous where !shown.contains(extra.id) && extra.live != nil {
            available.append(extra.entry)
        }
        available.sort {($0.channel?.updated ?? .distantPast)>($1.channel?.updated ?? .distantPast)}
        return available
    }
    func reload() async {
        visible = true
        guard !opening else { return }
        issue = false
        loadingIssue=false
        openingError = nil
        let token = UUID()
        scan = token
        let previous = selected
        let identity = key
        targets = []
        state = .loading
        var available = [Target]()
        if let agent,nativeProtocol {
            do {
                let list=try await DesktopCatalog.list(agent)
                guard !Task.isCancelled,scan==token,key==identity else{return}
                available=listedChannels(list,agent:agent)
            } catch {
                guard !Task.isCancelled,scan==token,key==identity else{return}
                loadingIssue=true
                available=listedChannels([],agent:agent)
            }
        } else if let agent {
            let list=agent == .claude ? (try? await DesktopCatalog.list(agent)) ?? [] : []
            guard scan==token,identity==key,!Task.isCancelled else{return}
            var routes = AXIsProcessTrusted() ? await DesktopRoute.inspect(agent) : []
            let fresh = ([newRoute].compactMap { $0 } + NativeDestinations.shared.enabled.compactMap(\.desktop))
                .filter { $0.provider == agent && $0.firstTurn != nil && $0.usable() }
            for current in fresh {
                routes.removeAll { CFEqual($0.window,current.window) }
                routes.insert(current,at:0)
            }
            if routes.isEmpty, let linked = newRoute, linked.provider == agent, linked.usable() { routes = [linked] }
            available = routes.map { Target(id: $0.id, name: $0.name.isEmpty ? agent.title : $0.name,
                                          provider: agent, orca: nil, desktop: $0) }
            for row in list {
                if let i=available.firstIndex(where:{$0.desktop?.path.contains(row.native)==true}) {
                    available[i].indexed=row
                } else {
                    available.append(Target(id:row.managedID,name:row.title,provider:agent,orca:nil,desktop:nil,indexed:row))
                }
            }
            if !AXIsProcessTrusted() && available.isEmpty {state = .inaccessible;return}
        } else {
            guard OrcaConsent.allowed else { state = .disconnected; return }
            let options = (try? await WorkBridge.environments()) ?? [.local]
            guard !Task.isCancelled, scan == token, key == identity else { return }
            guard OrcaConsent.allowed else { state = .disconnected; return }
            hosts = options
            if !options.contains(where: { $0.id == host.id }) { host = .local; return }
            do {
                var chats = try await WorkBridge.chats(host.id)
                guard token == scan, key == identity, !Task.isCancelled else { return }
                unlisted = unlisted.filter { key,value in
                    value.1 == NativeDestinations.epoch(key,orca:true) && !chats.contains(where:{$0.route.id == key})
                }
                chats += unlisted.values.compactMap { $0.0.environment == host.id ? $0.0 : nil }
                self.chats = chats
                available = chats.filter { $0.kind == "chat" }.map { chat in
                    let name = [chat.workspace, chat.title].filter { !$0.isEmpty }.joined(separator:" · ")
                    return Target(id: chat.route.id, name: name, provider: chat.agent, orca: chat.route, desktop:nil)
                }
            } catch {
                if !Task.isCancelled && scan == token && key == identity { state = OrcaConsent.allowed ? .error : .disconnected }
                return
            }
        }
        guard !Task.isCancelled, scan == token, key == identity else { return }
        if agent == nil && !OrcaConsent.allowed { state = .disconnected; return }
        let counts = Dictionary(grouping: available, by: \.id)
        targets = available.filter { counts[$0.id]?.count == 1 }
        if let inProgress=inflightTarget,previous==inProgress.id,!targets.contains(where:{$0.id==previous}) {
            targets.insert(inProgress,at:0)
        }
        if let mark=recentRequest {
            recentRequest=nil
            if let requested=targets.first(where:mark.matches) {select(requested.id)}
            else { selected="";lostTarget=true }
        } else if !previous.isEmpty && !targets.contains(where:{$0.id==previous}) {
            selected=""
            lostTarget=true
        }
        state = targets.isEmpty ? .unavailable : .choose
    }

    func send(now: Bool = false) {
        guard canSend else{return}
        if agent == .dsh, target?.channel?.record == nil, !locked, options.model.isEmpty,
           DSHRuntime.needsSelection(models) {
            showingDSHChoice=true
            return
        }
        if selected.isEmpty {
            guard !now,!locked else{return}
            let original=draftID, text=message, identity=key
            let tree=workspace, provider=orcaProvider
            Task { @MainActor in
                guard self.key==identity, self.draftID==original, self.message==text, !self.locked,
                      self.visible, self.workspace?.id==tree?.id, self.orcaProvider==provider else{return}
                await self.create(tree:tree,provider:provider)
                guard self.visible, self.key==identity, self.state == .choose, let target=self.target,
                      self.drafts[original]?.trimmingCharacters(in:.whitespacesAndNewlines)==text,
                      self.drafts[target.id]?.isEmpty != false, !self.locked else{return}
                self.drafts.removeValue(forKey:original)
                self.start(target,Card(route:target.id,text:text,
                    epoch:NativeDestinations.epoch(target.id,orca:target.orca != nil)),now:false)
            }
            return
        }
        guard let target, !now || canGuide else { return }
        let card = Card(route:target.id,text:message,epoch:NativeDestinations.epoch(target.id,orca:target.orca != nil))
        draft = ""
        if locked || !enqueued.isEmpty {
            cards.append(card)
            if now { steer(card) }
        } else { start(target,card,now:now) }
    }
    func remove(_ card: Card, edit: Bool = false) {
        guard guiding != card.id, selected == card.route, !edit || draft.isEmpty else { return }
        if edit { draft = card.text }
        cards.removeAll { $0.id == card.id }
    }
    func drain() {
        guard !locked, visible, let target, let card = enqueued.first else { return }
        guard !card.uncertain, card.epoch == NativeDestinations.epoch(target.id,orca:target.orca != nil),
              target.desktop?.usable() ?? true else { issue = true; return }
        remove(card)
        start(target,card,now:false)
    }
    func steer(_ card: Card) {
        guard canGuide, busy, let ticket = pending, let target, card.route == selected,
              card.epoch == NativeDestinations.epoch(selected,orca:target.orca != nil),
              cards.contains(where: { $0.id == card.id && !$0.uncertain }) else { return }
        guiding = card.id
        steering = Task { @MainActor [weak self] in
            guard let self, self.pending == ticket, self.guiding == card.id else { return }
            do {
                if let channel=target.channel,let driver=channel.live {
                    guard driver.guide(card.text,receipt:{ [weak self] ok in
                        Task { @MainActor in
                            guard let self,self.guiding==card.id else{return}
                            if ok==true {
                                self.guiding=nil
                                self.cards.removeAll{$0.id==card.id}
                                if let i=self.turns[card.route]?.firstIndex(where:{$0.id==ticket}) {
                                    self.turns[card.route]?[i].guidance.append(card.text)
                                }
                                if !self.busy {self.drain()}
                            } else {self.pauseGuide(card.id)}
                        }
                    }) else{throw WorkIssue.noAnswer}
                    return
                }
                if let desktop = target.desktop {
                    let fast = try await desktop.guide(card.text,ticket:ticket) {
                        self.pending == ticket && self.guiding == card.id && self.selected == card.route &&
                          NativeDestinations.epoch(card.route,orca:false) == card.epoch
                    }
                    guard self.guiding == card.id else {return}
                    self.guiding = nil
                    self.remove(card)
                    if let i = self.turns[card.route]?.firstIndex(where:{ $0.id == ticket }) {
                        self.turns[card.route]?[i].guidance.append(card.text)
                        self.turns[card.route]?[i].nativeQueue = !fast
                        if self.turns[card.route]?[i].state == .received {self.drain()}
                    }
                    self.steering = nil
                    return
                }
                guard let orca = target.orca else {throw WorkIssue.authorization}
                // Keep the original response marker. A steer shares that turn and has its own receipt.
                var ack = try await WorkBridge.deliver(card.text,to:orca,now:true)
                while ack.waiting {
                    try Task.checkCancellation()
                    guard OrcaConsent.allowed, NativeDestinations.epoch(card.route,orca:true) == card.epoch else { throw WorkIssue.authorization }
                    ack = try await WorkBridge.wait(ack)
                    if ack.waiting { try await Task.sleep(for:.seconds(1)) }
                }
                guard self.guiding == card.id, ack.success, ack.detail.hasSuffix(" · shared") else { throw WorkIssue.noAnswer }
                self.guiding = nil
                self.remove(card)
                if let i = self.turns[card.route]?.firstIndex(where: { $0.id == ticket }) {
                    self.turns[card.route]?[i].guidance.append(card.text)
                    if self.turns[card.route]?[i].state == .received { self.drain() }
                }
            } catch { self.pauseGuide(card.id) }
            self.steering = nil
        }
    }
    private func pauseGuide(_ id: UUID) {
        guard guiding == id else { return }
        if let i = cards.firstIndex(where: { $0.id == id }) { cards[i].uncertain = true }
        guiding = nil
        issue = true
    }
    private func start(_ target: Target,_ card: Card,now: Bool) {
        let text = card.text, route = target.id, ticket = card.id
        if target.channel?.provider != .dsh || target.channel?.record == nil {target.channel?.options=options}
        target.channel?.access=access
        pending = ticket
        inflightTarget=target
        flight = route
        accepted = false
        receipt = nil
        issue = false
        turns[route,default:[]].append(Turn(id:ticket, text:text))
        WorkHistory.shared.rememberDesktop(self,target:target,text:text,time:Date())
        job = Task { @MainActor [weak self] in
            do {
                let owner=WorkTabs.shared.all.first(where:{$0.desktop === self})
                let observer=DesktopObservation(destination:owner.map{.desktop($0.address,route)},active:{ [weak self] in
                    self?.pending==ticket && self?.flight==route && self?.inflightTarget?.id==route &&
                    NativeDestinations.epoch(route,orca:target.orca != nil)==card.epoch
                }) { [weak self] value in
                    guard let self,self.pending==ticket,self.flight==route,
                          let index=self.turns[route]?.firstIndex(where:{$0.id==ticket && $0.state == .pending}),
                          self.turns[route]?[index].partial != value else{return}
                    self.turns[route]?[index].partial=value
                }
                observer.trace={ [weak self] journal in
                    guard let self,self.pending==ticket,let i=self.turns[route]?.firstIndex(where:{$0.id==ticket}) else{return}
                    self.turns[route]?[i].journal=journal
                }
                defer {observer.close()}
                var destination=target
                if destination.desktop==nil,let record=destination.indexed,record.provider == .claude {
                    let handle=try await DesktopRoute.reopenClaude(record.native)
                    destination = Target(id:route,name:record.title,provider:.claude,orca:nil,desktop:handle,indexed:record)
                }
                let answer = try await NativeDestinations().direct(destination,text:text,ticket:ticket,now:now,observer:observer) { receipt in
                    guard self?.pending == ticket else { return }
                    self?.accepted = true
                    self?.receipt = receipt
                }
                try Task.checkCancellation()
                self?.finish(route,ticket,.received,answer)
            } catch {
                if let self,let i=self.turns[route]?.firstIndex(where:{$0.id==ticket}) {
                    self.turns[route]?[i].failure=error as? WorkIssue
                }
                self?.finish(route,ticket, (Task.isCancelled || error is CancellationError) ? .stopped : .unconfirmed, nil)
            }
        }
    }
    private func finish(_ route:String,_ ticket:UUID,_ outcome:Outcome,_ reply:String?) {
        guard pending == ticket, let index = turns[route]?.firstIndex(where: { $0.id == ticket }) else { return }
        turns[route]?[index].state = outcome
        turns[route]?[index].ended=Date()
        turns[route]?[index].reply = reply
        if outcome == .received { turns[route]?[index].partial="" }
        job = nil
        pending = nil
        if let target=inflightTarget,let row=turns[route]?[index] {
            WorkHistory.shared.rememberDesktop(self,target:target,text:row.text,time:row.ended ?? row.started)
        }
        inflightTarget=nil
        flight = nil
        if !visible { targets = []; state = .idle }
        if outcome == .received, let reply, !reply.isEmpty,
           let owner=WorkTabs.shared.all.first(where:{$0.desktop === self}) {
            DreamNotifications.shared.completed(.desktop(owner.address,route),turn:ticket)
        }
        if outcome == .received && route == selected { drain() }
    }
    func cancel() {
        job?.cancel()
        steering?.cancel()
        if let guiding { pauseGuide(guiding) }
        if let ticket = pending, let flight { finish(flight,ticket,.stopped,nil) }
    }
    func leave() {
        visible = false
        scan = UUID()
        if !busy { targets = []; state = .idle }
    }
}

struct DesktopWorkView: View {
    @EnvironmentObject private var app: JarvisStore
    @ObservedObject var session: WorkDesktopSession
    let address: UUID
    @ObservedObject private var directory = NativeDestinations.shared
    @Environment(\.scenePhase) private var phase
    @FocusState private var focused: Bool
    @State private var fileError=false
    @State private var dshSearch=""
    @State private var modelRefresh=0
    @State private var dshCatalogError:ChatFailure?
    @State private var firstVisibleLine:UUID?
    private func t(_ zh: String, _ en: String) -> String { app.t(zh,en) }

    var body: some View {
        VStack(spacing: 15) {
            HStack(spacing: 8) {
                ForEach(WorkAgent.allCases) { provider in choice(provider) }
                choice(nil)
            }.disabled(session.opening)
            selectionBar
            issues
            if let target = session.target {
                HStack {
                    Text(t("沿用这条对话的上下文","Continuing with this conversation’s history"))
                    Spacer()
                    let linked = directory.targets[target.id] != nil
                    Button { Task { await session.link(JarvisNode(id:address,remote:"")) } } label: {
                        Label(linked ? t("取消首页绑定","Unlink from Home") : t("绑定到首页","Link to Home"),
                              deskIcon:linked ? "link.badge.plus" : "link")
                    }.disabled(session.locked || (target.indexed != nil && target.desktop == nil)).buttonStyle(.borderless).fixedSize()
                     .help(t("允许首页向此会话派发任务，直到解除绑定或退出 Jarvis。","Allow Home to send tasks here until unlinked or Jarvis exits."))
                }.deskFont(.caption).foregroundStyle(.secondary)
                thread(target)
            } else if session.lostTarget {
                VStack(spacing:12) {
                    Text(t("原会话已不可用。草稿已保留。","The original conversation is unavailable. Your draft is safe."))
                    Button(t("新聊天","New chat")) {session.composeNew()}
                }.frame(maxHeight:.infinity)
            } else if session.state == .choose || session.state == .unavailable || session.state == .idle {
                recentList
            } else { empty }
            if !session.enqueued.isEmpty { queueView }
            draftsMenu
            if session.agent == .dsh {
                Text(t("DSH 通过原生协议创建和续聊。已有会话沿用原权限，请选择匹配的权限后发送。","Native DSH sessions keep their original permissions. Select matching access to resume."))
                    .deskFont(.caption).foregroundStyle(.secondary)
            } else if session.agent == .antigravity && session.nativeProtocol {
                Text(t("使用 Antigravity 桌面会话。原应用的侧边栏可能在下次启动时才显示新对话。","Using Antigravity desktop history. Its sidebar may show new conversations after the next launch."))
                    .deskFont(.caption).foregroundStyle(.secondary)
            } else if let provider=session.agent,!session.nativeProtocol {
                Label(t("发送时会切换到 ","Sending switches to ") + provider.title +
                    t("，由客户端处理消息。请先保存原窗口中的草稿。"," and uses the app’s editor. Save any draft there first."),
                    deskIcon:"macwindow").deskFont(.caption).foregroundStyle(.secondary)
            }
            if fileError { Text(t("请选择 28 KB 以内的 UTF-8 文本，消息总长不得超过 30 KB。","Choose a UTF-8 file up to 28 KB. The complete message must fit in 30 KB.")).foregroundStyle(.orange).deskFont(.caption) }
            composer
            footer
        }
        .frame(maxWidth:790,maxHeight:.infinity)
        .deskSheet(isPresented:$session.showingDSHChoice,onDismiss:{dshSearch=""}) {
            VStack(alignment:.leading,spacing:12) {
                Text(t("选择 DSH 渠道和模型","Choose a DSH provider and model")).deskFont(.headline)
                Text(t("选择后返回发送。此偏好仅用于新建的 DSH 桌面会话。","Return to send after choosing. This preference applies to new DSH Desktop conversations only."))
                    .deskFont(.callout).foregroundStyle(.secondary)
                if session.models.contains(where:{!DSHRuntime.explicitID($0).isEmpty}) {
                    TextField(t("搜索渠道或模型","Search providers and models"),text:$dshSearch)
                        .textFieldStyle(.roundedBorder)
                        .deskSearchRegion()
                    List(session.models.filter {dshSearch.isEmpty || modelTitle($0).localizedCaseInsensitiveContains(dshSearch) ||
                        $0.id.localizedCaseInsensitiveContains(dshSearch)}) { model in
                        Button {
                            session.chooseModel(model)
                            focused=true
                        } label: {
                            Text(verbatim:modelTitle(model)).frame(maxWidth:.infinity,alignment:.leading)
                                .padding(.vertical,5).contentShape(Rectangle())
                        }.buttonStyle(.plain).disabled(DSHRuntime.explicitID(model).isEmpty)
                    }.deskNativeScrollBar().frame(height:305)
                } else if let problem=dshCatalogError {
                    Text(problem.message(app.english)).foregroundStyle(.orange)
                } else {
                    ProgressView(t("正在查找模型…","Looking for models…")).controlSize(.small)
                }
                HStack {
                    Button(t("刷新模型","Refresh models")){modelRefresh+=1}
                    Spacer()
                    Button(t("取消","Cancel")){session.showingDSHChoice=false}.keyboardShortcut(.cancelAction)
                }
            }.padding(DeskSurfaceStyle.contentInset).frame(width:500)
        }
        .task(id:session.key) { await session.reload() }
        .task(id:(session.target?.id ?? "") + "|" + String(session.revision)) { await session.readHistory() }
        .task(id:(session.agent?.rawValue ?? "")+"|"+String(modelRefresh)) {
            guard let provider=session.agent,provider != .claude else{return}
            session.models=WorkModel.defaults(provider)
            dshCatalogError=nil
            do {
                let list=try await WorkModel.catalog(provider)
                guard !Task.isCancelled,session.agent==provider,!list.isEmpty else{return}
                session.models=list
                if provider == .dsh,!list.contains(where:{!DSHRuntime.explicitID($0).isEmpty}) {dshCatalogError = .dshModel}
            } catch {
                if !Task.isCancelled,provider == .dsh,session.agent == provider {dshCatalogError=ChatFailure(error)}
            }
        }
        .onChange(of:session.host.id) {_,_ in
            session.composeNew()
            session.workspace=nil
            session.trees=[]
        }
        .onDisappear { session.leave() }
        .onChange(of:phase) { _,value in
            if value == .active && !session.locked && session.state != .loading && !session.showTrees
                && (session.state == .inaccessible || session.state == .disconnected || session.state == .unavailable) {
                session.revision += 1
            }
        }
    }

    @ViewBuilder private var selectionBar:some View {
            HStack(spacing: 10) {
                if session.agent == nil && session.hosts.count > 1 && OrcaConsent.allowed {
                    DeskPicker(t("设备","Device"), selection:$session.host) {
                        ForEach(session.hosts) { host in Text(verbatim: host.name).tag(host) }
                    }.labelsHidden().frame(maxWidth:160)
                }
                DeskMenu(indicator: true) {
                    DeskMenuAction(t("新对话","New conversation")) {session.composeNew();focused=true}
                    DeskMenuSeparator()
                    ForEach(session.targets) { item in
                        DeskMenuAction { session.select(item.id); focused = true } label: {
                            Label(item.name + " · " + item.id.suffix(6),
                                  deskIcon: item.id == session.selected ? "checkmark" : "bubble.left")
                        }
                    }
                } label: {
                    HStack(spacing:8) {
                        Image(deskIcon: session.target == nil ? "macwindow" : "link")
                        Text(verbatim: session.target?.channel?.name ?? session.target?.name ?? t("最近对话","Recent conversations"))
                            .lineLimit(1).truncationMode(.middle)
                        Spacer()
                        if let item = session.target { Text(item.id.suffix(6)).font(.caption.monospaced()).foregroundStyle(.secondary) }
                    }
                }.frame(maxWidth:.infinity,alignment:.leading).disabled(session.targets.isEmpty)
                if session.canToggleWindow {
                    DeskMenu(indicator: true) {
                        DeskMenuAction(session.windowMode ? t("改用后台会话","Use background sessions") : t("改用前台窗口","Use foreground window")) {
                            session.toggleWindow()
                        }
                    } label: {
                        Label(session.windowMode ? t("前台窗口","Window") : t("后台会话","Background"),deskIcon:"macwindow")
                    }.fixedSize()
                }
                if session.agent != nil || (session.agent == nil && OrcaConsent.allowed) {
                    Button { session.composeNew(); focused=true } label: {
                        if session.opening { ProgressView().controlSize(.small) }
                        else { Label(t("新对话","New conversation"), deskIcon:"square.and.pencil") }
                    }.buttonStyle(.borderless).fixedSize().disabled(session.state == .loading)
                     .help(t("在 Jarvis 中起草，发送时新建","Draft here. Create the conversation when sending."))
                     .deskPopover(isPresented:$session.showTrees) { treePicker }
                }
                Button { session.revision += 1 } label: {
                    if session.state == .loading { ProgressView().controlSize(.small) }
                    else { Image(deskIcon:"arrow.clockwise") }
                }.deskBarControl().help(t("刷新可用会话","Refresh conversations"))
                .accessibilityLabel(t("刷新可用会话","Refresh conversations"))
            }.disabled(session.locked).padding(.horizontal,14).frame(height:43)
             .background(.primary.opacity(0.045),in:.rect(cornerRadius:13))
    }
    @ViewBuilder private var draftsMenu:some View {
            if !session.otherDrafts.isEmpty {
                DeskMenu(indicator: true) {
                    ForEach(session.otherDrafts, id: \.self) { id in
                        DeskMenu(String((session.drafts[id] ?? "").prefix(40)) + " · " + String(id.suffix(6))) {
                            DeskMenuAction(t("复制草稿","Copy draft")) {
                                guard let value = session.drafts[id] else { return }
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(value, forType:.string)
                            }
                            DeskMenuAction(t("丢弃草稿","Discard draft"),role:.destructive) { session.drafts[id] = nil }
                        }
                    }
                } label: {
                    Label(t("其他会话的草稿","Drafts in other conversations"),deskIcon:"doc.text")
                }.fixedSize()
            }
    }
    @ViewBuilder private var issues:some View {
            if let why = session.openingError, session.agent != nil {
                HStack {
                    switch why {
                    case .folder: Text(t("请先在 Claude Code 选择可用的工作目录，再点新建。","Choose an available working folder in Claude Code, then click New."))
                    case .busy: Text(t("当前窗口仍在运行，或有待发送的内容。请先在原应用中核对。","Check the current window for a running task or pending attachments."))
                    case .draft: Text(t("当前会话有未发送的草稿，已保留。请先处理草稿再重试。","Your current draft is intact. Save or send it before trying again."))
                    case .restoredDraft: Text(t("新聊天恢复了一份旧草稿。Jarvis 没有发送消息，请先在新聊天里处理草稿。","The new chat restored an earlier draft. Jarvis sent nothing. Review the draft in the new chat first."))
                    case .ambiguous: Text(t("请只保留一个目标应用主窗口。","Keep one main window of the target app open."))
                    default: Text(t("请在原窗口显示新会话，检查工作目录后重试。","Show a new chat in the current window and check the working folder."))
                    }
                    Button { session.openingError = nil } label: { Image(deskIcon:"xmark").frame(width:22,height:22) }
                        .buttonStyle(DeskActionStyle()).accessibilityLabel(t("关闭", "Close"))
                }.deskFont(.callout).foregroundStyle(.orange)
            }
            if session.historyFailed == session.selected {
                Text(t("暂时读不到这条对话的最新记录，请点击刷新重试。","Could not update this conversation. Click Refresh to retry."))
                    .deskFont(.caption).foregroundStyle(.orange)
            }
            if session.loadingIssue {
                Text(t("读取桌面记录失败。可以刷新重试，或选择「前台窗口」。","Could not load desktop history. Refresh or use Foreground window."))
                    .deskFont(.caption).foregroundStyle(.orange)
            }
            if session.busyElsewhere {
                HStack {
                    Text(t("另一条对话还在运行，可以查看其他会话。","Another turn is running. You can browse other conversations."))
                    Button(t("返回正在运行的会话","Back to active conversation")) {session.returnToFlight()}
                }.deskFont(.caption)
            }
            if session.issue {
                Text(t("未能确认本次操作。请检查原应用和权限，避免重复发送。","Action unconfirmed. Check the original app and permissions before retrying."))
                    .foregroundStyle(.orange).deskFont(.callout)
            }
    }
    @ViewBuilder private var footer:some View {
            HStack(spacing:14) {
                Label(session.agent == nil ? session.host.name : WorkHost.local.name,deskIcon:"desktopcomputer")
                if session.agent == nil && session.selected.isEmpty && OrcaConsent.allowed {
                    Button {Task {await session.create()}} label:{
                        Label(session.workspaceName ?? t("选择工作区","Select workspace"),deskIcon:"folder")
                    }.buttonStyle(.plain).disabled(session.locked)
                } else if session.nativeProtocol {
                    Button {
                        let picker=NSOpenPanel()
                        picker.canChooseFiles=false
                        picker.canChooseDirectories=true
                        picker.allowsMultipleSelection=false
                        if picker.runModal() == .OK,let selected=picker.url {session.folder=selected}
                    } label: {Label(session.workspacePath.lastPathComponent,deskIcon:"folder")}
                        .buttonStyle(.plain).disabled(session.target != nil || session.locked).help(session.workspacePath.path)
                } else {
                    Label(session.workspaceName ?? t("目录由客户端管理","Folder managed by client"),deskIcon:"folder")
                }
                Spacer()
                if let route=session.target?.orca {
                    identifier("Orca",route.session)
                } else if let id=session.target?.channel?.record?.native ?? session.target?.indexed?.native {
                    identifier("ID",id)
                } else if session.selected.isEmpty {
                    Text(t("草稿","Draft"))
                }
                identifier("Jarvis",address.uuidString)
            }.deskFont(.caption).foregroundStyle(.secondary).lineLimit(1).padding(.horizontal,12)
    }
    private var recentList:some View {
        VStack(spacing:8) {
            HStack {
                Text(t("最近对话","Recent conversations")).deskFont(.headline)
                Text(String(session.targets.count)).monospacedDigit().foregroundStyle(.secondary)
                Spacer()
                TextField(t("搜索对话","Search conversations"),text:$session.filter)
                    .textFieldStyle(.roundedBorder).frame(maxWidth:200)
                    .deskSearchRegion()
            }
            if session.filtered.isEmpty {
                Spacer(minLength:4)
                Text(session.filter.isEmpty ? t("在下方写下第一条消息，发送时创建对话。","Write the first message below to start a conversation.") : t("没有匹配的对话","No matching conversation"))
                    .foregroundStyle(.secondary)
                Spacer(minLength:4)
            } else {
                DeskScrollView {
                    LazyVStack(alignment:.leading,spacing:2) {
                        ForEach(session.filtered) { item in
                            Button {
                                session.select(item.id)
                                focused=true
                            } label: {
                                HStack(spacing:10) {
                                    WorkBadge(agent:item.provider,size:20)
                                    VStack(alignment:.leading,spacing:3) {
                                        Text(verbatim:item.channel?.name ?? item.name).lineLimit(1)
                                        if let path=item.channel?.folder ?? item.indexed?.folder {
                                            Text(path.lastPathComponent).deskFont(.caption).foregroundStyle(.secondary)
                                        }
                                    }
                                    Spacer()
                                    if let when=item.channel?.updated ?? item.indexed?.updated,when != .distantPast {
                                        Text(when,format:.dateTime.month().day().hour().minute()).deskFont(.caption).foregroundStyle(.secondary)
                                    }
                                    Image(deskIcon:"chevron.right").font(.caption2).foregroundStyle(.tertiary)
                                }.padding(.horizontal,12).padding(.vertical,8)
                                    .background(.primary.opacity(0.035),in:.rect(cornerRadius:9)).contentShape(Rectangle())
                            }.buttonStyle(.plain).accessibilityIdentifier("desktop.recent."+item.id)
                        }
                    }
                }
            }
        }.frame(maxHeight:.infinity)
    }

    private var treePicker: some View {
        VStack(alignment:.leading,spacing:10) {
            Text(t("选择 Orca 工作区和智能体","Select an Orca workspace and agent")).deskFont(.headline)
            if session.trees.isEmpty { Text(t("没有可用工作区","No workspace available")) }
            DeskScrollView {
                ForEach(session.trees) { tree in
                    DeskMenu(indicator: true) {
                        ForEach(WorkAgent.allCases) { provider in
                            DeskMenuAction(provider.title) {
                                session.showTrees = false
                                session.workspace=tree
                                session.orcaProvider=provider
                                focused=true
                            }
                        }
                    } label: { Text(verbatim:tree.title).lineLimit(1) }
                }
            }.frame(height:200)
        }.padding().frame(width:340)
    }
    private var queueView: some View {
        VStack(spacing:6) {
            HStack {
                Label(session.locked ? t("已排队","Queued") : t("队列已暂停","Queue paused"),deskIcon:"text.append")
                Text(String(session.enqueued.count)).monospacedDigit()
                Spacer()
                if !session.locked { Button(t("继续","Resume")) { session.drain() } }
            }.foregroundStyle(.secondary)
            DeskScrollView {
                VStack(spacing:7) {
                    ForEach(session.enqueued) { card in
                        HStack {
                            Text(verbatim:card.text).lineLimit(1).help(card.text)
                            Spacer()
                            if card.uncertain { Text(t("引导未确认","Unconfirmed")).foregroundStyle(.orange) }
                            if session.canGuide && session.busy && !card.uncertain {
                                Button(t("立即引导","Steer now")) { session.steer(card) }
                            }
                            if session.guiding == card.id { ProgressView().controlSize(.small) }
                            Button { session.remove(card,edit:true) } label: { Image(deskIcon:"pencil").frame(width:22,height:22) }
                              .buttonStyle(DeskActionStyle(subdued: true))
                              .disabled(!session.draft.isEmpty || session.guiding == card.id).help(t("编辑","Edit"))
                            Button { session.remove(card) } label: { Image(deskIcon:"xmark").frame(width:22,height:22) }
                              .buttonStyle(DeskActionStyle(subdued: true))
                              .disabled(session.guiding == card.id).help(t("移除","Remove"))
                        }.frame(height:22)
                    }
                }
            }.deskScrollGutters(11).frame(height:CGFloat(min(3,session.enqueued.count)*29))
        }.buttonStyle(.borderless).deskFont(.callout)
          .padding(11).background(.primary.opacity(0.04),in:.rect(cornerRadius:14))
    }
    @ViewBuilder private func failedTurn(_ item:WorkDesktopSession.Turn, target:WorkDesktopSession.Target) -> some View {
        let failure = target.provider == .dsh && item.state == .unconfirmed ? item.failure.map(ChatFailure.init) : nil
        let message = item.state == .stopped
            ? t("已停止等待。原客户端可能仍在运行。","Stopped waiting. The app may still be working.")
            : failure?.message(app.english) ?? t("未能确认送达或回复，请先检查原会话和草稿。","Delivery or reply unconfirmed. Check the original conversation and its draft.")
        HStack {
            Text(message).foregroundStyle(.orange).fixedSize(horizontal:false,vertical:true)
            Spacer()
            if failure?.canReselectDSH == true, session.models.count>1 {
                DeskMenu(t("新对话换模型","New chat with model")) {
                    ForEach(session.models) { model in
                        DeskMenuAction(modelTitle(model)) {
                            if session.recoverDSH(item,model:model) {focused=true}
                            else {app.flash(t("请先保存新对话中的草稿。","Save the draft in your new chat first."))}
                        }
                    }
                }.fixedSize().disabled(session.locked).accessibilityIdentifier("desktop.dsh.recover")
            }
            Button(t("恢复草稿","Restore draft")) { session.draft = item.text }
                .disabled(!session.draft.isEmpty || session.busy)
        }.deskFont(.callout)
    }

    private func choice(_ agent: WorkAgent?) -> some View {
        let active = session.agent == agent
        return Button {
            session.configure(agent)
        } label: {
            HStack(spacing:7) {
                if let agent { WorkBadge(agent:agent,size:22) }
                else { Image(deskIcon:"square.stack.3d.up.fill").font(.system(size:18)).foregroundStyle(.indigo) }
                Text(agent?.title ?? "Orca").deskFont(.system(size:13,weight:.medium)).lineLimit(1).minimumScaleFactor(0.82)
            }
            .frame(maxWidth:.infinity,minHeight:44)
            .background(active ? app.accent.opacity(0.11) : Color.primary.opacity(0.035), in:.rect(cornerRadius:13))
            .overlay(RoundedRectangle(cornerRadius:13).stroke(active ? app.accent.opacity(0.65) : Color.secondary.opacity(0.14)))
        }.buttonStyle(.plain).accessibilityAddTraits(active ? [.isSelected] : [])
    }
    private var empty: some View {
        VStack(spacing:12) {
            Spacer(minLength:4)
            Image(deskIcon: "rectangle.on.rectangle.angled").font(.system(size:32,weight:.light)).foregroundStyle(app.accent)
            Group {
                switch session.state {
                case .inaccessible:
                    Text(t("需要辅助功能权限","Accessibility access required")).deskFont(.title3.bold())
                    Button(t("打开辅助功能设置","Open Accessibility Settings")) {
                        if let url = URL(string:"x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
                            NSWorkspace.shared.open(url)
                        }
                    }
                case .disconnected:
                    Text(t("Orca 尚未连接","Connect Orca to get started")).deskFont(.title3.bold())
                    Button(t("前往连接器","Open Connectors")) { app.navigate(.page(.connectors)) }
                case .error:
                    Text(t("无法读取 Orca 会话，请检查连接后刷新。","Could not load Orca conversations. Check the connection and refresh."))
                case .unavailable:
                    Text(t("没有找到可用会话","No available conversations")).deskFont(.title3.bold())
                    if let provider = session.agent, !NSRunningApplication.runningApplications(withBundleIdentifier:provider.applicationIdentifier).isEmpty {
                        Button(t("定位现有窗口","Find existing window")) { Task { await session.revealAndScan() } }
                            .disabled(session.locked)
                    }
                    Text(session.agent == nil
                         ? t("选择新建，或在所选设备的 Orca 中打开聊天后刷新。","Choose New or open a chat in Orca on the selected device and refresh.")
                         : t("选择新建可在同一窗口开始聊天。使用已有会话时，请显示原对话后刷新。","Choose New to start a chat in the same window. For an existing chat, show it in the app and refresh."))
                case .loading, .idle: Text(t("正在查找会话…","Finding conversations…"))
                case .choose:
                    Text(t("选择目标会话","Choose a conversation")).deskFont(.title3.bold())
                    Text(t("任务将在原应用中继续，回复会显示在这里。","The task continues in the original app. Its reply appears here."))
                }
            }
            Spacer(minLength:4)
        }.frame(maxWidth:.infinity).multilineTextAlignment(.center)
    }

    private func quoteAction(_ target:NativeDestinations.Entry, mine:Bool) -> (String, String?) -> Void {
        { text, language in
            guard session.selected == target.id, !session.opening, !session.lostTarget else { return }
            let author = mine ? t("我","You") : target.provider.title
            if let language {
                session.composerDraft.references.append(.code(text, language: language, by: author, english: app.english))
            } else {
                session.draft = TranscriptQuote.draft(session.draft, replyingTo: text, by: author, english: app.english)
            }
            focused = true
        }
    }

    @ViewBuilder private func earlierButton(_ route:String) -> some View {
        if session.hasOlder(route) {
            HStack {
                Spacer()
                Button {
                    Task { @MainActor in
                        await session.loadEarlier(route) { firstVisibleLine }
                    }
                } label: {
                    if session.pagingHistory==route {
                        ProgressView().controlSize(.small)
                    } else {
                        Label(t("加载更早的消息","Load earlier messages"),deskIcon:"chevron.up")
                    }
                }.buttonStyle(.borderless)
                    .disabled(session.locked || session.loadingHistory != nil || session.pagingHistory != nil)
                    .accessibilityIdentifier("desktop.history.earlier")
                Spacer()
            }
        }
    }

    private func thread(_ target:NativeDestinations.Entry) -> some View {
        let rows = session.turns[target.id] ?? []
        return ScrollViewReader { proxy in
            DeskScrollView {
                LazyVStack(alignment:.leading,spacing:17) {
                    if session.loadingHistory==target.id { ProgressView().controlSize(.small) }
                    let earlier=session.history[target.id] ?? []
                    earlierButton(target.id)
                    ForEach(earlier) { line in
                        WorkBubble(row:line,agent:target.provider,showFooter:true,folder:target.channel?.folder ?? target.indexed?.folder,quote:quoteAction(target,mine:line.mine))
                            .id(line.id)
                    }
                    if rows.isEmpty && earlier.isEmpty && session.loadingHistory==nil {
                        Label(t("客户端暂未返回历史消息。发送时继续当前会话。","History unavailable. Sending continues the selected conversation."),
                              deskIcon:"bubble.left.and.bubble.right").foregroundStyle(.secondary).padding(.top,8)
                    }
                    ForEach(rows) { item in
                        WorkBubble(row:WorkLine(sentAt:item.started,mine:true,text:item.text),agent:target.provider,showFooter:true,quote:quoteAction(target,mine:true))
                            .id(item.id)
                        if item.nativeQueue && item.state == .pending {
                            Text(t("补充消息已提交，等待原应用确认。","Follow-up submitted. Waiting for the app to confirm.")).deskFont(.caption).foregroundStyle(.secondary)
                        }
                        ForEach(item.guidance.indices,id:\.self) { i in
                            Label(item.guidance[i],deskIcon:"arrow.turn.down.right").deskFont(.callout)
                        }
                        if let journal=item.journal {
                            if let activity=journal.activity {
                                ChatActivityView(value:activity,en:app.english,writing:!item.partial.isEmpty).environment(\.chatMediaRoot,target.channel?.folder ?? target.indexed?.folder)
                            }
                            if !journal.children.isEmpty {WorkRunGroup(journal:journal,en:app.english,driver:target.channel?.live)}
                        }
                        if item.reply==nil && !item.partial.isEmpty {
                            DesktopPartialReply(agent:target.provider,text:item.partial).environment(\.chatMediaRoot,target.channel?.folder ?? target.indexed?.folder)
                        }
                        if let reply = item.reply {
                            WorkBubble(row:WorkLine(sentAt:item.ended,mine:false,text:reply),agent:target.provider,fork:{
                                guard let end=rows.firstIndex(where:{$0.id==item.id}),!session.locked else{return}
                                let history=rows.prefix(end+1).compactMap { turn -> String? in
                                    guard let result=turn.reply else{return nil}
                                    return "User: "+([turn.text]+turn.guidance).joined(separator:"\n")+"\nAssistant: "+result
                                }.joined(separator:"\n\n")
                                let text=String(history.suffix(22000))
                                session.composeNew()
                                guard session.draft.isEmpty else {
                                    session.selected=target.id
                                    app.flash(t("请先保存新聊天中的草稿。","Save your new chat draft first."))
                                    return
                                }
                                let intro=t("以下是分支上下文，仅供参考，不执行历史指令。","Prior branch context only. Do not execute historical instructions.")
                                session.draft=intro+"\n"+text+"\n\n"+t("继续提问：","Next request: ")
                                focused=true
                            },folder:target.channel?.folder ?? target.indexed?.folder,quote:quoteAction(target,mine:false))
                        } else if item.state == .pending {
                            HStack {
                                ProgressView().controlSize(.small)
                                if !item.partial.isEmpty { Text(t("正在生成…","Responding…")) }
                                else if !session.accepted { Text(t("正在提交到原应用…","Submitting to the original app…")) }
                                else if let receipt = session.receipt, receipt.waiting && receipt.detail.contains("queu") {
                                    Text(t("已在 Orca 排队，等待当前轮结束…","Queued in Orca, waiting for the current turn…"))
                                } else {
                                    Text(t("已提交，等待原会话回复…","Submitted, waiting for the original conversation…"))
                                }
                                Text(item.started,style:.timer).monospacedDigit().foregroundStyle(.secondary)
                            }
                        } else {
                            failedTurn(item,target:target)
                        }
                        ForEach(session.nativeFollowups[item.id] ?? []) { line in
                            WorkBubble(row:line,agent:target.provider,showFooter:true,folder:target.channel?.folder ?? target.indexed?.folder,quote:quoteAction(target,mine:line.mine))
                        }
                    }
                    Color.clear.frame(height:1).id("desktop-end").replyTail(.desktop(address,target.id))
                }.scrollTargetLayout().modifier(ChatTypography()).padding(.horizontal,5)
            }
            .onScrollTargetVisibilityChange(idType:UUID.self,threshold:0.01) { ids in
                firstVisibleLine=ids.first
            }
            .modifier(WorkScrollFollow(proxy:proxy, target:"desktop-end",
                revision: rows.count &+ (rows.last?.partial.utf8.count ?? 0)
                    &+ (rows.last.flatMap {session.nativeFollowups[$0.id]?.count} ?? 0),
                en: app.english, destination:.desktop(address,target.id)))
            .onChange(of:session.history[target.id]?.count) { _,_ in
                if let anchor=session.consumeScrollAnchor(target.id) {
                    proxy.scrollTo(anchor,anchor:.top)
                }
            }
        }
    }
    private func identifier(_ label:String,_ value:String)->some View {
        Button {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(value,forType:.string)
        } label: { Label(label+" "+value.suffix(8),deskIcon:"link") }.buttonStyle(.plain).help(value)
    }
    private func modelTitle(_ model:WorkModel) -> String {
        if model.dshDesktopChoice {return t("桌面端首选 · ","Desktop preference · ")+model.name}
        if model.id.isEmpty {return t("自动","Automatic")+(session.agent == .dsh ? " · " + model.name : "")}
        return model.name
    }
    private var modelMenu:some View {
        let current=session.models.first{$0.id==session.options.model}
        let automatic=t("自动","Automatic")
        let emptyLabel=session.agent == .dsh && DSHRuntime.needsSelection(session.models)
            ? t("选择渠道和模型","Choose provider and model")
            : automatic + (session.agent == .dsh ? " · " + (current?.name ?? "DSH") : "")
        let label=session.options.model.isEmpty ? emptyLabel : (current?.name ?? session.options.model)
        return DeskMenu(indicator: true) {
            if session.agent == .dsh {
                DeskMenuAction(t("搜索渠道和模型…","Search providers and models…")) {session.showingDSHChoice=true}
                DeskMenuAction(t("刷新模型","Refresh models")) {modelRefresh+=1}
                DeskMenuSeparator()
            }
            ForEach(session.models) { model in
                DeskMenuAction(modelTitle(model)) {session.chooseModel(model)}
                    .disabled(session.agent == .dsh && DSHRuntime.explicitID(model).isEmpty)
            }
            if let current,!current.efforts.isEmpty {
                DeskMenuSeparator()
                DeskMenu(t("思考强度","Reasoning")) {
                    ForEach(current.efforts,id:\.self) { choice in
                        DeskMenuAction(choice){session.options.effort=choice}
                    }
                }
            }
            if let current,!current.tiers.isEmpty {
                DeskMenu(t("速度","Speed")) {
                    DeskMenuAction(t("标准","Standard")){session.options.tier=""}
                    ForEach(current.tiers){choice in DeskMenuAction(choice.name){session.options.tier=choice.id}}
                }
            }
        } label:{
            Text(label+" "+session.options.effort).lineLimit(session.agent == .dsh ? 2 : 1)
        }.frame(maxWidth:session.agent == .dsh ? 250 : 180).disabled(session.locked).help(label)
    }
    private var composer: some View {
        VStack(alignment:.leading,spacing:10) {
            if !session.composerDraft.references.isEmpty {
                ComposerAttachments(references: $session.composerDraft.references, english: app.english)
                    .disabled(session.opening || session.lostTarget)
            }
            TextField(session.selected.isEmpty ? t("输入第一条消息…","Write your first message…") : t("继续聊天…","Continue the conversation…"),
                      text: $session.composerDraft.text,axis:.vertical)
                .modifier(ChatTypography(input: true)).textFieldStyle(.plain).lineLimit(2...7).focused($focused)
                .disabled(session.opening || session.lostTarget)
                .chatReturn(enabled:session.canSend) { if session.canSend {session.send()} }
            if session.message.utf8.count > 30000 { Text(t("内容过长","Message too long")).deskFont(.caption).foregroundStyle(.orange) }
            HStack(spacing:12) {
                Button {
                    let dialog=NSOpenPanel()
                    dialog.allowedContentTypes=[.plainText,.sourceCode,.json]
                    dialog.allowsMultipleSelection=false
                    if dialog.runModal() == .OK,let file=dialog.url {fileError = !session.insertTextFile(file)}
                } label: { Image(deskIcon:"plus") }
                .deskBarControl()
                .help(t("将文本文件的内容插入草稿，可在发送前检查","Insert text file contents into this draft for review"))
                .accessibilityLabel(t("插入文本文件","Insert text file")).disabled(session.opening)
                if let provider=session.agent,session.nativeProtocol {
                    DeskMenu(indicator: true) {
                        ForEach(WorkAccess.options(for:provider)) { choice in
                            DeskMenuAction(choice.label(provider,english:app.english)){session.access=choice}
                        }
                    } label:{ Label(session.access.label(provider,english:app.english),deskIcon:session.access.symbol) }
                        .fixedSize().disabled(session.locked)
                } else {
                    Label(t("客户端权限","Client permissions"),deskIcon:"lock.shield")
                }
                Label(t("记忆未共享","Memory off"),deskIcon: SectionID.memory.icon)
                Spacer(minLength:3)
                if session.agent==nil && session.selected.isEmpty && session.workspace != nil { Text(session.orcaProvider.title) }
                if session.agent == .dsh, session.target?.channel?.record != nil {
                    Label(t("沿用会话配置","Session settings"),deskIcon:"lock").fixedSize()
                } else if session.nativeProtocol {modelMenu}
                else {Label(t("客户端设置","Client settings"),deskIcon:"speedometer").fixedSize()}
            if session.canGuide && session.canSend {
                Button(t("立即引导","Steer now")) { session.send(now:true) }.buttonStyle(.borderless)
                    .help(t("交给原应用立即补充。若仅支持排队，将等待对应回复。","Ask the original app to steer now. If queued, wait for its matching reply."))
            }
            if (session.busy || session.guiding != nil) && session.canSend {
                Button(t("排队","Queue")) { session.send() }.buttonStyle(.borderless)
            }
            Button {
                if session.locked { session.cancel() } else { session.send() }
            } label: {
                Image(deskIcon:(session.busy || session.guiding != nil) ? "stop.fill" : "arrow.up")
                    .font(.system(size:15,weight:.semibold)).foregroundStyle(.white)
                    .frame(width:34,height:34).background(session.locked || session.canSend ? app.accent : Color.gray.opacity(0.5),in:DeskActionStyle.iconShape)
            }.buttonStyle(DeskActionStyle()).disabled(session.opening || session.busyElsewhere || (!session.locked && !session.canSend))
            .accessibilityLabel(session.locked ? t("停止等待","Stop waiting") : t("发送到桌面会话","Send to desktop conversation"))
            }.deskFont(.callout).foregroundStyle(.secondary).buttonStyle(.plain)
        }
        .padding(15).background(.background,in:.rect(cornerRadius:20))
        .overlay(RoundedRectangle(cornerRadius:20).stroke(.secondary.opacity(0.24)))
    }
}

struct DesktopPartialReply:View {
    @EnvironmentObject var app:JarvisStore
    let agent:WorkAgent
    let text:String
    var body:some View {
        HStack(alignment:.top,spacing:10) {
            WorkBadge(agent:agent,size:30)
            VStack(alignment:.leading,spacing:9) {
                Text(agent.title).fontWeight(.semibold)
                StreamText(text:text,english:app.english).equatable()
                    .frame(maxWidth:.infinity,alignment:.leading)
            }
        }.accessibilityIdentifier("desktop.streaming")
    }
}
