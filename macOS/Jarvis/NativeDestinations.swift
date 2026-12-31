import AppKit
import ApplicationServices
import CryptoKit
import SwiftUI

/// In-process bindings use provider-owned desktop IDs or a pinned window.
/// A window restart invalidates only its AX binding.
@MainActor final class NativeDestinations: ObservableObject {
    static let shared = NativeDestinations()
    struct Paired: Codable {
        var alias: String {
            "jarvis_session_id:" + String(WorkLaunch.digest([node.remote, node.actorID, run, recipient]).prefix(32))
        }
        let node: JarvisNode
        let run: String
        let recipient: String
    }
    struct Entry: Identifiable {
        let id: String
        let name: String
        let provider: WorkAgent
        let orca: WorkRoute?
        let desktop: DesktopRoute?
        var paired: Paired?
        var channel: DesktopChannel?
        var indexed: DesktopRecord?
        var available: Bool {
            if orca != nil { return OrcaConsent.allowed }
            return desktop != nil || paired != nil || channel != nil || indexed != nil
        }
        var info: [String: String] {
            [
                "id": id, "title": name, "provider": provider.rawValue,
                "kind": paired != nil ? "jarvis" : (orca == nil ? "desktop" : "orca"),
                "memory": paired == nil ? "off" : "bounded_by_receiver",
            ]
        }
    }
    @Published private(set) var targets = [String: Entry]()
    var enabled: [Entry] { targets.values.filter(\.available).sorted { $0.name < $1.name } }
    func removeBindings(for node: JarvisNode) {
        for id in targets.values.filter({ $0.paired?.node == node }).map(\.id) { forget(id) }
    }
    func bind(_ node: JarvisNode, run: String, recipient: String, title: String, provider: WorkAgent) {
        let alias = Paired(node: node, run: run, recipient: recipient).alias
        targets[alias] = Entry(
            id: alias, name: title, provider: provider, orca: nil, desktop: nil,
            paired: Paired(node: node, run: run, recipient: recipient))
    }
    private static let providerKey = "jarvis.work.orca.revocation"
    private static func key(_ id: String) -> String { "jarvis.work.link.revocation." + WorkLaunch.digest([id]) }
    static func epoch(_ id: String, orca: Bool) -> String {
        let defaults = UserDefaults.standard
        let global = orca ? (defaults.string(forKey: providerKey) ?? "") : ""
        return global + (defaults.string(forKey: key(id)) ?? "")
    }
    func forget(_ id: String) {
        if targets[id]?.desktop == nil {
            UserDefaults.standard.set(UUID().uuidString, forKey: Self.key(id))
        }
        targets[id] = nil
    }
    func forgetOrca() {
        UserDefaults.standard.set(UUID().uuidString, forKey: Self.providerKey)
        targets = targets.filter { $0.value.orca == nil }
    }
    func bind(_ chat: WorkOrcaChat, name: String, to node: JarvisNode) async throws {
        guard OrcaConsent.allowed, chat.kind == "chat" else { throw WorkIssue.authorization }
        try await node.register(provider: "jarvis", title: "Work")
        let bound = try await node.call(
            "session.bind",
            [
                "provider": "orca", "kind": "chat", "environment": chat.route.environment,
                "native": chat.route.session, "generation": "linked-" + node.id.uuidString,
            ], host: true)
        guard let id = bound["jarvisID"] as? String, id == chat.route.id, OrcaConsent.allowed else {
            throw WorkIssue.authorization
        }
        targets[id] = Entry(id: id, name: name, provider: chat.agent, orca: chat.route, desktop: nil)
    }
    func bind(_ channel:DesktopChannel) {targets[channel.id]=channel.entry}
    func bind(_ route: DesktopRoute) {
        let id = route.id
        targets[id] = Entry(
            id: id, name: route.provider.title + " · " + route.name, provider: route.provider, orca: nil,
            desktop: route)
    }
    // Manual Desktop delivery uses a private router owned by this Work tab.
    // It grants neither Home dispatch nor memory access. Nothing is registered
    // in the shared address book or Home's restart queue.
    func direct(_ target: Entry, text: String, ticket: UUID, now: Bool = false,
                observer:DesktopObservation? = nil, progress: ((WorkDelivery?) -> Void)? = nil) async throws -> String {
        guard self !== Self.shared, target.paired == nil, target.available, targets.isEmpty,
            [target.desktop != nil,target.orca != nil,target.channel != nil].filter({$0}).count == 1
        else { throw WorkIssue.authorization }
        targets[target.id] = target
        defer { targets[target.id] = nil }
        return try await relay(target, text: text, ticket: ticket, now:now, observer:observer, progress:progress, checkpoint: nil)
    }
    /// Explicit replies get fresh tickets. Do not reuse attachments, scope, or a Home callback.
    func continueChat(_ id: String, provider: WorkAgent, text: String, ticket: UUID,
                      observer: DesktopObservation) async throws -> String {
        guard let target = targets[id], target.available, target.provider == provider else {
            throw WorkIssue.authorization
        }
        if let pair = target.paired {
            let generation = Self.epoch(id, orca: false)
            return try await pair.node.dispatch(
                text: text, run: pair.run, target: pair.recipient, ticket: ticket, scope: .init(mode: .off),
                attachments: [], authorized: { [weak self] in
                    self?.targets[id]?.paired?.alias == pair.alias && Self.epoch(id, orca: false) == generation
                })
        }
        return try await relay(target, text: text, ticket: ticket, observer: observer, checkpoint: nil)
    }
    func deliver(_ id: String, item: WorkLaunch, home: URL, observer:DesktopObservation? = nil) async throws -> String {
        guard let target = targets[id], target.available else { throw WorkIssue.authorization }
        let text = item.text
        let ticket = item.id
        let generation = Self.epoch(id, orca: target.orca != nil)
        var packet = WorkHandoff(item: item, pair: target.paired, route: target.orca, epoch: generation)
        if target.paired != nil || target.orca != nil { try packet.store(home) }
        try Task.checkCancellation()
        if let paired = target.paired {
            return try await paired.node.dispatch(
                text: text, run: paired.run, target: paired.recipient, ticket: ticket,
                scope: item.memoryScope ?? .init(mode: .off), attachments: item.attachmentIDs ?? [],
                authorized: { [weak self] in
                    self?.targets[id]?.paired?.alias == paired.alias && Self.epoch(id, orca: false) == generation
                })
        }
        return try await relay(target, text: text, ticket: ticket, observer:observer) { receipt in
            packet.receipt = receipt
            try packet.store(home)
        }
    }
    private func relay(_ target: Entry, text: String, ticket: UUID, now: Bool = false, observer:DesktopObservation? = nil, progress: ((WorkDelivery?) -> Void)? = nil, checkpoint: ((WorkDelivery) throws -> Void)?) async throws -> String {
        try Task.checkCancellation()
        let id = target.id
        let generation = Self.epoch(id, orca: target.orca != nil)
        let text = try await ModelInputHooks(.desktop, target.provider)?.apply(text) ?? text
        try Task.checkCancellation()
        guard targets[id]?.available == true, Self.epoch(id, orca: target.orca != nil) == generation
        else { throw WorkIssue.authorization }
        if let channel=target.channel {
            return try await channel.send(text,observer:observer,progress:progress) { [weak self] in
                self?.targets[id]?.channel === channel && Self.epoch(id,orca:false) == generation
            }
        }
        let key = "JVR-" + ticket.uuidString
        // The final standalone nonce prevents using another turn's answer.
        let message = text + "\n[Jarvis \(key)] End the final reply with a separate line containing exactly \(key)."
        if let orca = target.orca {
            var rec = try await WorkBridge.deliver(message, to: orca, now:now)
            try Task.checkCancellation()
            try checkpoint?(rec)
            progress?(rec)
            while rec.waiting {
                try Task.checkCancellation()
                guard targets[id]?.orca == orca, OrcaConsent.allowed, Self.epoch(id, orca: true) == generation else {
                    throw WorkIssue.authorization
                }
                rec = try await WorkBridge.wait(rec,seconds:observer == nil ? 5 : 1)
                guard targets[id]?.orca == orca, OrcaConsent.allowed, Self.epoch(id,orca:true)==generation else {throw WorkIssue.authorization}
                if let observer,rec.waiting,!rec.detail.contains("queu"),
                   let rows=try? await WorkBridge.history(orca), !Task.isCancelled,OrcaConsent.allowed,
                   targets[id]?.orca==orca,Self.epoch(id,orca:true)==generation {
                    observer.orca(rows,key:key)
                }
                progress?(rec)
                if rec.waiting { try await Task.sleep(for: .seconds(1)) }
            }
            guard rec.success else { throw WorkIssue.noAnswer }
            for _ in 0..<4 {
                guard targets[id]?.orca == orca, Self.epoch(id, orca: true) == generation else {
                    throw WorkIssue.authorization
                }
                if let text = try await Self.answer(orca, token: key), targets[id]?.orca == orca, OrcaConsent.allowed,
                    Self.epoch(id, orca: true) == generation
                {
                    return text
                }
                try await Task.sleep(for: .seconds(1))
            }
            throw WorkIssue.noAnswer
        }
        guard let route = target.desktop else { throw WorkIssue.notInstalled }
        try route.acquireWindow()
        defer { route.releaseWindow() }
        try await route.deliver(message) { [weak self] in self?.targets[id]?.desktop?.id == route.id }
        let cursor = route.track(key)
        progress?(nil)
        while true {
            try await Task.sleep(for:.milliseconds(observer == nil ? 2000:650))
            guard targets[id]?.desktop?.id==route.id,Self.epoch(id,orca:false)==generation else { throw WorkIssue.authorization }
            guard !cursor.writing else { continue }
            if let answer = try route.response(cursor.key, preview:{ body in
                observer?.update(body,key:cursor.key,route:route,cursor:cursor)
            }) { return answer }
        }
    }
    static func answer(_ route: WorkRoute, token: String) async throws -> String? {
        let lines = try await WorkBridge.history(route)
        guard OrcaConsent.allowed,
            let index = lines.lastIndex(where: { $0.mine && $0.text.contains("[Jarvis \(token)]") })
        else { return nil }
        let answers = lines.dropFirst(index + 1).filter { !$0.mine }.compactMap { verified($0.text, token: token) }
        return answers.count == 1 ? answers[0] : nil
    }
    static func verified(_ text: String, token: String) -> String? {
        var lines = text.trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: "\n")
        guard lines.count > 1, lines.removeLast().trimmingCharacters(in: .whitespaces) == token else { return nil }
        let result = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        return result.isEmpty ? nil : result
    }
}

