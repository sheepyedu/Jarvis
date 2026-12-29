import AppKit
import SwiftUI
import UserNotifications

/// The command-line assistant, previews and test fixtures must never request
/// permission. The native client is installed only by the macOS application.
@MainActor
final class DreamNotifications: NSObject, ObservableObject {
    enum Access { case unknown, ask, denied, allowed, unavailable }

    struct Client {
        var install: (UNUserNotificationCenterDelegate) -> Void
        var access: () async -> Access
        var request: () async throws -> Bool
        var send: (UNNotificationRequest) async throws -> Void
        var activate: () -> Void
        var wallClock: (() -> Date)? = nil
        var remove: ((String) -> Void)? = nil
        var mobile: (@MainActor (String, UNNotificationContent, String) -> Void)? = nil

        @MainActor static var native: Client {
            // Accessing .current() in an unbundled tool can abort the process.
            guard Bundle.main.bundleURL.pathExtension == "app", Bundle.main.bundleIdentifier != nil else {
                return Client(
                    install: { _ in }, access: { .unavailable }, request: { false },
                    send: { _ in throw CocoaError(.featureUnsupported) }, activate: {})
            }
            let center = UNUserNotificationCenter.current()
            return Client(
                install: { center.delegate = $0 },
                access: {
                    switch await center.notificationSettings().authorizationStatus {
                    case .notDetermined: return .ask
                    case .denied: return .denied
                    case .authorized, .provisional: return .allowed
                    @unknown default: return .unavailable
                    }
                },
                request: { try await center.requestAuthorization(options: [.alert]) },
                send: { try await center.add($0) },
                activate: {
                    NSApp.activate(ignoringOtherApps: true)
                    if let window = NSApp.windows.first(where: { $0.canBecomeMain }) {
                        if window.isMiniaturized { window.deminiaturize(nil) }
                        window.makeKeyAndOrderFront(nil)
                    }
                },
                wallClock: { Date() }, remove: { key in
                    center.removePendingNotificationRequests(withIdentifiers:[key])
                    center.removeDeliveredNotifications(withIdentifiers:[key])
                }, mobile: { kind, note, route in
                    // The gateway queues encrypted posts per paired device without blocking delivery.
                    MobileGateway.shared.notifyMobile(kind: kind, title: note.title, body: note.body, route: route)
                })
        }
    }

    private struct Delivery: Codable {
        let token: String
        let message: String
        let sent: Date
        var keys: [String]? = nil
        var quietUntil: Date? = nil
        var featured: UUID? = nil
        var suggestion: String? = nil
        var allowNight: Bool? = nil
        var coveredIDs: [String]? = nil
    }
    /// Keep only the last decision, even across restarts. No suggestion or task text is recorded.
    struct NoticeCheck: Codable {
        let at: Date
        let reason: Reason
        enum Reason: String, Codable {
            case inactive, disabled, quietHours, limited, nothingNew, denied, failed, sent
        }
        func label(_ en: Bool) -> String {
            switch reason {
            case .inactive: en ? "No recent activity" : "近期未检测到操作"
            case .disabled: en ? "Notifications are off" : "应用通知已关闭"
            case .quietHours: en ? "Quiet hours" : "处于免打扰时段"
            case .limited: en ? "Reminder frequency limit" : "尚在提醒间隔内或已达当日上限"
            case .nothingNew: en ? "No eligible reminders" : "没有符合条件的新提醒"
            case .denied: en ? "Notification access unavailable" : "系统通知权限不可用"
            case .failed: en ? "Submission failed" : "通知提交失败"
            case .sent: en ? "Submitted to macOS" : "已提交给 macOS"
            }
        }
    }
    private static let checkKey = "jarvis.dream.notifications.lastCheck.v1"
    @Published private(set) var lastCheck: NoticeCheck?
    private func record(_ reason: NoticeCheck.Reason, at: Date) {
        let check=NoticeCheck(at:at,reason:reason)
        lastCheck=check
        defaults.set(try? JSONEncoder().encode(check),forKey:Self.checkKey)
    }
    private static let preference = "jarvis.dream.notifications.enabled.v1"
    private static let detailKey = "jarvis.dream.notifications.details.v1"
    private static let history = "jarvis.dream.notifications.history.v1"
    #if JARVIS_SANDBOX
    static let shared = DreamNotifications(client: SandboxRuntime.shared.notificationClient(), defaults: .standard)
    #else
    static let shared = DreamNotifications(client: .native, defaults: .standard)
    #endif
    private let client: Client
    private let defaults: UserDefaults
    private let calendar: Calendar
    private weak var app: JarvisStore?
    private var queuedOpen: String?
    private var revealDesk: (() -> Void)?
    private var canNavigate: () -> Bool = { true }
    @Published private(set) var showsDetails: Bool
    private var deliveries: [Delivery]
    private var sending = false
    private var installed = false
    @Published private(set) var access: Access = .unknown
    @Published private(set) var requesting = false
    @Published private(set) var failed = false
    @Published private(set) var optedOut: Bool

    init(client: Client, defaults: UserDefaults, calendar: Calendar = .autoupdatingCurrent) {
        self.client = client
        self.defaults = defaults
        self.calendar = calendar
        deferredDaytimeIDs = Set((defaults.stringArray(forKey: Self.deferredKey) ?? []).prefix(180))
        lastCheck = defaults.data(forKey:Self.checkKey).flatMap { try? JSONDecoder().decode(NoticeCheck.self,from:$0) }
        optedOut = defaults.object(forKey: Self.preference) as? Bool == false
        // Users of the original hidden-preview setting keep that promise on upgrade.
        let existing = defaults.object(forKey: Self.preference) != nil || defaults.data(forKey: Self.history) != nil
        let selection = defaults.object(forKey: Self.detailKey) as? Bool ?? !existing
        showsDetails = selection
        if defaults.object(forKey: Self.detailKey) == nil {
            // Only migrate once. The first successful delivery also creates a history.
            defaults.set(selection, forKey: Self.detailKey)
        }
        deliveries =
            defaults.data(forKey: Self.history)
            .flatMap { try? JSONDecoder().decode([Delivery].self, from: $0) } ?? []
        super.init()
    }

    func install() {
        guard !installed else { return }
        installed = true
        client.install(self)
    }

    func attach(app: JarvisStore, reveal: (() -> Void)? = nil) {
        attach(app: app, canNavigate: { true }, reveal: reveal)
    }

    func attach(app: JarvisStore, canNavigate: @escaping () -> Bool, reveal: (() -> Void)?) {
        self.canNavigate = canNavigate
        install()
        revealDesk = reveal
        self.app = app
        ReplyInbox.shared.restore(app.home)
        if let token = queuedOpen { open(token: token) }
    }

    func refresh() async {
        access = await client.access()
    }

    /// Called solely from the visible permission button. Neither attach nor
    /// background delivery calls this, including on a fresh installation.
    func requestFromSettings() async {
        guard !requesting else { return }
        requesting = true
        defer { requesting = false }
        failed = false
        await refresh()
        if access == .ask {
            do { _ = try await client.request() } catch { failed = true }
            await refresh()
        }
        if access == .allowed { setEnabled(true) }
    }

    func setDetails(_ value: Bool) {
        showsDetails = value
        defaults.set(value, forKey: Self.detailKey)
    }

    func setEnabled(_ enabled: Bool) {
        if enabled { setDetails(showsDetails) }
        if !enabled { deferredDaytimeIDs.removeAll() }
        optedOut = !enabled
        defaults.set(enabled, forKey: Self.preference)
    }

    static let dailyLimit = 12
    static let attentionIntervalSeconds: TimeInterval = 1800
    static let messageIntervalSeconds: TimeInterval = 1800

    nonisolated static func isDaytime(_ now: Date, calendar: Calendar = .autoupdatingCurrent) -> Bool {
        (8..<22).contains(calendar.component(.hour, from: now))
    }

    var deliveredMessageIDs: Set<String> {
        Set(deliveries.flatMap { [$0.message] + ($0.coveredIDs ?? []) })
    }