/// Uses a native accessibility control only if it exposes a stable conversation
/// path and an unambiguous writable composer. The title is presentation only.
@MainActor struct DesktopRoute: Identifiable {
    nonisolated let id: String
    let provider: WorkAgent
    let name: String
    let pid: pid_t
    let window: AXUIElement
    let content: AXUIElement
    let path: String
    // Some desktop builds expose the same document URL for every chat.
    // In that case bind the exact live composer and two transcript AX objects,
    // never a title, a non-unique URL or a provider-session guess.
    var anchor: WindowAnchor?
    var exposure: AXExposure?
    // An empty chat has no transcript yet. Tie the first send to the original
    // blank editor, then require its exact task marker in a real conversation.
    @MainActor final class FirstTurn {
        let editor: AXUIElement
        let nonce = UUID()
        var sent = false
        var pinned: DesktopRoute?
        init(_ editor: AXUIElement) { self.editor = editor }
    }
    var firstTurn: FirstTurn?
    private static func blankInput(_ root: AXUIElement, provider: WorkAgent, value: String? = nil) -> AXUIElement? {
        let nodes = walk(root,limit:3200)
        let fields = nodes.filter { string($0,"AXRole") == "AXTextArea" }
        guard nodes.count < 3200, fields.count == 1, let field = fields.first,
              let raw = attribute(field,"AXValue") as? String else { return nil }
        let classes = attribute(field,"AXDOMClassList") as? [String] ?? []
        let url = attribute(root,"AXURL") as? URL
        let ag = provider.rawValue == "antigravity"
        if ag {
            guard let url, ["127.0.0.1","localhost","antigravity.google.com"].contains(url.host ?? ""),
                  ["","/"].contains(url.path), ["Message input","消息输入"].contains(string(field,"AXDescription")),
                  !nodes.contains(where:{ string($0,"AXDescription") == "Conversation turns" }) else { return nil }
        } else {
            guard classes.contains("ProseMirror") else { return nil }
            if provider.rawValue == "claude" {
                guard url?.path == "/epitaxy", ["Prompt","提示"].contains(string(field,"AXTitle")),
                      nodes.contains(where: { string($0,"AXRole") == "AXHeading" &&
                         ["New session","新建会话","新会话"].contains(string($0,"AXTitle")) })
                else { return nil }
            } else if !["随心输入","Ask anything","Message Codex","Ask Codex","Ask ChatGPT"].contains(string(field,"AXTitle")) { return nil }
        }
        let blank = emptyDraft(raw,classes:classes,antigravity:ag)
        guard value.map({ raw == $0 || (provider == .claude && raw == $0 + "\n") || (ag && blank) }) ?? blank else { return nil }
        for node in nodes where string(node,"AXRole") == "AXHeading" {
            let title = string(node,"AXTitle")
            if (provider.rawValue == "codex" && (attribute(node,"AXDOMClassList") as? [String] ?? []).contains("sr-only"))
                || ["You said","ChatGPT said","Codex said","你说","ChatGPT 说","Codex 说"].contains(where:title.hasPrefix) { return nil }
        }
        return field
    }
    private static var opening = false
    private static var navigating = Set<pid_t>()
    private static var reservations = [pid_t:UUID]()
    enum NewChatIssue: Error { case busy, draft, restoredDraft, unavailable, ambiguous, unconfirmed, folder }
    @MainActor final class Cursor {
        let owner:String
        let ticket:String
        var key:String
        var writing = false
        init(_ owner:String,_ ticket:String) { self.owner = owner; self.ticket = ticket; self.key = ticket }
    }
    private static var cursors = [pid_t:Cursor]()
    func track(_ ticket:String) -> Cursor {
        let cursor = Cursor(id,ticket)
        Self.cursors[pid] = cursor
        return cursor
    }
    static func isNewChat(_ label:String) -> Bool {
        ["新聊天", "新建聊天", "New chat", "New Chat", "New Thread", "New thread"].contains(label)
    }
    static func blocksNavigation(_ label:String) -> Bool {
        ["Stop","停止","停止生成","Stop generating","Stop response","Steer","引导","Queue","排队",
         "Cancel turn","Cancel (⌃C)","Interrupt","Stop Claude","中止","停止回答","Stop answering","Guide"].contains(label)
            || ["移除", "删除附件", "Remove ", "Cancel upload"].contains(where:label.hasPrefix)
    }
    private static func editorPage(_ window: AXUIElement, _ provider: WorkAgent) throws -> AXUIElement {
        let roots = walk(window,limit:130).filter {
            guard string($0,"AXRole")=="AXWebArea" else{return false}
            let url=attribute($0,"AXURL") as? URL
            if provider == .claude {
                return url?.scheme=="app" && url?.host=="localhost" &&
                    (url?.path=="/epitaxy" || url?.path.hasPrefix("/epitaxy/")==true)
            }
            return provider != .antigravity || url?.host != nil
        }
        guard roots.count == 1, let root = roots.first,
              (attribute(window,"AXSheets") as? [AXUIElement] ?? []).isEmpty else { throw NewChatIssue.unavailable }
        return root
    }
    /// One native application, one existing window. The only permitted navigation
    /// action targets the in-page New Chat button. Never use the window menu,
    /// a global shortcut, a second process or an automatic navigation retry.
    static func fresh(_ provider: WorkAgent) async throws -> Self {
        guard ["codex","antigravity","claude"].contains(provider.rawValue), AXIsProcessTrusted() else { throw WorkIssue.authorization }
        guard !opening else { throw NewChatIssue.busy }
        opening = true
        defer { opening = false }
        let instances = NSRunningApplication.runningApplications(withBundleIdentifier:provider.applicationIdentifier)
        guard instances.count <= 1 else { throw NewChatIssue.ambiguous }
        let running: NSRunningApplication
        if let instance = instances.first {
            running = instance
            instance.activate(options:[])
        } else {
            guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier:provider.applicationIdentifier)
            else { throw WorkIssue.notInstalled }
            let config = NSWorkspace.OpenConfiguration()
            config.createsNewApplicationInstance = false
            running = try await NSWorkspace.shared.openApplication(at:url,configuration:config)
        }
        let pid = running.processIdentifier
        guard running.bundleIdentifier == provider.applicationIdentifier else { throw WorkIssue.authorization }
        guard !navigating.contains(pid) else { throw NewChatIssue.busy }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app,0.5)
        let held = active[pid]?.value ?? AXExposure.request(pid)
        if let held { active[pid] = WeakExposure(held) }
        func onlyWindow() throws -> AXUIElement? {
            let hits = (attribute(app,"AXWindows") as? [AXUIElement] ?? []).filter {
                string($0,"AXSubrole") == "AXStandardWindow"
            }
            guard hits.count <= 1 else { throw NewChatIssue.ambiguous }
            return hits.first
        }
        var original: AXUIElement?
        var pressed = false
        let deadline = ContinuousClock.now + .seconds(8)
        // Give an activating Electron app time to mount its web view. Once a
        // page is mounted, avoid rescanning a long transcript on every poll.
        try await Task.sleep(for:.milliseconds(350))
        while ContinuousClock.now < deadline {
            try await Task.sleep(for:.milliseconds(140))
            guard let window = try onlyWindow() else { continue }
            if let original, !CFEqual(window,original) { throw NewChatIssue.ambiguous }
            original = window
            guard let content = try? editorPage(window,provider) else { continue }
            if pressed,provider.rawValue != "codex",let url = attribute(content,"AXURL") as? URL,
               !["","/","/epitaxy"].contains(url.path) {continue}
            var nodes = [content], fields = [AXUIElement](), index = 0
            while index < nodes.count {
                if index >= 6200 || (index.isMultiple(of:32) && ContinuousClock.now >= deadline) {throw NewChatIssue.unavailable}
                let node = nodes[index]
                index += 1
                let role = string(node,"AXRole")
                if role == "AXTextArea" {fields.append(node);continue}
                if role == "AXButton" {
                    let desc = string(node,"AXDescription")
                    if blocksNavigation(desc) || blocksNavigation(string(node,"AXTitle")) {throw NewChatIssue.busy}
                }
                if ["AXStaticText","AXImage","AXLink","AXButton","AXHeading","AXMenuItem"].contains(role) {continue}
                nodes += attribute(node,"AXChildren") as? [AXUIElement] ?? []
            }
            if fields.count > 1 {throw NewChatIssue.ambiguous}
            guard let field = fields.first else {continue}
            let classes = attribute(field,"AXDOMClassList") as? [String] ?? []
            let ag = provider.rawValue == "antigravity"
            guard ag ? ["Message input","消息输入"].contains(string(field,"AXDescription")) : classes.contains("ProseMirror"),
                  let value = attribute(field,"AXValue") as? String else { throw NewChatIssue.unavailable }
            // A desktop client can restore a separate draft only after switching to New Chat.
            // Preserve it, and tell the caller which composer needs attention.
            guard emptyDraft(value,classes:classes,antigravity:ag),
                  !ag || !walk(field,limit:90).contains(where:{
                      string($0,"AXRole") == "AXStaticText" && !string($0,"AXValue").isEmpty })
                  else { throw pressed ? NewChatIssue.restoredDraft : NewChatIssue.draft }
            var enclosing = field
            for _ in 0..<6 {
                guard let obj = attribute(enclosing,"AXParent"), CFGetTypeID(obj) == AXUIElementGetTypeID() else { break }
                enclosing = obj as! AXUIElement
                // Flat web views put Steer and attachment controls alongside
                // the editor directly under the web area. Inspect that level too.
                let controls = CFEqual(enclosing,content)
                    ? (attribute(content,"AXChildren") as? [AXUIElement] ?? [])
                    : walk(enclosing,limit:160)
                if controls.contains(where: {
                    guard string($0,"AXRole") == "AXButton" else { return false }
                    let control = $0
                    let labels = [string(control,"AXDescription"),string(control,"AXTitle")]
                    return labels.contains { label in
                        blocksNavigation(label) || (["Send","发送","发送消息","Send message"].contains(label)
                            && attribute(control,"AXEnabled") as? Bool == true)
                    }
                }) { throw NewChatIssue.busy }
                if CFEqual(enclosing,content) { break }
            }
            let url = attribute(content,"AXURL") as? URL
            let mayBeBlank = !((url?.path.hasPrefix("/c/") == true && ag) ||
                (url?.path.hasPrefix("/epitaxy/") == true && provider.rawValue == "claude"))
            if mayBeBlank, let input = blankInput(content,provider:provider) {
                if provider.rawValue == "claude", nodes.contains(where: {
                    ["Choose another folder","选择其他文件夹","Folder: Folder not found"].contains(string($0,"AXTitle"))
                }) { throw NewChatIssue.folder }
                if let prior = reservations[pid], let existing = cached[pid]?.value,
                   existing.nonce == prior, CFEqual(input,existing.editor), !existing.sent {
                    return try reserve(provider,pid,window,content,held,existing)
                }
                let first = FirstTurn(input)
                let route = try reserve(provider,pid,window,content,held,first)
                reservations[pid] = first.nonce
                cached[pid] = WeakTurn(first)
                return route
            }
            guard !pressed else { continue }
            let buttons: [AXUIElement]
            if provider.rawValue == "claude" {
                guard (attribute(content,"AXURL") as? URL)?.path.hasPrefix("/epitaxy/") == true,
                      let menu = attribute(app,"AXMenuBar"), CFGetTypeID(menu) == AXUIElementGetTypeID() else {
                    throw NewChatIssue.unavailable
                }
                buttons = walk(menu as! AXUIElement,limit:2600).filter {
                    string($0,"AXRole") == "AXMenuItem" && string($0,"AXMenuItemCmdChar").uppercased() == "N" &&
                    ["New Session","新建会话","新会话"].contains(string($0,"AXTitle")) && attribute($0,"AXEnabled") as? Bool == true
                }
            } else if ag {
                buttons = nodes.filter {
                    string($0,"AXRole") == "AXLink" && ["New Conversation","新建对话"].contains(string($0,"AXDescription")) &&
                    (attribute($0,"AXURL") as? URL)?.path == "/"
                }
            } else {
                buttons = nodes.filter {
                    string($0,"AXRole") == "AXButton" && attribute($0,"AXEnabled") as? Bool != false &&
                        (isNewChat(string($0,"AXDescription")) || isNewChat(string($0,"AXTitle")))
                }
            }
            guard buttons.count == 1, let action = buttons.first,
                  let current = try onlyWindow(), CFEqual(window,current),
                  attribute(field,"AXValue") as? String == value,
                  running.isActive, !navigating.contains(pid) else { throw NewChatIssue.unavailable }
            try Task.checkCancellation()
            pressed = true
            guard AXUIElementPerformAction(action,"AXPress" as CFString) == .success else { throw NewChatIssue.unconfirmed }
        }
        throw pressed ? NewChatIssue.unconfirmed : NewChatIssue.unavailable
    }
    private final class WeakTurn {
        weak var value: FirstTurn?
        init(_ entry:FirstTurn) { value = entry }
    }
    private static var cached = [pid_t:WeakTurn]()
    private static func reserve(_ provider: WorkAgent,_ pid: pid_t,_ window: AXUIElement,_ content: AXUIElement,
                                _ held: AXExposure?,_ first:FirstTurn) throws -> Self {
        let path = "new/" + first.nonce.uuidString
        let route = Self(id:"jarvis_session_id:" + String(WorkLaunch.digest([path]).prefix(32)),
                         provider:provider,name:provider.title,pid:pid,window:window,content:content,
                         path:path,exposure:held,firstTurn:first)
        guard CFEqual(try route.composer(),first.editor), try route.sendButton(for:first.editor) == nil
        else { throw NewChatIssue.busy }
        return route
    }
    private func stillHere() -> Bool {
        if let firstTurn { return firstTurn.pinned == nil && !firstTurn.sent }
        return anchor?.valid() ?? (Self.locator(content) == path)
    }
    func usable() -> Bool {
        if let pinned = firstTurn?.pinned { return pinned.usable() }
        if let firstTurn, !firstTurn.sent {
            guard let field = Self.blankInput(content,provider:provider), CFEqual(field,firstTurn.editor) else { return false }
        }
        return (try? composer()) != nil
    }
    // Electron exposes its web tree lazily. Keep the opt-in alive only for
    // the picker or an explicitly linked window. Never toggle system TCC.
    final class AXExposure {
        let app: AXUIElement
        private init(_ app: AXUIElement) { self.app = app }
        deinit { AXUIElementSetAttributeValue(app, "AXManualAccessibility" as CFString, kCFBooleanFalse) }
        @MainActor static func request(_ pid: pid_t) -> AXExposure? {
            let root = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(root, 0.4)
            guard DesktopRoute.attribute(root, "AXManualAccessibility") as? Bool == false,
                AXUIElementSetAttributeValue(root, "AXManualAccessibility" as CFString, kCFBooleanTrue) == .success
            else { return nil }
            return AXExposure(root)
        }
    }
    private final class WeakExposure {
        weak var value: AXExposure?
        init(_ value: AXExposure) { self.value = value }
    }
    private static var active = [pid_t: WeakExposure]()
    static func inspect(_ agent: WorkAgent) async -> [Self] {
        guard AXIsProcessTrusted() else { return [] }
        var retained = [AXExposure]()
        for app in NSRunningApplication.runningApplications(withBundleIdentifier: agent.applicationIdentifier) {
            let pid = app.processIdentifier
            if let current = active[pid]?.value {
                retained.append(current)
                continue
            }
            let root = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(root, 0.4)
            let windows = attribute(root, "AXWindows") as? [AXUIElement] ?? []
            if windows.isEmpty
                || windows.contains(where: { window in
                    walk(window, limit: 130).contains(where: { string($0, "AXRole") == "AXWebArea" })
                })
            {
                continue
            }
            if let entry = AXExposure.request(pid) {
                retained.append(entry)
                active[pid] = WeakExposure(entry)
            }
        }
        defer { withExtendedLifetime(retained) {} }
        for _ in 0..<(retained.isEmpty ? 1 : 10) {
            if Task.isCancelled { return [] }
            let values = scan(agent)
            if !values.isEmpty || retained.isEmpty { return values }
            try? await Task.sleep(for: .milliseconds(500))
        }
        return scan(agent)
    }
    @MainActor final class WindowAnchor {
        private(set) var input: AXUIElement
        let conversation: AXUIElement
        let first: AXUIElement
        let second: AXUIElement
        private var marker: String?
        init(input: AXUIElement, conversation: AXUIElement, first: AXUIElement, second: AXUIElement) {
            self.input = input
            self.conversation = conversation
            self.first = first
            self.second = second
        }
        // Codex virtualizes older turns when appending a message. A marker seen
        // inside this exact transcript can replace the two evicted text nodes.
        // Never search another window, the sidebar, the draft or a chat title.
        func confirm(_ nonce: String) {
            guard nonce.hasPrefix("[Jarvis JVR-"), nonce.hasSuffix("]"),
                  UUID(uuidString:String(nonce.dropFirst("[Jarvis JVR-".count).dropLast())) != nil
            else { return }
            marker = nonce
        }
        func valid() -> Bool {
            let nodes = DesktopRoute.walk(conversation, limit: 500)
            if nodes.contains(where:{ CFEqual($0, first) }) && nodes.contains(where:{ CFEqual($0, second) }) { return true }
            return containsMarker()
        }
        func matchesComposer(_ field: AXUIElement, in area: AXUIElement) -> Bool {
            if CFEqual(input,field) { return true }
            // The editor itself is remounted when Codex accepts a steer.
            // Require the live transcript, its receipt and the only related editor.
            guard marker != nil, let candidate = DesktopRoute.pinned(area),
                  CFEqual(candidate.conversation,conversation), CFEqual(field,candidate.input),
                  containsMarker() else { return false }
            input = field
            return true
        }
        private func containsMarker() -> Bool {
            guard let marker else { return false }
            var stack = [conversation], count = 0
            while let node = stack.popLast(), count < 8000 {
                count += 1
                let role = DesktopRoute.string(node,"AXRole")
                if role == "AXTextArea" || role == "AXTextField" { continue }
                if role == "AXStaticText" {
                    if DesktopRoute.string(node,"AXValue").contains(marker) { return true }
                } else {
                    stack.append(contentsOf: DesktopRoute.attribute(node,"AXChildren") as? [AXUIElement] ?? [])
                }
            }
            return false
        }
    }
    static func pinned(_ area: AXUIElement) -> WindowAnchor? {
        let inputs = walk(area, limit: 4200).filter { string($0, "AXRole") == "AXTextArea" }
        guard inputs.count == 1, let input = inputs.first else { return nil }
        // Claude Code places an Activity panel BETWEEN the transcript and
        // prompt. Never use its counters (or navigation headings) as a session.
        let logs = walk(area, limit: 4200).filter {
            string($0, "AXRole") == "AXGroup" &&
                ["Chat messages", "聊天消息"].contains(string($0, "AXDescription"))
        }
        if !logs.isEmpty {
            guard logs.count == 1, let log = logs.first else { return nil }
            let messages = walk(log, limit: 500).filter {
                string($0, "AXRole") == "AXGroup" &&
                string($0, "AXDescription").range(of: #"^(Message |消息 ?)\d+$"#, options: .regularExpression) != nil
            }
            guard messages.count >= 2 else { return nil }
            return WindowAnchor(input: input, conversation: log, first: messages[0], second: messages[1])
        }
        var node = input
        for _ in 0..<12 {
            guard let obj = attribute(node, "AXParent"), CFGetTypeID(obj) == AXUIElementGetTypeID() else { break }
            let parent = obj as! AXUIElement
            if CFEqual(parent, area) { break }
            let children = attribute(parent, "AXChildren") as? [AXUIElement] ?? []
            if let at = children.firstIndex(where: { CFEqual($0, node) }), at > 0 {
                for candidate in children[..<at].reversed() where string(candidate, "AXRole") == "AXGroup" {
                    let anchors = walk(candidate, limit: 500).filter { item in
                        guard string(item, "AXRole") == "AXStaticText", let p = attribute(item, "AXParent"),
                            CFGetTypeID(p) == AXUIElementGetTypeID() else { return false }
                        let parent = p as! AXUIElement
                        // WebKit returns an empty AXHelp where Chromium omits the attribute.
                        return string(parent, "AXRole") != "AXHeading" && string(parent, "AXHelp").isEmpty
                    }
                    if anchors.count >= 2 {
                        return WindowAnchor(
                            input: input, conversation: candidate, first: anchors[0], second: anchors[1])
                    }
                }
            }
            node = parent
        }
        return nil
    }
    static func attribute(_ node: AXUIElement, _ key: String) -> AnyObject? {
        var out: CFTypeRef?
        guard AXUIElementCopyAttributeValue(node, key as CFString, &out) == .success else { return nil }
        return out
    }
    static func string(_ node: AXUIElement, _ key: String) -> String {
        attribute(node, key) as? String ?? ""
    }
    static func walk(_ root: AXUIElement, limit: Int = 1600) -> [AXUIElement] {
        var nodes = [root]
        var cursor = 0
        while cursor < nodes.count && nodes.count < limit {
            let item = nodes[cursor]
            cursor += 1
            let children = attribute(item, "AXChildren") as? [AXUIElement] ?? []
            nodes.append(contentsOf: children.prefix(limit - nodes.count))
        }
        return nodes
    }
    static func locator(_ root: AXUIElement) -> String? {
        let raw = (attribute(root, "AXURL") as? URL)?.absoluteString ?? string(root, "AXDocument")
        if let u = URLComponents(string:raw), let host = u.host, ["localhost","127.0.0.1"].contains(host),
            let scheme = u.scheme, ["app","http","https"].contains(scheme),
            u.path.range(of:#"^/(?:c/|epitaxy/local_)[a-fA-F0-9-]{36}$"#, options:.regularExpression) != nil,
            UUID(uuidString:String(u.path.suffix(36))) != nil {
            return scheme + "://" + host + (u.port.map { ":" + String($0) } ?? "") + u.path
        }
        guard let u = URLComponents(string: raw), let scheme = u.scheme,
            ["codex", "app", "claude", "antigravity", "https", "vscode-file"].contains(scheme),
            u.path.range(
                of: #"/(local|threads?|conversations?|chat|code|sessions?|agent)/[a-zA-Z0-9_-]{8,}(/|$)"#,
                options: .regularExpression) != nil
        else { return nil }
        if scheme == "https" && !["claude.ai", "chatgpt.com", "antigravity.google.com"].contains(u.host ?? "") {
            return nil
        }
        return scheme + "://" + (u.host ?? "") + u.path
    }
    static func scan(_ agent: WorkAgent) -> [Self] {
        guard AXIsProcessTrusted() else { return [] }
        var found = [Self]()
        for running in NSRunningApplication.runningApplications(withBundleIdentifier: agent.applicationIdentifier) {
            let pid = running.processIdentifier
            let app = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(app, 0.4)
            for window in attribute(app, "AXWindows") as? [AXUIElement] ?? [] {
                guard string(window, "AXSubrole") == "AXStandardWindow" else { continue }
                let tree = walk(window, limit: 130)
                let areas = tree.filter {
                    ["AXWindow", "AXWebArea", "AXDocument"].contains(string($0, "AXRole")) && locator($0) != nil
                }
                let area: AXUIElement
                let path: String
                var pin: WindowAnchor?
                if let route = areas.last, Set(areas.compactMap(locator)).count == 1, let key = locator(route) {
                    area = route
                    path = key
                } else {
                    let web = tree.filter { string($0, "AXRole") == "AXWebArea" }
                    let candidates = web.compactMap { root in pinned(root).map { (root, $0) } }
                    guard let (root, captured) = candidates.last,
                        candidates.allSatisfy({
                            CFEqual($0.1.input, captured.input) && CFEqual($0.1.conversation, captured.conversation)
                        })
                    else { continue }
                    if web.count > 1 {
                        let all = walk(window, limit: 12000)
                        let inputs = all.filter { string($0, "AXRole") == "AXTextArea" }
                        guard all.count < 12000, inputs.count == 1, CFEqual(inputs[0], captured.input) else {
                            continue
                        }
                    }
                    pin = captured
                    area = root
                    path =
                        "live/" + String(CFHash(captured.input)) + "/" + String(CFHash(captured.first)) + "/"
                        + String(CFHash(captured.second))
                }
                let name = string(window, "AXTitle")
                let alias = WorkLaunch.digest([agent.rawValue, String(pid), path])
                let route = Self(
                    id: "jarvis_session_id:" + String(alias.prefix(32)), provider: agent, name: name,
                    pid: pid, window: window, content: area, path: path, anchor: pin, exposure: active[pid]?.value)
                if (try? route.composer()) != nil { found.append(route) }
            }
        }
        return found.filter { hit in found.count(where: { $0.id == hit.id }) == 1 }
    }
    func check() throws {
        guard AXIsProcessTrusted(),
            NSRunningApplication(processIdentifier: pid)?.bundleIdentifier == provider.applicationIdentifier,
            stillHere(),
            (Self.attribute(window, "AXSheets") as? [AXUIElement] ?? []).isEmpty,
            Self.walk(window, limit: 130).contains(where: { CFEqual($0, content) })
        else { throw WorkIssue.authorization }
    }
    func composer() throws -> AXUIElement {
        try check()
        let fields = Self.walk(content, limit: 4200).filter { node in
            guard Self.string(node, "AXRole") == "AXTextArea", Self.attribute(node, "AXEnabled") as? Bool != false
            else { return false }
            var writable = DarwinBoolean(false)
            return AXUIElementIsAttributeSettable(node, "AXValue" as CFString, &writable) == .success
                && writable.boolValue
        }
        guard fields.count == 1, let field = fields.first, anchor.map({ $0.matchesComposer(field,in:content) }) ?? true,
            firstTurn.map({ CFEqual($0.editor, field) }) ?? true else {
            throw WorkIssue.notInstalled
        }
        return field
    }
    // Limit the search to the composer's own subtree. Wrapped Electron and
    // native scroll views often put the send button above the direct parent.
    private func sendButton(for input: AXUIElement, guiding: Bool = false) throws -> AXUIElement? {
        var node = input
        for _ in 0..<6 {
            guard let obj = Self.attribute(node, "AXParent"), CFGetTypeID(obj) == AXUIElementGetTypeID() else {
                break
            }
            node = obj as! AXUIElement
            let controls = Self.walk(node, limit: 160).filter { Self.string($0, "AXRole") == "AXButton" }
            let matches = controls.filter { control in
                let labels = ["Send", "发送", "发送消息", "Send message", "Send prompt", "发送提示"] +
                    (guiding ? ["Queue","Queue message","排队","加入队列","Steer","引导","Send now","立即发送"] : [])
                return labels.contains(Self.string(control,"AXDescription")) || labels.contains(Self.string(control,"AXTitle"))
            }
            if !guiding && controls.contains(where: {
                Self.blocksNavigation(Self.string($0, "AXDescription")) || Self.blocksNavigation(Self.string($0, "AXTitle"))
            }) || matches.count > 1 {
                throw WorkIssue.failed
            }
            if let button = matches.first {
                return Self.attribute(button, "AXEnabled") as? Bool == true ? button : nil
            }
            if CFEqual(node, content) || CFEqual(node, window)
                || ["AXWebArea", "AXWindow"].contains(Self.string(node, "AXRole"))
            {
                break
            }
        }
        return nil
    }

    // An empty Electron ProseMirror paragraph contains one placeholder line break.
    static func emptyDraft(_ draft: String, classes: [String], antigravity: Bool = false) -> Bool {
        draft.isEmpty || (draft == "\n" && (classes.contains("ProseMirror") || antigravity))
    }

    var needsPaste: Bool { provider.rawValue == "antigravity" }

    // Lexical can expose a stale AXValue while its child paragraphs hold the
    // actual draft. Require the visible children to match before pressing Send.
    private func editor(_ input: AXUIElement, matches value: String) -> Bool {
        guard let raw = Self.attribute(input, "AXValue") as? String else { return false }
        let blank = Self.emptyDraft(raw, classes: Self.attribute(input, "AXDOMClassList") as? [String] ?? [],
                                    antigravity: needsPaste)
        guard needsPaste else {
            return value.isEmpty ? blank : (raw == value || (provider == .claude && raw == value+"\n"))
        }
        let nodes = Self.walk(input, limit: 1024)
        guard nodes.count < 1024, !nodes.contains(where: {
            ["AXImage", "AXLink", "AXButton"].contains(Self.string($0, "AXRole"))
        }) else { return false }
        let lines = nodes.filter { Self.string($0, "AXRole") == "AXStaticText" }.map { Self.string($0, "AXValue") }
        if value.isEmpty { return blank && lines.allSatisfy(\.isEmpty) }
        return (raw == value || blank) && (lines.joined(separator: "\n") == value || (raw == value && lines.isEmpty))
    }

    // Antigravity's editor acknowledges AXValue writes and discards them.
    // Use the app's own Edit > Paste action, never a global keystroke.
    private func paste(_ message: String, input: AXUIElement, guiding: Bool = false, authorized: @MainActor () -> Bool) async throws {
        let root = AXUIElementCreateApplication(pid)
        guard let menu = Self.attribute(root, "AXMenuBar"), CFGetTypeID(menu) == AXUIElementGetTypeID() else {
            throw WorkIssue.notInstalled
        }
        let actions = Self.walk(menu as! AXUIElement, limit: 1300).filter {
            Self.string($0, "AXRole") == "AXMenuItem" &&
            ["Paste", "粘贴", "貼上"].contains(Self.string($0, "AXTitle")) &&
            Self.string($0, "AXMenuItemCmdChar").lowercased() == "v" &&
            (Self.attribute($0, "AXMenuItemCmdModifiers") as? Int ?? 0) == 0
        }
        guard actions.count == 1, let paste = actions.first,
            let running = NSRunningApplication(processIdentifier: pid), running.isActive || running.activate(),
            AXUIElementSetAttributeValue(input, "AXFocused" as CFString, kCFBooleanTrue) == .success
        else { throw WorkIssue.authorization }
        try await Task.sleep(for: .milliseconds(200))
        func ready() throws -> Bool {
            guard authorized(), running.isActive, CFEqual(try composer(), input),
                let current = Self.attribute(root, "AXFocusedUIElement"), CFGetTypeID(current) == AXUIElementGetTypeID(),
                CFEqual(current, input)
            else { return false }
            guard editor(input, matches: "") else { return false }
            return try sendButton(for: input, guiding:guiding) == nil
        }
        guard try ready() else { throw WorkIssue.authorization }
        let board = NSPasteboard.general
        let before = board.changeCount
        var saved = [NSPasteboardItem]()
        var available = 16 * 1024 * 1024
        guard let items = board.pasteboardItems, items.count <= 32 else { throw WorkIssue.authorization }
        for item in items {
            let copy = NSPasteboardItem()
            guard !item.types.isEmpty, !item.types.contains(where: {
                let name = $0.rawValue.lowercased()
                return ["concealed", "transient", "password", "secret", "promise"].contains(where: name.contains)
            }) else { throw WorkIssue.authorization }
            for type in item.types {
                guard let bytes = item.data(forType: type), bytes.count <= available, copy.setData(bytes, forType: type)
                else { throw WorkIssue.authorization }
                available -= bytes.count
            }
            saved.append(copy)
        }
        let text = NSPasteboardItem()
        guard text.setString(message, forType: .string),
            text.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.TransientType")),
            try ready(), board.changeCount == before else { throw WorkIssue.authorization }
        var ours = board.prepareForNewContents(with: .currentHostOnly)
        defer {
            // Never overwrite a newer user copy, including on cancellation.
            if board.changeCount == ours {
                board.prepareForNewContents(with: .currentHostOnly)
                if !saved.isEmpty { board.writeObjects(saved) }
            }
        }
        guard board.writeObjects([text]) else { throw WorkIssue.failed }
        ours = board.changeCount
        guard try ready(), board.changeCount == ours, AXUIElementPerformAction(paste,"AXPress" as CFString) == .success
        else { throw WorkIssue.authorization }
        for _ in 0..<20 {
            try? await Task.sleep(for: .milliseconds(40))
            if editor(input, matches: message) || board.changeCount != ours { break }
        }
    }

    func acquireWindow() throws {
        guard !Self.opening, Self.navigating.insert(pid).inserted else { throw NewChatIssue.busy }
    }
    func releaseWindow() { Self.cursors.removeValue(forKey:pid); Self.navigating.remove(pid) }
    // A guide has its own reply marker. Never treat the older, concurrently finishing
    // answer as the result of the amended request.
    func guide(_ text:String, ticket:UUID, authorized:@MainActor () -> Bool) async throws -> Bool {
        guard let cursor = Self.cursors[pid],cursor.owner == id,cursor.ticket == "JVR-" + ticket.uuidString,
              !cursor.writing, authorized(), !text.isEmpty, text.utf8.count <= 30000 else {throw WorkIssue.authorization}
        cursor.writing = true
        defer { cursor.writing = false }
        let key = "JVR-" + UUID().uuidString
        let message = text + "\n[Jarvis \(key)] Continue the current task with this change. Replace the old marker. End your answer with exactly \(key) on a separate line."
        let current:Self
        if let pinned = firstTurn?.pinned { current = pinned }
        else if firstTurn != nil {
            guard let live = Self.scan(provider).first(where:{ $0.pid == pid && CFEqual(window,$0.window) }) else {throw WorkIssue.noAnswer}
            current = live
        } else { current = self }
        let field = try current.composer()
        let app = AXUIElementCreateApplication(pid)
        guard let running = NSRunningApplication(processIdentifier:pid), running.isActive || running.activate() else {throw WorkIssue.authorization}
        func valid() -> Bool {
            authorized() && !Task.isCancelled && Self.cursors[pid] === cursor && current.stillHere() &&
                !running.isTerminated && running.isActive
        }
        func ownsTurn() -> Bool {
            let nodes = Self.walk(current.anchor?.conversation ?? current.content,limit:8000)
            guard nodes.count < 8000 else {return false}
            // Only the last user message may carry the current marker.
            var last = false
            var stack = [current.anchor?.conversation ?? current.content], count = 0
            while let n = stack.popLast(), count < 8000 {
                count += 1
                let role = Self.string(n,"AXRole")
                if role == "AXTextArea" {continue}
                if role == "AXHeading" {
                    let label = Self.string(n,"AXTitle")
                    if ["You said","你说"].contains(where:label.hasPrefix) {last = false}
                }
                if role == "AXStaticText" {
                    let value = Self.string(n,"AXValue")
                    if value.contains("[Jarvis JVR-") { last = value.contains("[Jarvis " + cursor.key + "]") }
                } else { stack.append(contentsOf:(Self.attribute(n,"AXChildren") as? [AXUIElement] ?? []).reversed()) }
            }
            return last && count < 8000
        }
        try await Task.sleep(for:.milliseconds(160))
        guard valid(), current.editor(field,matches:""),ownsTurn(),try current.response(cursor.key) == nil else {throw WorkIssue.noAnswer}
        // The first message was sent from a blank composer. Its new transcript
        // may only have become available to scan just before this steer.
        if provider.rawValue == "codex" { current.anchor?.confirm("[Jarvis " + cursor.key + "]") }
        if needsPaste { try await current.paste(message,input:field,guiding:true,authorized:valid) }
        else if AXUIElementSetAttributeValue(field,"AXValue" as CFString,message as CFString) != .success {throw WorkIssue.failed}
        var submitted = false
        defer {
            if !submitted, current.stillHere(), current.editor(field,matches:message) {
                AXUIElementSetAttributeValue(field,"AXValue" as CFString,"" as CFString)
            }
        }
        for _ in 0..<14 {
            try await Task.sleep(for:.milliseconds(85))
            guard valid(), CFEqual(try current.composer(),field) else { throw WorkIssue.authorization }
            guard current.editor(field,matches:message), let button = try current.sendButton(for:field,guiding:true) else {continue}
            guard ownsTurn(), valid(), current.editor(field,matches:message) else {throw WorkIssue.authorization}
            let label = [Self.string(button,"AXTitle"),Self.string(button,"AXDescription")]
            if needsPaste {
                // Antigravity's native Send Immediately command is Option-Return.
                // Address both events to the validated pid, never a global keypress.
                guard let focused = Self.attribute(app,"AXFocusedUIElement"), CFEqual(focused,field),
                      let down = CGEvent(keyboardEventSource:nil,virtualKey:36,keyDown:true),
                      let up = CGEvent(keyboardEventSource:nil,virtualKey:36,keyDown:false) else {throw WorkIssue.authorization}
                down.flags = .maskAlternate
                up.flags = .maskAlternate
                down.postToPid(pid)
                up.postToPid(pid)
            } else {
                guard AXUIElementPerformAction(button,"AXPress" as CFString) == .success else {throw WorkIssue.failed}
            }
            submitted = true
            cursor.key = key
            var accelerated = needsPaste || label.contains(where:{ ["Steer","引导","Send now","立即发送"].contains($0) })
            for _ in 0..<16 {
                try await Task.sleep(for:.milliseconds(125))
                guard authorized(), Self.cursors[pid] === cursor, !running.isTerminated else {throw WorkIssue.authorization}
                // After the single submit, a remount or loss of focus must
                // never trigger a resend. Wait for a bound view before promotion.
                guard valid() else { continue }
                let page = Self.walk(current.content,limit:8000)
                let markers = page.filter { Self.string($0,"AXRole") == "AXStaticText" && Self.string($0,"AXValue").contains("[Jarvis " + key + "]") }
                guard !markers.isEmpty, let liveField = try? current.composer(),
                      current.editor(liveField,matches:"") else {continue}
                if provider.rawValue == "codex" { current.anchor?.confirm("[Jarvis " + key + "]") }
                if accelerated {return true}
                // Promote only the queue item containing our fresh marker, never another user's draft.
                var parent = markers[0]
                for _ in 0..<6 {
                    guard let value = Self.attribute(parent,"AXParent"),CFGetTypeID(value) == AXUIElementGetTypeID() else {break}
                    parent = value as! AXUIElement
                    if CFEqual(parent,current.content) {break}
                    let children = Self.walk(parent,limit:75)
                    if children.count >= 75 || children.contains(where:{ Self.string($0,"AXRole") == "AXTextArea" }) {break}
                    let actions = children.filter { item in
                        Self.string(item,"AXRole") == "AXButton" && ["Send now","Steer","Steer now","Send immediately","立即发送","引导","立即引导"].contains(where: {
                            $0 == Self.string(item,"AXDescription") || $0 == Self.string(item,"AXTitle")
                        })
                    }
                    if actions.count == 1, valid(), AXUIElementPerformAction(actions[0],"AXPress" as CFString) == .success {
                        accelerated = true
                        break
                    }
                }
                if accelerated {return true}
            }
            // Admission is distinct from immediate execution. Keep waiting for the new receipt.
            return false
        }
        throw WorkIssue.noAnswer
    }
    func deliver(_ message: String, authorized: @MainActor () -> Bool = { true }) async throws {
        guard authorized() else { throw WorkIssue.authorization }
        if let pinned = firstTurn?.pinned { return try await pinned.deliver(message, authorized:authorized) }
        let input = try composer()
        if firstTurn != nil {
            guard let blank = Self.blankInput(content,provider:provider), CFEqual(input,blank) else { throw WorkIssue.authorization }
        }
        guard !message.isEmpty, editor(input, matches: "") else { throw WorkIssue.authorization }
        let initialSend = try sendButton(for: input)
        if (needsPaste || anchor != nil || firstTurn != nil) && initialSend != nil { throw WorkIssue.authorization }
        if needsPaste || provider == .claude {
            try await paste(message, input: input, authorized: authorized)
        } else if AXUIElementSetAttributeValue(input, "AXValue" as CFString, message as CFString) != .success {
            throw WorkIssue.authorization
        }
        var accepted = false
        defer {
            if !accepted, stillHere(), editor(input, matches: message)
            {
                AXUIElementSetAttributeValue(input, "AXValue" as CFString, "" as CFString)
            }
        }
        var selected: AXUIElement?
        // AXValue updates are asynchronous in Electron. Never press while the
        // editor still contains its placeholder or an intermediate DOM value.
        for _ in 0..<12 {
            try await Task.sleep(for: .milliseconds(90))
            try Task.checkCancellation()
            try check()
            guard editor(input, matches: message) else { continue }
            if let send = try sendButton(for: input) {
                selected = send
                break
            }
        }
        guard let send = selected, CFEqual(try composer(), input), let current = try sendButton(for: input),
            CFEqual(send, current), editor(input, matches: message)
        else { throw WorkIssue.noAnswer }
        try check()
        try Task.checkCancellation()
        if firstTurn != nil {
            guard let field = Self.blankInput(content,provider:provider,value:message), CFEqual(field,input) else { throw WorkIssue.authorization }
        }
        // Electron may enable its button just before the command handler is ready.
        // Require a stable draft, issue one action, then verify the transcript.
        try await Task.sleep(for:.milliseconds(240))
        guard authorized(),CFEqual(try composer(),input),editor(input,matches:message),
              let latest = try sendButton(for:input),CFEqual(send,latest) else {throw WorkIssue.authorization}
        if firstTurn != nil {
            guard let blank = Self.blankInput(content,provider:provider,value:message), CFEqual(blank,input) else {throw WorkIssue.authorization}
        }
        guard AXUIElementPerformAction(send,"AXPress" as CFString) == .success else { throw WorkIssue.noAnswer }
        accepted = true
        firstTurn?.sent = true
        if let begin = message.range(of:"[Jarvis JVR-",options:.backwards),
           let separator = message[begin.upperBound...].firstIndex(of:"]") {
            let nonce = String(message[begin.lowerBound...separator])
            for _ in 0..<32 {
                try await Task.sleep(for:.milliseconds(180))
                guard authorized(),NSRunningApplication(processIdentifier:pid)?.bundleIdentifier == provider.applicationIdentifier else {
                    throw WorkIssue.authorization
                }
                var stack = [window],visited = 0
                while let node = stack.popLast(),visited < 10000 {
                    visited += 1
                    let role = Self.string(node,"AXRole")
                    if role == "AXTextArea" || role == "AXTextField" {continue}
                    if role == "AXStaticText" {
                        if Self.string(node,"AXValue").contains(nonce) {
                            if provider.rawValue == "codex" { anchor?.confirm(nonce) }
                            return
                        }
                    } else {
                        stack.append(contentsOf:Self.attribute(node,"AXChildren") as? [AXUIElement] ?? [])
                    }
                }
            }
            // A draft is not delivery. Leave it visible for inspection and never press twice.
            throw WorkIssue.noAnswer
        }
    }
    static func interfaceLine(_ raw:String) -> Bool {
        let text=raw.trimmingCharacters(in:.whitespacesAndNewlines)
        if ["just now","working","thinking","thinking…","thinking...","刚刚","思考中","正在思考"].contains(text.lowercased()){return true}
        return text.hasPrefix("Conversation: ") || text.hasPrefix("Ask anything, @ to mention")
            || text.range(of:#"^\d+[smh] ago$"#,options:.regularExpression) != nil
    }
    static func finishedAgentReply(_ body: [String], key: String) -> String? {
        let reply = body.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        if let result = NativeDestinations.verified(reply, token: key) { return result }
        guard reply.hasSuffix(" " + key) else { return nil }
        let result = reply.dropLast(key.count + 1).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !result.isEmpty && !result.contains(key) else { return nil }
        return result
    }
    static func visiblePart(_ text:String, key:String) -> String {
        var result=text.trimmingCharacters(in:.whitespacesAndNewlines)
        // The ticket can itself arrive in several chunks.
        if let tail=result.split(whereSeparator:{$0.isWhitespace}).last,
           key.hasPrefix(tail),tail.count>=1 {
            result=String(result.dropLast(tail.count)).trimmingCharacters(in:.whitespacesAndNewlines)
        }
        return result.replacingOccurrences(of:key,with:"").trimmingCharacters(in:.whitespacesAndNewlines)
    }
    func response(_ key: String, preview:((String)->Void)? = nil) throws -> String? {
        if let firstTurn {
            if let route = firstTurn.pinned { return try route.response(key,preview:preview) }
            guard firstTurn.sent, let app = NSRunningApplication(processIdentifier:pid),
                  app.bundleIdentifier == provider.applicationIdentifier else { throw WorkIssue.authorization }
            let windows = Self.attribute(AXUIElementCreateApplication(pid),"AXWindows") as? [AXUIElement] ?? []
            if windows.isEmpty && !app.isActive { return nil }
            guard windows.contains(where:{ CFEqual($0,window) }) else { throw WorkIssue.authorization }
            if let route = Self.scan(provider).first(where: { $0.pid == pid && CFEqual($0.window,window) }) {
                var anchored=false
                let result = try route.response(key,preview:{ value in anchored=true;preview?(value) })
                if result != nil || anchored {
                    if provider.rawValue == "codex" { route.anchor?.confirm("[Jarvis " + key + "]") }
                    firstTurn.pinned=route
                }
                return result
            }
            // The first question may replace the only composer before scan can bind it.
            // Require the original window and the exact new nonce. Never commit an
            // unbound final answer or search another chat for a replacement.
            guard provider.rawValue=="codex",Self.walk(window,limit:130).contains(where:{CFEqual($0,content)}) else{return nil}
            _ = try readTranscript(key,preview:preview,unbound:true)
            return nil
        }
        try check()
        return try readTranscript(key,preview:preview,unbound:false)
    }
    private func readTranscript(_ key:String,preview:((String)->Void)?,unbound:Bool) throws -> String? {
        // Traverse in document order so nested paragraphs stay with their turn.
        var pending = [anchor?.conversation ?? content]
        var visited = 0
        var started = false
        var assistantTurn = false
        var body = [String]()
        while let element = pending.popLast(), visited < 12000 {
            visited += 1
            let role = Self.string(element, "AXRole")
            if ["AXButton","AXTextField","AXTextArea","AXRadioButton","AXRadioGroup","AXToolbar","AXMenu","AXSheet","AXPopUpButton"].contains(role) {continue}
            if role == "AXHeading" {
                let classes = Self.attribute(element, "AXDOMClassList") as? [String] ?? []
                let title = Self.string(element, "AXTitle")
                // Skip duplicated accessibility labels. Start after the assistant
                // heading, excluding the user's timestamp and action labels.
                if classes.contains("sr-only") || (provider.rawValue == "claude"
                    && (title.hasPrefix("Claude responded:") || title.hasPrefix("You said:"))) {
                    if started {
                        if title.hasPrefix("You said") || title.hasPrefix("你说") { return nil }
                        if title.hasPrefix("Agent said") || title.hasPrefix("智能体说") || title.hasPrefix("Codex said") ||
                            title.hasPrefix("Claude responded") || title.hasPrefix("Claude 回复") || title.hasPrefix("助手说") {
                            assistantTurn = true
                            body.removeAll()
                        }
                    }
                    continue
                }
            }
            // Antigravity collapses Markdown soft breaks into a space.
            // Accept this form only after the agent role and its completed
            // Response actions group. Never apply it to queued tasks or prose.
            if needsPaste && started && assistantTurn && role == "AXGroup"
                && ["Response actions", "回复操作"].contains(Self.string(element, "AXDescription"))
            {
                try check()
                return Self.finishedAgentReply(body, key: key)
            }
            if role == "AXStaticText" {
                let value = Self.string(element, "AXValue")
                if value.contains("[Jarvis \(key)]") {
                    started = true
                    assistantTurn = false
                    body = []
                    continue
                }
                guard started else { continue }
                if value.contains("[Jarvis JVR-") { return nil }
                let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                if !needsPaste && (trimmed == key || trimmed.hasSuffix("\n" + key)) {
                    if unbound {return nil}
                    body.append(value)
                    try check()
                    return NativeDestinations.verified(body.joined(separator: "\n"), token: key)
                }
                if !assistantTurn,body.isEmpty,trimmed.range(of:#"^\d{1,2}:\d{2}(?:\s?[AP]M)?$"#,options:.regularExpression) != nil {continue}
                if !trimmed.isEmpty { body.append(value) }
            } else {
                let children = Self.attribute(element, "AXChildren") as? [AXUIElement] ?? []
                pending.append(contentsOf: children.prefix(12000 - visited).reversed())
            }
        }
        if started,pending.isEmpty,let preview {
            if !unbound {try check()}
            if body.contains(where:{["Turn interrupted","You stopped this response","已手动停止","已中断","请求已取消"].contains($0)}) {
                throw CancellationError()
            }
            // A desktop accessibility tree includes timestamps and footer controls
            // after the user prompt. Wait for the actual assistant role.
            let answer = assistantTurn ? body.filter{!Self.interfaceLine($0)} : []
            preview(Self.visiblePart(answer.joined(separator:"\n"),key:key))
        }
        return nil
    }
}

struct NativeTargetPicker: View {
    @EnvironmentObject var app: JarvisStore
    @Environment(\.deskDismiss) var dismiss
    @ObservedObject var targets = NativeDestinations.shared
    @State private var routes = [DesktopRoute]()
    @State private var checked = false
    @State private var inspection: UUID?
    @State private var agent = WorkAgent.codex
    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            HStack {
                Text(app.t("桌面会话直投", "Desktop conversations")).deskFont(.title3.bold())
                Spacer()
                DeskPanelClose(app.t("关闭", "Close"), shortcut: nil) { dismiss() }
            }
            Text(
                app.t(
                    "只连接你选定的原窗口。允许首页向它发送任务并取回带回执的回复。外部应用无法检索 Jarvis 记忆。",
                    "Only selected original windows are eligible for Home dispatch. No memory access is granted.")
            )
            .foregroundStyle(.secondary)
            if agent == .antigravity {
                Text(app.t(
                    "投递时将切换到 Antigravity，临时使用本机剪贴板粘贴任务。剪贴板管理工具可能记录内容。已有草稿时不会发送。",
                    "Delivery activates Antigravity and temporarily uses the local clipboard. Clipboard managers may retain the task. Existing drafts block delivery."
                )).deskFont(.callout).foregroundStyle(.secondary)
            }
            HStack {
                DeskPicker("", selection: $agent) {
                    ForEach(WorkAgent.allCases.filter { $0 != .dsh }) { p in Text(p.title).tag(p) }
                }.labelsHidden().onChange(of: agent) { _, _ in
                    routes = []
                    inspection = nil
                    checked = false
                }
                Button(app.t("检查窗口", "Check windows")) {
                    if AXIsProcessTrusted() {
                        inspection = UUID()
                        checked = false
                    } else {
                        _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
                    }
                }.disabled(inspection != nil)
                if inspection != nil { ProgressView().controlSize(.small) }
            }.task(id: inspection) {
                guard let request = inspection else { return }
                let results = await DesktopRoute.inspect(agent)
                guard request == inspection, !Task.isCancelled else { return }
                routes = results
                checked = true
                inspection = nil
            }
            if !AXIsProcessTrusted() {
                Text(app.t("原生窗口投递需要系统辅助功能授权。", "System Accessibility permission is required."))
            } else if checked && routes.isEmpty {
                Text(
                    app.t(
                        "未找到同时提供稳定会话地址和唯一输入框的原窗口。无法直投。",
                        "No original window exposes a stable session and a unique composer. Direct delivery unavailable."
                    )
                )
                .foregroundStyle(.orange)
            }
            ForEach(routes) { entry in
                Button(
                    entry.name + " · " + String(entry.id.suffix(6))
                        + (entry.anchor == nil ? "" : app.t(" · 仅当前窗口", " · Live window only"))
                ) { targets.bind(entry) }
            }
            Divider()
            ForEach(targets.enabled) { entry in
                HStack {
                    Text(entry.name)
                    Spacer()
                    Button(app.t("断开", "Disconnect")) { targets.forget(entry.id) }
                }
            }
            Spacer()
        }.padding(DeskSurfaceStyle.contentInset).sheetBounds(width: 540, height: 410)
    }
}

extension DesktopRoute {
    static func reopenClaude(_ native:String) async throws -> Self {
        guard native.hasPrefix("local_"),UUID(uuidString:String(native.dropFirst(6))) != nil,
              AXIsProcessTrusted() else{throw WorkIssue.authorization}
        let instances=NSRunningApplication.runningApplications(withBundleIdentifier:WorkAgent.claude.applicationIdentifier)
        guard instances.count==1,let app=instances.first else{throw WorkIssue.notInstalled}
        if let target=await inspect(.claude).first(where:{$0.path.hasSuffix("/epitaxy/"+native)}) {return target}
        let pid=app.processIdentifier
        let root=AXUIElementCreateApplication(pid)
        let windows=attribute(root,"AXWindows") as? [AXUIElement] ?? []
        let main=windows.filter{string($0,"AXSubrole")=="AXStandardWindow"}
        guard main.count==1,let window=main.first else{throw WorkIssue.authorization}
        let nodes=walk(window,limit:5000)
        guard !nodes.contains(where:{string($0,"AXRole")=="AXButton" && blocksNavigation(string($0,"AXTitle"))}) else{throw NewChatIssue.busy}
        var links=nodes.filter {
            guard string($0,"AXRole")=="AXLink",let url=attribute($0,"AXURL") as? URL else{return false}
            return url.scheme=="app" && url.host=="localhost" && url.path=="/epitaxy/"+native
        }
        if links.isEmpty {
            let listed=try await DesktopCatalog.list(.claude)
            guard let row=listed.first(where:{$0.native==native}), !row.title.isEmpty,
                listed.filter({$0.title==row.title}).count==1 else{throw WorkIssue.authorization}
            links=nodes.filter {
                string($0,"AXRole")=="AXLink" &&
                [string($0,"AXDescription"),string($0,"AXTitle")].contains(row.title)
            }
        }
        guard links.count==1,!Task.isCancelled,AXUIElementPerformAction(links[0],"AXPress" as CFString) == .success else {
            throw WorkIssue.authorization
        }
        for _ in 0..<15 {
            try await Task.sleep(for:.milliseconds(180))
            if let target=await inspect(.claude).first(where:{$0.pid==pid && $0.path.hasSuffix("/epitaxy/"+native)}) {return target}
        }
        throw WorkIssue.noAnswer
    }
}