    // A morning catch-up can use the slot just before the new 08:00 pass finishes.
    // Only retry explicitly delayed cards, never every historical daytime message.
    private static let deferredKey = "jarvis.dream.notifications.deferred.v1"
    private(set) var deferredDaytimeIDs = Set<String>() {
        didSet {
            guard oldValue != deferredDaytimeIDs else { return }
            defaults.set(Array(deferredDaytimeIDs), forKey: Self.deferredKey)
        }
    }
    private func deferDaytime(_ id: String, at time: Date) {
        guard !optedOut, daytime(time), deferredDaytimeIDs.count < 180 else { return }
        deferredDaytimeIDs.insert(id)
    }
    func pruneDeferred(_ digests: [DreamAttention], at now: Date) {
        guard !deferredDaytimeIDs.isEmpty else { return }
        let current = digests.filter {
            $0.read == nil && $0.dismissedAt == nil && !$0.replay && calendar.isDate($0.at, inSameDayAs: now)
        }
        deferredDaytimeIDs.formIntersection(current.map(\.id))
    }
    func canCatchUp(at time: Date) -> Bool {
        guard !optedOut, !sending, daytime(time) else { return false }
        return deliveries.allSatisfy { time.timeIntervalSince($0.sent) >= Self.attentionIntervalSeconds }
            && deliveries.count(where: { calendar.isDate($0.sent, inSameDayAs: time) }) < Self.dailyLimit
    }

    private func daytime(_ now: Date) -> Bool {
        Self.isDaytime(now, calendar: calendar)
    }

    // Notification Center keeps a copy of rendered text. Never copy evidence,
    // attachments, links, local paths or identifiers into the preview.
    private static func preview(_ value: String, limit: Int) -> String? {
        let clean = MemoryTools.excerpt(value)
        guard !clean.isEmpty, clean != "[redacted]", clean != "…",
            clean.range(of: #"(?i)(?:/Users/|/private/|[A-Z]:\\|令牌|动态码|安全码|助记词|一次性密|one.time (?:code|pin)|\b\d{6,}\b|\b[\da-f]{8}-(?:[\da-f]{4}-){3}[\da-f]{12}\b)"#,
                        options: .regularExpression) == nil
        else { return nil }
        return clean.count > limit ? String(clean.prefix(limit - 1)) + "…" : clean
    }

    private func content(for items: [DreamAttention.Reminder], notes: [DreamMessage], now: Date) -> UNMutableNotificationContent {
        let en = app?.english ?? JarvisLanguage.english
        let result = UNMutableNotificationContent()
        result.title = "Jarvis"
        guard let task = items.first?.task else {
            result.body = en ? "Open Jarvis to view a new message." : "有一条新消息，打开 Jarvis 查看。"
            return result
        }
        result.body = en ? "Important or upcoming to-dos are ready to review." : "本次整理有重要或即将到期的待办，点击查看。"
        guard showsDetails, let title = Self.preview(task.displayAction, limit: 54) else { return result }
        result.title = title
        var detail = [String]()
        if let due = task.due {
            let format = DateFormatter()
            format.locale = Locale(identifier: en ? "en_US" : "zh_CN")
            format.calendar = calendar
            format.timeZone = calendar.timeZone
            let sameDay = calendar.isDate(due, inSameDayAs: now)
            format.dateFormat = sameDay ? (en ? "h:mm a" : "HH:mm") : (en ? "MMM d, h:mm a" : "M月d日 HH:mm")
            let when = (sameDay ? (en ? "today at " : "今天 ") : "") + format.string(from: due)
            detail.append(en ? "Due \(when)" : "\(when) 截止")
        } else {
            detail.append(en ? "New priority to-do" : "新增重要待办")
        }
        if items.count > 1 {
            detail.append(en ? "\(items.count - 1) more to review" : "另有 \(items.count - 1) 项需关注")
        }
        let note = notes.last { !$0.replay && $0.resolved == nil && $0.todo == task.id }
        let hint = note.flatMap { Self.preview($0.text, limit: 78) }
        if let hint, hint != title {
            result.subtitle = detail.joined(separator: " · ")
            result.body = hint
        } else {
            result.body = detail.joined(separator: " · ")
        }
        return result
    }

    func notifyAttention(
        _ focus: DreamAttention, app: JarvisStore, now: Date, lastInteraction: Date?,
        messages: [DreamMessage] = [], activity: ((Date) -> Bool)? = nil,
        stillUnread: ((String) -> Bool)? = nil
    ) async {
        let check = activity ?? { date in DreamActivity.active(at: date, lastInteraction: lastInteraction) }
        guard !focus.replay, focus.read == nil, focus.dismissedAt == nil, app.homeAccess == .full else { return }
        let candidate = client.wallClock?() ?? now
        guard !deliveredMessageIDs.contains(focus.id) else { return }
        if sending { deferDaytime(focus.id, at: candidate); return }
        let isNight = !daytime(candidate)
        // Daytime alerts deliver even if the user stepped away for 5+ minutes (macOS handles Lock Screen/Focus).
        // Nighttime alerts (22:00–08:00) deliver live only while the user is actively working;
        // otherwise they stay unread and catch up automatically after 08:00.
        if isNight && !check(candidate) {
            record(.quietHours, at: candidate)
            return
        }
        let seen = Set(deliveries.flatMap { $0.keys ?? [] })
        let notes = messages.filter { focus.notes.contains($0.id) && !$0.replay && $0.resolved == nil }
        // A suggestion can stand on its own. Only an opaque destination reaches
        // the notification, never a contact, transcript or private message body.
        func safeTodos() -> [JournalTodo] {
            let privateIDs = Set((app.assistantLibrary?.allRecords ?? []).filter { $0.isPrivate || $0.isFrozen }.map(\.id))
            let blocked = Set((app.desk.taskPairs ?? []).filter { privateIDs.contains($0.task) || $0.muted == true }.map(\.todo))
            return app.desk.todos.filter { $0.privateTaskID == nil && !blocked.contains($0.id) && !privateIDs.contains($0.id) }
        }
        let suggestion: (Date) -> String? = { date in
            guard app.homeAccess == .full else { return nil }
            guard self.daytime(date) || check(date) else { return nil }
            return notes.last { note in
                guard ["suggestion", "question"].contains(note.kind), !note.id.isEmpty,
                      !seen.contains("note-" + note.id), stillUnread?(note.id) != false else { return false }
                if let id = note.todo {
                    return safeTodos().contains { $0.id == id && $0.finished == nil &&
                        $0.proposedCompletion == nil && $0.privateTaskID == nil }
                }
                return true
            }?.id
        }
        await notify(id: focus.id, now: now, replay: false, notes: notes, allowNight: isNight,
                     coveredIDs: focus.coveredIDs, originByTodo: focus.originByTodo, suggestion: suggestion) { date in
            guard app.homeAccess == .full else { return [] }
            guard self.daytime(date) || check(date) else { return [] }
            return focus.reminders(safeTodos(), at: date, excluding: seen)
        }
    }

    func notify(id: String, now: Date, replay: Bool, notes: [DreamMessage] = [],
                allowNight: Bool = false, coveredIDs: [String]? = nil, originByTodo: [UUID: String]? = nil,
                suggestion: ((Date) -> String?)? = nil, eligible: ((Date) -> [DreamAttention.Reminder])? = nil) async {
        let candidate = client.wallClock?() ?? now
        let attention = eligible != nil
        guard !sending, !replay, !id.isEmpty, id.utf8.count <= 256,
            !id.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains),
            !deliveries.contains(where: { $0.message == id }) else {return}
        guard !optedOut else {record(.disabled,at:candidate);return}
        guard daytime(candidate) || allowNight else {record(.quietHours,at:candidate);return}
        let spacing = attention ? Self.attentionIntervalSeconds : Self.messageIntervalSeconds
        guard deliveries.allSatisfy({ candidate.timeIntervalSince($0.sent) >= spacing }),
            deliveries.count(where: { calendar.isDate($0.sent, inSameDayAs: candidate) }) < Self.dailyLimit
        else {
            if attention { deferDaytime(id, at: candidate) }
            record(.limited, at: candidate)
            return
        }
        guard eligible?(candidate).isEmpty != true || suggestion?(candidate) != nil
        else {record(.nothingNew,at:candidate);return}
        sending = true
        defer { sending = false }
        await refresh()
        let deliveryTime = client.wallClock?() ?? now
        guard !optedOut else {record(.disabled,at:deliveryTime);return}
        guard access == .allowed else {record(.denied,at:deliveryTime);return}
        guard (daytime(deliveryTime) || allowNight), calendar.isDate(candidate, inSameDayAs: deliveryTime)
        else {record(.quietHours,at:deliveryTime);return}
        // Re-read the task and its current deadline after the authorization await.
        let items = eligible?(deliveryTime) ?? []
        let noteID = items.isEmpty ? suggestion?(deliveryTime) : nil
        guard !attention || !items.isEmpty || noteID != nil else {record(.nothingNew,at:deliveryTime);return}
        var keys = Set(items.flatMap(\.keys))
        if let noteID { keys.insert("note-" + noteID) }
        let content = content(for: items, notes: notes, now: deliveryTime)
        let token = "jarvis.dream." + UUID().uuidString
        let request = UNNotificationRequest(identifier: token, content: content, trigger: nil)
        let previous = deliveries
        // Reserve the opaque token before dispatch so an immediate click routes
        // correctly even when the delegate callback races the completion.
        deliveries =
            Array(deliveries.suffix(89)) + [
                Delivery(
                    token: token, message: items.first.flatMap { originByTodo?[$0.task.id] } ?? id, sent: deliveryTime,
                    keys: attention ? keys.sorted() : nil,
                    quietUntil: nil, featured: items.first?.task.id,
                    suggestion: noteID, allowNight: allowNight ? true : nil, coveredIDs: coveredIDs)
            ]
        do {
            defaults.set(try JSONEncoder().encode(deliveries), forKey: Self.history)
            try await client.send(request)
            deferredDaytimeIDs.subtract(coveredIDs ?? [id])
            record(.sent,at:deliveryTime)
            failed = false
            if !optedOut { client.mobile?("dream_reminder", request.content, "dream") }
        } catch {
            record(.failed,at:deliveryTime)
            deliveries = previous
            defaults.set(try? JSONEncoder().encode(previous), forKey: Self.history)
            failed = true
        }
    }

    func notifyReady(_ app:JarvisStore) async {
        await refresh()
        guard !NSApp.isActive, !optedOut,access == .allowed,let id=app.firstDream?.runID else{return}
        let content=UNMutableNotificationContent()
        content.title=app.t("Jarvis 准备就绪","Jarvis is ready")
        content.body=app.t("首次整理完成，点击查看记忆。","First Dream is complete. Open your memories.")
        let request = UNNotificationRequest(identifier:"first."+id.uuidString,content:content,trigger:nil)
        guard (try? await client.send(request)) != nil, !optedOut else { return }
        client.mobile?("dream_reminder", request.content, "memory")
    }
    func completed(_ destination:ReplyDestination, turn:UUID) {
        guard let app, ReplyInbox.shared.complete(destination,turn) else{return}
        let foreground = NSApp?.isActive == true && NSApp?.isHidden != true &&
            NSApp?.windows.contains { $0.canBecomeMain && $0.isVisible && !$0.isMiniaturized } == true
        guard !foreground, !optedOut else{return}
        Task {
            await refresh()
            guard access == .allowed, !optedOut, ReplyInbox.shared.latest(destination)==turn else{return}
            let note=UNMutableNotificationContent()
            note.title=app.t("Jarvis · 回复已就绪","Jarvis · Reply ready")
            note.body=app.t("点击返回会话，查看完整回复。","Open the conversation to read the reply.")
            let request = UNNotificationRequest(identifier:"reply."+turn.uuidString,content:note,trigger:nil)
            guard (try? await client.send(request)) != nil, !optedOut,
                  [.work, .cli].contains(destination.kind), ReplyInbox.shared.latest(destination) == turn else { return }
            client.mobile?("work_done", request.content, "work/" + destination.id.uuidString)
        }
    }
    func question(_ id:UUID) async {
        guard let app,!optedOut else{return}
        await refresh()
        guard access == .allowed,!optedOut,AgentQuestions.shared.queue.contains(where:{$0.id==id}) else{return}
        let note=UNMutableNotificationContent()
        guard let agent=AgentQuestions.shared.queue.first(where:{$0.id==id})?.provider else{return}
        note.title="Jarvis · " + agent.title + app.t(" 等待回答"," needs input")
        note.body=app.t("点击查看问题并回复。","Open Jarvis to review the question and reply.")
        do {
            try await client.send(UNNotificationRequest(identifier:"input."+id.uuidString,content:note,trigger:nil))
            guard let pending = AgentQuestions.shared.queue.first(where: { $0.id == id }) else {
                dismissQuestion(id)
                return
            }
            if !optedOut, !pending.sending, [.work, .cli].contains(pending.destination.kind),
               pending.questions.contains(where: { !$0.secret && !$0.externalOnly }) {
                client.mobile?("work_question", note, "work/" + pending.destination.id.uuidString)
            }
        } catch {failed=true}
    }
    func dismissQuestion(_ id:UUID) { client.remove?("input."+id.uuidString) }
    func scheduleFinished(_ job:TodoSchedule,app:JarvisStore) async {
        let title=job.failed ? app.t("定时任务未完成","Scheduled task failed"):app.t("定时任务已完成","Scheduled task finished")
        app.flash(title)
        await refresh()
        guard access == .allowed, !optedOut else{return}
        let note=UNMutableNotificationContent()
        note.title=title
        note.body=app.t("打开待办查看结果。","Open To-dos to see the result.")
        try? await client.send(UNNotificationRequest(identifier:"schedule."+job.id.uuidString,content:note,trigger:nil))
    }
    func discardQueuedNavigation() { queuedOpen = nil }
    func resumeQueuedNavigation() {
        if let token = queuedOpen, app?.firstRunning == false { open(token: token) }
    }
    func open(token: String) {
        guard canNavigate() else {
            queuedOpen = nil
            revealDesk?()
            client.activate()
            return
        }
        if (token.hasPrefix("input.") || token.hasPrefix("reply.")), app?.firstRunning == true {
            queuedOpen = token
            return
        }
        if token.hasPrefix("schedule.") {
            guard let app else {queuedOpen=token;return}
            queuedOpen=nil
            app.planner.selected=UUID(uuidString:String(token.dropFirst(9)))
            app.planner.showScheduled=true
            app.section = .jarvis
            app.mode = .tasks
            revealDesk?()
            client.activate()
            return
        }
        if token.hasPrefix("input.") {
            guard let app else {queuedOpen=token;return}
            queuedOpen=nil
            revealDesk?()
            client.activate()
            guard let id=UUID(uuidString:String(token.dropFirst(6))),
                  let destination=AgentQuestions.shared.focus(id) else {
                app.flash(app.t("此问题已处理或已失效。","This question was answered or expired."))
                return
            }
            if !destination.reveal(in:app) {
                app.flash(app.t("原会话暂时不可用，仍可在弹窗中回答。","Conversation unavailable. You can still answer here."))
            }
            return
        }
        if token.hasPrefix("reply.") {
            guard let app else {queuedOpen=token;return}
            queuedOpen=nil
            revealDesk?()
            client.activate()
            guard let turn = UUID(uuidString:String(token.dropFirst(6))),
                  let row=ReplyInbox.shared.receipts.first(where:{$0.turn==turn}),
                  row.destination.reveal(in:app) else {
                app.flash(app.t("无法打开原会话。请核对会话与访问权限。","Conversation unavailable. Check the session and access."))
                return
            }
            return
        }
        if token.hasPrefix("first.") {
            guard let app else {queuedOpen=token;return}
            guard let id=app.firstDream?.runID,token=="first."+id.uuidString else{return}
            queuedOpen=nil;app.firstReady=false;app.navigate(.page(.memory));revealDesk?();client.activate();return
        }
        guard let target = deliveries.first(where: { $0.token == token }) else { return }
        guard let app else {
            queuedOpen = token
            return
        }
        queuedOpen = nil
        app.offerDream = false
        app.section = .jarvis
        app.mode = .dream
        app.dreamFeaturedTodo = target.featured
        app.dreamMessageID = target.suggestion ?? target.message
        revealDesk?()
        client.activate()
    }

    func presentation(token: String, now: Date) -> UNNotificationPresentationOptions {
        if !optedOut, token.hasPrefix("schedule.") {return [.banner,.list]}
        if !optedOut, token.hasPrefix("input."), AgentQuestions.shared.queue.contains(where:{"input."+$0.id.uuidString==token}) {
            return [.banner,.list]
        }
        guard !optedOut, let delivery = deliveries.first(where: { $0.token == token }),
              daytime(now) || delivery.allowNight == true else { return [] }
        return [.banner, .list]
    }
}

extension DreamNotifications: UNUserNotificationCenterDelegate {
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        await presentation(token: notification.request.identifier, now: Date())
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse
    ) async {
        guard response.actionIdentifier == UNNotificationDefaultActionIdentifier else { return }
        await open(token: response.notification.request.identifier)
    }
}

struct DreamNotificationSettings: View {
    let english: Bool
    @ObservedObject private var notifications = DreamNotifications.shared
    @Environment(\.scenePhase) private var phase
    private func t(_ zh: String, _ en: String) -> String { english ? en : zh }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            switch notifications.access {
            case .unknown:
                Text(t("正在检查通知权限…", "Checking notification access…"))
            case .ask:
                Button(t("允许 Jarvis 通知…", "Allow Jarvis notifications…")) {
                    Task { await notifications.requestFromSettings() }
                }.disabled(notifications.requesting)
            case .denied:
                Text(
                    t(
                        "系统通知已关闭。可在“系统设置 → 通知 → Jarvis”中允许。",
                        "To allow notifications, open System Settings → Notifications → Jarvis."))
            case .allowed:
                Toggle(
                    t("新消息通知", "New message notifications"),
                    isOn: Binding(get: { !notifications.optedOut }, set: { notifications.setEnabled($0) }))
            case .unavailable:
                Text(t("当前环境不支持系统通知。", "Notifications are unavailable here."))
            }
            if notifications.access == .ask || notifications.access == .allowed {
                Toggle(t("显示通知详情", "Show notification details"),
                       isOn: Binding(get: { notifications.showsDetails }, set: notifications.setDetails))
                    .accessibilityIdentifier("dream.alert.details")
                Text(notifications.showsDetails
                     ? t("通知会显示待办、截止时间和相关建议。锁屏预览由 macOS 控制。",
                         "Shows the task, deadline and relevant advice. macOS controls lock screen previews.")
                     : t("隐藏具体内容，点击通知后在 Jarvis 中查看。", "Open Jarvis from the notification to see details."))
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false, vertical:true)
            }
            Text(t("白天（08:00–22:00）正常提醒新建议、待回答问题和重要或临期待办；夜间仅在检测到你正在工作时即时提醒，未发出的夜间提醒会在次日 08:00 后自动补发。每天最多 12 次，至少间隔 30 分钟。",
                   "Delivers new suggestions, questions and priority or upcoming tasks during daytime (08:00–22:00). Nighttime alerts fire while you are actively working; missed overnight alerts catch up after 08:00. Up to 12 daily, at least 30 minutes apart."))
            .font(.caption).foregroundStyle(.secondary)
            if let check = notifications.lastCheck {
                Text(t("上次检查","Last check") + " · " + check.at.formatted(date:.abbreviated,time:.shortened) +
                     " · " + check.label(english))
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            }
            if notifications.failed {
                Text(t("无法发送系统通知，消息仍可在 Jarvis 中查看。", "Notifications failed. Messages remain available in Jarvis."))
                    .font(.caption).foregroundStyle(.orange)
            }
        }
        .task { await notifications.refresh() }
        .onChange(of: phase) { _, value in
            if value == .active { Task { await notifications.refresh() } }
        }
    }
}
