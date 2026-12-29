import SwiftUI

struct DreamDesk: View {
    @EnvironmentObject private var app: OddotStore
    @EnvironmentObject private var memories: MemoryStore
    @ObservedObject private var runtime = DreamRuntime.shared
    @State private var day = Calendar.current.startOfDay(for: Date())
    @State private var page = 0
    @State private var setup = false
    @State private var comparison = false
    @State private var recoveryNotice = ""
    @State private var showCalendar = false
    @State private var showArchive = false
    @State private var showcase: DreamShowcase?
    @State private var selectedMessage: DreamMessage?
    @State private var selectedFocus: DreamAttention?
    @State private var featuredTodo: UUID?
    @State private var pendingTodo: UUID?
    private struct SummaryRequest: Equatable {
        let day: Date
        let calendar: Calendar
        let revision: UInt64
    }
    @State private var summary: (request: SummaryRequest, value: DreamDaySummary)?
    @ObservedObject private var hub = ConnectorHub.shared
    @State private var text = ""
    private func t(_ zh: String, _ en: String) -> String { app.t(zh, en) }
    private var h: DreamHistory { runtime.history }
    private var unread: Int {
        h.messages.filter { $0.resolved == nil }.count
            + (h.attention ?? []).filter { $0.read == nil && $0.visible }.count
    }
    private var dayTitle: String {
        day.formatted(Date.FormatStyle().month(.wide).day().weekday(.wide).locale(app.locale))
    }
    private var status: String {
        if let choice = app.firstDream, choice.stage != .authorized { return t("尚未首次追溯", "First pass not started") }
        if runtime.paused { return t("已暂停", "Paused") }
        if runtime.running != nil, let progress = runtime.displayProgress {
            return progress.summaryText(app.english)
        }
        if h.retry != nil { return t("等待接续", "Waiting to resume") }
        if runtime.issue != nil { return t("需要处理", "Needs attention") }
        if app.homeAccess != .full { return t("需要完全访问", "Full access required") }
        if app.account?.signedIn != true { return t("等待登录", "Sign in") }
        if let progress = runtime.displayProgress { return progress.summaryText(app.english) }
        return h.intervalLabel(app.english)
    }
    private func issueLabel(_ code: String) -> String {
        if let problem = DreamInterruption(rawValue: code) { return problem.message(app.english) }
        switch code {
        case "hook_blocked": return ChatFailure.hookBlocked.message(app.english)
        case "authorization": return BriefingStore.Failure.authorization.text(app.english)
        case "attempt_limit": return BriefingStore.Failure.attemptLimit.text(app.english)
        case "content_restricted": return BriefingStore.Failure.restricted.text(app.english)
        case "task_changed": return BriefingStore.Failure.changed.text(app.english)
        case "provider_failed": return t("模型进程运行失败，进度已保留。", "The model process failed. Progress was saved.")
        case "already_running", "busy": return t("另一个整理任务正在执行。", "Another pass is running.")
        case "storage_error", "history_unreadable", "checkpoint_unavailable":
            return t("无法读取或保存整理进度，请检查磁盘空间和访问权限。", "Could not read or save progress. Check storage and access.")
        default: return t("本轮未完成，进度已保留。请检查账号、连接和可用空间。", "This pass did not finish. Check your account, connection and storage.")
        }
    }
    var body: some View {
        VStack(spacing: 17) {
            workspaceHeader
            navigation
            Group {
                switch page {
                case 1: DreamTimeline(history: h, day: $day)
                case 2: inbox
                case 3: audit
                default: overview
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .onAppear {
            showcase = DreamShowcase.load(app.home)
            day = app.dreamDay ?? Calendar.current.startOfDay(for: Date())
        }
        #if ODDOT_SANDBOX
        .onReceive(NotificationCenter.default.publisher(for: SandboxRuntime.dismissSheets)) { _ in
            pendingTodo = nil
            selectedFocus = nil
            selectedMessage = nil
            comparison = false
            showArchive = false
        }
        #endif
        .task(id: app.dreamMessageID) { await route() }
        .onChange(of: day) { _, new in app.dreamDay = new }
        .sheet(isPresented: $showArchive) {
            if let test = showcase {
                VStack(alignment: .leading, spacing: 16) {
                    HStack {
                        SheetHeading(t("回放档案", "Replay archive"), "archivebox", tone: Aizuri.accent)
                        Spacer()
                        Button(t("完成", "Done")) { showArchive = false }.keyboardShortcut(.defaultAction)
                    }
                    ScrollView {
                        testPanel(test)
                    }
                }.padding(22).sheetBounds(width: 690, height: 420).sheetTint(Aizuri.accent)
            }
        }
        .sheet(isPresented: $comparison) {
            if let test = showcase {
                DreamComparison(home: app.home, day: test.day, english: app.english)
            }
        }
        .sheet(item: $selectedMessage) { msg in reply(msg) }
        .sheet(
            item: $selectedFocus,
            onDismiss: {
                if let id = pendingTodo {
                    pendingTodo = nil
                    app.inspectTodo(id)
                }
            }
        ) { focus in
            DreamAttentionDetail(value: focus, history: h, featured: featuredTodo, complete: {
                runtime.markRead(focus.id, app: app, dismiss: true)
            }) { id in
                pendingTodo = id
                selectedFocus = nil
            }
        }
    }
    private func move(_ n: Int) { day = Calendar.current.date(byAdding: .day, value: n, to: day) ?? day }
    @MainActor private func route() async {
        guard let id = app.dreamMessageID else {
            await runtime.refreshForDisplay(app)
            return
        }
        setup = false
        showCalendar = false
        page = 2
        // Do not dismiss an in-progress edit or a reply to a different message.
        // Let the current sheet finish before presenting the tapped notification.
        while app.showSettings || app.showLogin || app.showSearch || app.editSidebar || app.editTodo != nil
                || showArchive || comparison || selectedMessage != nil {
            do { try await Task.sleep(for:.milliseconds(200)) } catch { return }
        }
        await runtime.refreshForDisplay(app)
        guard !Task.isCancelled, app.dreamMessageID == id else { return }
        let featured = app.dreamFeaturedTodo
        app.dreamFeaturedTodo = nil
        app.dreamMessageID = nil
        if let focus = h.attention?.first(where: { $0.id == id }) {
            openFocus(focus, featured: featured)
        } else if let message = h.messages.first(where: { $0.id == id }) {
            selectedFocus = nil
            selectedMessage = message
        } else {
            selectedFocus = nil
            app.flash(t("这条提醒已过期，已打开整理消息。", "That reminder has expired. Showing the Dreaming inbox."))
        }
    }
    private func attentionCard(_ focus: DreamAttention) -> some View {
        DreamAttentionCard(value: focus, complete: {
            runtime.markRead(focus.id, app:app, dismiss:true)
        }) { openFocus(focus) }
    }
    private func openFocus(_ value: DreamAttention, featured: UUID? = nil) {
        page = 2
        selectedMessage = nil
        featuredTodo = featured
        selectedFocus = value
        runtime.markRead(value.id, app: app)
    }
    private var requiresSetup: Bool { app.firstDream.map { $0.stage != .authorized } == true }
    private var resuming: Bool {
        h.retry != nil || runtime.issue == "attempt_limit" || runtime.issue == "authorization"
    }
    private var blocked: Bool {
        runtime.running != nil || app.memoryReadOnly
            || (!requiresSetup
                && (hub.lastRefresh == nil || hub.refreshing || app.homeAccess != .full
                    || (!resuming && app.account?.signedIn != true) || app.pending != nil))
    }
    private func startNow() {
        setup = false
        if requiresSetup {
            app.returnToFirstDream()
            return
        }
        guard !blocked else { return }
        day = Calendar.current.startOfDay(for: Date())
        runtime.runNow(app: app, memories: memories)
    }
    private var settings: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(t("整理与通知", "Schedule & notifications")).font(.headline)
            DreamIntervalPicker()
            Text(
                t(
                    "已授权来源导入新资料后自动整理。「立即整理」也会检查微信等导入来源中遗漏的旧记录。每天 21:30 归纳，22:00 生成复盘，周日和月末进行长期整理。",
                    "New imports from authorized sources trigger Dreaming. Run now also checks older imports, including WeChat. Daily synthesis starts at 21:30 and review at 22:00. Longer reviews run on Sundays and at month-end."
                )
            )
            .font(.callout).foregroundStyle(Aizuri.secondary).fixedSize(horizontal: false, vertical: true)
            Text(
                t(
                    "完全访问时，会将已启用来源的资料提交给登录的 Codex 处理。",
                    "With full access, selected source material is processed by the signed-in Codex account.")
            ).font(.caption).fixedSize(horizontal: false, vertical: true)
            if let error = runtime.issue {
                Text(issueLabel(error)).font(.caption).fixedSize(horizontal: false, vertical: true).foregroundStyle(Aizuri.warning)
            }
            HStack {
                Button(runtime.paused ? t("恢复整理", "Resume") : t("暂停整理", "Pause")) {
                    if runtime.paused { runtime.runNow(app: app, memories: memories) }
                    else { runtime.setPaused(true, app: app) }
                }
                Spacer()
                Button(resuming ? t("检查并继续", "Check & resume") : t("立即整理", "Run now")) {
                    setup = false
                    if app.firstDream.map({ $0.stage != .authorized }) == true {
                        app.returnToFirstDream()
                    } else {
                        runtime.runNow(app: app, memories: memories)
                    }
                }.disabled(
                    runtime.paused || runtime.running != nil || app.homeAccess != .full
                        || (!resuming && app.account?.signedIn != true) || app.pending != nil)
            }
            Divider()
            DreamNotificationSettings(english: app.english)
        }.padding(20).frame(width: 360)
    }
    private var workspaceHeader: some View {
        HStack(spacing: 10) {
            Image(systemName: "moon.stars.fill").symbolRenderingMode(.hierarchical)
                .foregroundStyle(Aizuri.accent).font(.system(size: 20))
            Text("Dreaming").font(.system(size: 22, weight: .semibold))
            if runtime.running != nil {
                ProgressView().controlSize(.small)
            } else if !runtime.paused && (runtime.issue != nil || app.account?.signedIn != true || app.homeAccess != .full) {
                Image(systemName: "exclamationmark.triangle").font(.caption).foregroundStyle(Aizuri.warning)
                    .accessibilityHidden(true)
            }
            Text(status).font(.callout).foregroundStyle(Aizuri.secondary).lineLimit(1).help(status)
            Spacer(minLength: 6)
            DreamStartControl(
                next: runtime.nextTrigger, disabled: blocked, paused: runtime.paused, running: runtime.running != nil,
                setup: requiresSetup, start: startNow)
            if let test = showcase {
                Menu {
                    Button(t("回放验收与审计", "Replay & audit")) { showArchive = true }
                    Button(t("定位到回放日", "Go to replay date")) {
                        day = test.day
                        page = 0
                    }
                    if FileManager.default.fileExists(
                        atPath: DreamComparisonData.file(home: app.home, day: test.day).path)
                    {
                        Button(t("历史追溯实验对比", "Past experiments")) { comparison = true }
                    }
                } label: {
                    Image(systemName: "archivebox").frame(width: 24, height: 24)
                }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .help(t("回放档案", "Replay archive")).accessibilityLabel(t("回放档案", "Replay archive"))
            }
            Button {
                setup.toggle()
            } label: {
                Image(systemName: "slider.horizontal.3").frame(width: 27, height: 26)
            }
            .buttonStyle(.borderless)
            .help(t("整理与通知", "Schedule & notifications"))
            .accessibilityLabel(t("整理与通知", "Schedule & notifications")).tourTarget(.settings)
            .popover(isPresented: $setup) { settings }
        }.padding(.horizontal, 3)
    }

    private var navigation: some View {
        HStack(spacing: 10) {
            Picker("", selection: $page) {
                Text(t("概览", "Overview")).tag(0)
                Text(t("时间线", "Timeline")).tag(1)
                Text(t("消息", "Inbox") + (unread > 0 ? " · \(unread)" : "")).tag(2)
                Text(t("运行记录", "History")).tag(3)
            }.labelsHidden().pickerStyle(.segmented).frame(minWidth: 300, idealWidth: 360, maxWidth: 395)
            Spacer(minLength: 0)
            if page < 2 {
                HStack(spacing: 7) {
                    Button {
                        move(-1)
                    } label: {
                        Image(systemName: "chevron.left").frame(width: 20, height: 20)
                    }
                    .accessibilityLabel(t("前一天", "Previous day"))
                    Button {
                        showCalendar.toggle()
                    } label: {
                        Label(
                            Calendar.current.isDateInToday(day) ? t("今天", "Today") : dayTitle, systemImage: "calendar"
                        )
                        .lineLimit(1).font(.callout.weight(.medium))
                    }.popover(isPresented: $showCalendar) {
                        VStack {
                            DatePicker("", selection: $day, in: ...Date(), displayedComponents: .date)
                                .datePickerStyle(.graphical).labelsHidden()
                            Button(t("今天", "Today")) {
                                day = Calendar.current.startOfDay(for: Date())
                                showCalendar = false
                            }
                        }.padding().onChange(of: day) { _, _ in showCalendar = false }
                    }
                    Button {
                        move(1)
                    } label: {
                        Image(systemName: "chevron.right").frame(width: 20, height: 20)
                    }
                    .disabled(Calendar.current.isDateInToday(day)).accessibilityLabel(t("后一天", "Next day"))
                }.buttonStyle(.plain).padding(.horizontal, 8).frame(height: 31)
                    .background(Aizuri.selected, in: .rect(cornerRadius: 6))
                Button(action: openReview) { Label(t("复盘", "Review"), systemImage: "doc.text") }
                    .buttonStyle(QuietPill(compact: true))
            } else if page == 2 {
                Text(t("\(unread) 条待回应", "\(unread) unanswered")).font(.callout).foregroundStyle(Aizuri.secondary)
            } else if let scanned = h.lastScan {
                Text(
                    t("上次检查 ", "Checked ")
                        + scanned.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened).locale(app.locale))
                ).font(.caption).foregroundStyle(Aizuri.secondary)
            }
        }.frame(minHeight: 32)
    }
    private func openReview() {
        app.reviewDay = day
        app.mode = .review
    }
    // Scanning the event index is proportional to the entire import, even for
    // a quiet day. Only a new day or a new ledger needs another pass.
    private var dayOverview: some View {
        let request = SummaryRequest(day: day, calendar: .current, revision: runtime.historyRevision)
        return Group {
            if let summary, summary.request == request {
                DreamOverview(snapshot: summary.value, openTimeline: { page = 1 },
                              openReview: openReview, reply: { selectedMessage = $0 })
                    .id(day)
            } else {
                ProgressView(t("正在汇总当日记录…", "Summarizing the day…"))
                    .controlSize(.small).frame(maxWidth: .infinity, minHeight: 120)
            }
        }
        .task(id: request) {
            guard summary?.request != request else { return }
            let history = h
            let job = Task.detached(priority: .userInitiated) {
                DreamDaySummary(history: history, day: request.day, calendar: request.calendar)
            }
            let value = await withTaskCancellationHandler(operation: { await job.value }, onCancel: { job.cancel() })
            guard !Task.isCancelled, request.day == day, request.revision == runtime.historyRevision else { return }
            summary = (request, value)
        }
    }
    private var overview: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                DreamWeChatNotice()
                DreamFirstProgress()
                FirstDreamRepairCard(runtime:runtime)
                if let focus = h.attention?.last(where: { $0.visible && Calendar.current.isDate(day, inSameDayAs:$0.at) }) {
                    attentionCard(focus)
                }
                if let issue = runtime.issue, runtime.running == nil {
                    VStack(alignment: .leading, spacing: 8) {
                        Label(issueLabel(issue), systemImage: h.retry == nil ? "exclamationmark.circle" : "clock.arrow.circlepath")
                            .foregroundStyle(h.retry == nil ? Aizuri.warning : Aizuri.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        if let retry = h.retry {
                            let next = retry.next.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened).locale(app.locale))
                            Text(runtime.paused ? t("已暂停，恢复后继续。", "Paused. Resume to continue.") :
                                t("进度已保存。下次自动检查 " + next + "，条件恢复后继续。", "Progress saved. Next automatic check " + next + ". Oddot will resume when ready."))
                                .font(.callout).foregroundStyle(Aizuri.secondary).fixedSize(horizontal: false, vertical: true)
                        }
                        HStack {
                            if resuming {
                                Button(t("检查并继续", "Check & resume")) { startNow() }
                                    .disabled(blocked).buttonStyle(.borderedProminent)
                            }
                            Button(t("整理设置", "Dream settings")) { setup = true }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(14).printSurface(Aizuri.field)
                }
                dayOverview
            }.padding(.horizontal, 3).padding(.bottom, 18)
        }.scrollBounceBehavior(.basedOnSize)
    }
    private func testPanel(_ test: DreamShowcase) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(t("回放验收", "Replay results")).font(.headline)
            Text(
                t(
                    "初始七日 \(test.initial) 条，所选日 \(test.following) 条，经过 \(test.windows) 个时段。已回查 \(test.verifiedRefs) 个时间线引用。",
                    "\(test.initial) initial events, \(test.following) on this day in \(test.windows) windows, \(test.verifiedRefs) timeline references checked."
                )
            ).foregroundStyle(Aizuri.secondary)
            let total = test.categories.values.reduce(0, +)
            let held = test.heldCount ?? 0
            Text(
                t(
                    "回放结束时有 \(total) 条记忆、\(test.links) 条关联、\(test.todos) 项待办和 \(test.moments) 个时间线节点。其中仅在本地建索引的原始记录有 \(held) 条。日后补录会更新上方的实时数据。",
                    "At replay end there were \(total) memories, \(test.links) links, \(test.todos) to-dos and \(test.moments) moments. \(held) source events remained local only. Live totals above reflect later arrivals."
                )
            ).font(.callout).foregroundStyle(Aizuri.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                if let id = test.chatID {
                    Button(t("查看对话", "View chat")) {
                        showArchive = false
                        app.openChat(id)
                    }
                }
                if let id = test.recallID {
                    Button(t("记忆召回", "Recall")) {
                        showArchive = false
                        app.openChat(id)
                    }
                }
                if let id = test.workChatID {
                    Button(t("工作派发", "Work dispatch")) {
                        showArchive = false
                        app.openChat(id)
                    }
                }
            }.buttonStyle(.borderless)
            HStack {
                DreamArchiveButtons(test: test)
            }
            if let reply = test.workReply {
                DisclosureGroup(t("Work 返回的结果", "Work response")) {
                    Text(reply).font(.callout).lineSpacing(3).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 7)
                }
            }
            if let sample = test.proactiveExample {
                DisclosureGroup(t("主动提问测试 · 虚构逾期待办", "Proactive question · synthetic overdue task")) {
                    Text(sample).font(.callout).lineSpacing(3).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 7)
                }
            }
        }.padding(16).frame(maxWidth: .infinity, alignment: .leading).printSurface(Aizuri.field)
    }
    private var inbox: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                let reports = (h.attention ?? []).filter { $0.visible }
                ForEach(reports.reversed()) { focus in attentionCard(focus) }
                if h.messages.isEmpty && reports.isEmpty {
                    ContentUnavailableView(
                        t("暂无新建议", "Nothing to follow up"), systemImage: "tray",
                        description: Text(
                            t(
                                "有明确的下一步或需要你确认时，奇异点会在这里留言。",
                                "Suggestions and questions from Oddot will appear here.")))
                }
                ForEach(h.messages.reversed()) { msg in
                    VStack(alignment: .leading, spacing: 9) {
                        HStack {
                            Image(systemName: msg.kind == "question" ? "questionmark.bubble" : "sparkles")
                                .foregroundStyle(Aizuri.accent)
                            Text(msg.title).font(.headline)
                            if msg.replay { Text(t("回放", "Replay")).font(.caption).foregroundStyle(Aizuri.secondary) }
                            Spacer()
                            Text(
                                msg.at.formatted(
                                    Date.FormatStyle(date: .abbreviated, time: .shortened).locale(app.locale))
                            ).font(.caption).foregroundStyle(Aizuri.secondary)
                        }
                        Text(msg.text).textSelection(.enabled)
                        if msg.resolved == nil {
                            HStack {
                                Button(t("回复", "Reply")) { selectedMessage = msg }
                                if let id = msg.todo, let todo = app.desk.todos.first(where: { $0.id == id }) {
                                    let suffix = app.desk.todoReference(todo).map { " " + $0 } ?? ""
                                    Button(t("查看待办", "Open to-do") + suffix) { app.inspectTodo(id) }
                                }
                                Button(t("已阅", "Dismiss")) { runtime.resolve(msg.id, response: nil, app: app) }
                            }
                        } else {
                            Text(msg.response ?? t("已阅", "Read")).font(.callout).foregroundStyle(Aizuri.secondary)
                        }
                    }.padding(18).printSurface(Aizuri.field)
                }
            }
        }
    }
    private var canReply:Bool {
        !text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty && app.pending==nil
            && app.homeAccess == .full && app.account?.signedIn==true
    }
    private func sendReply(_ msg:DreamMessage) {
        guard canReply else{return}
        let response = text.trimmingCharacters(in: .whitespacesAndNewlines)
        runtime.resolve(msg.id, response: response, app: app)
        selectedMessage = nil
        text = ""
        app.openChat()
        app.draft = t(
            "关于你此前的提醒「\(msg.title)」，我的答复是「\(response)」。请核对相关信息并按我的答复更新。",
            "My answer to your reminder “\(msg.title)” is “\(response)”. Check the relevant information and update accordingly."
        )
        app.send(records: memories.records)
    }
    private func reply(_ msg: DreamMessage) -> some View {
        VStack(alignment: .leading, spacing: 15) {
            Text(msg.title).font(.title2.weight(.medium))
            Text(msg.text).fixedSize(horizontal: false, vertical: true)
            TextField(t("告诉奇异点你的决定", "Your answer"), text: $text, axis: .vertical).lineLimit(3...8)
                .chatReturn(enabled:canReply) {sendReply(msg)}
            HStack {
                Button(t("取消", "Cancel")) {
                    selectedMessage = nil
                    text = ""
                }.keyboardShortcut(.cancelAction)
                Spacer()
                Button(t("发送给奇异点", "Reply to Oddot")) {sendReply(msg)}
                    .keyboardShortcut(.defaultAction).disabled(!canReply)
            }
        }.padding(26).frame(width: 480).sheetTint(Aizuri.accent)
    }
    private var audit: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                DreamProgressDetails()
                if let count = h.indexedCount, let pending = h.pendingCount {
                    Text(t("本地索引 \(count) 条，等待整理 \(pending) 条", "\(count) indexed events, \(pending) pending")).font(
                        .callout
                    ).foregroundStyle(Aizuri.secondary)
                }
                if let issue = runtime.issue { Text(issueLabel(issue)).foregroundStyle(Aizuri.warning) }
                if !h.scanMissing.isEmpty {
                    Text(t("暂不可用", "Unavailable") + " · " + h.scanMissing.joined(separator: ", ")).foregroundStyle(Aizuri.warning)
                }
                ForEach(h.entries.reversed()) { r in
                    DisclosureGroup {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(r.summary).textSelection(.enabled)
                            Text(
                                r.sources.keys.sorted().map { "\($0) \(r.sources[$0] ?? 0)" }.joined(
                                    separator: "  ·  ")
                            ).foregroundStyle(Aizuri.secondary)
                            Text(
                                t(
                                    "新建 \(r.inserted.count) · 更新 \(r.updated.count) · 冷冻 \(r.frozen) · 待办 \(r.addedTodos+r.changedTodos) · 保留 \(r.preserved)",
                                    "Created \(r.inserted.count) · Updated \(r.updated.count) · Frozen \(r.frozen) · To-dos \(r.addedTodos+r.changedTodos) · Preserved \(r.preserved)"
                                ))
                            if r.mergedIDs != nil || r.deletedIDs != nil {
                                Text(
                                    t(
                                        "合并 \(r.mergedIDs?.count ?? 0) 条 · 清理 \(r.deletedIDs?.count ?? 0) 条",
                                        "Merged \(r.mergedIDs?.count ?? 0) · Removed \(r.deletedIDs?.count ?? 0)")
                                )
                                .foregroundStyle(Aizuri.secondary)
                            }
                            if let reviews = r.identityReviews, !reviews.isEmpty {
                                let conflicts = reviews.filter { $0.verdict == "conflict" }
                                DisclosureGroup(t("已核对 \(reviews.count) 组 · \(conflicts.count) 组待核实","Reviewed \(reviews.count) pairs · \(conflicts.count) unresolved")) {
                                    ForEach(Array(Set(conflicts.map(\.reason))).sorted(),id:\.self) { reason in
                                        Text(verbatim:reason).textSelection(.enabled)
                                    }
                                    if conflicts.isEmpty { Text(t("没有未解决的冲突。","No unresolved conflicts.")) }
                                }
                            }
                            if let reasons=r.reductionReasons, !reasons.isEmpty {
                                DisclosureGroup(t("整理依据","Consolidation details")) {
                                    ForEach(Array(Set(reasons.values)).sorted(),id:\.self) { reason in
                                        Text(verbatim:reason).textSelection(.enabled)
                                    }
                                    if r.graphBackup != nil {
                                        Button(t("撤销本次合并与清理","Undo merges and deletions")) {
                                            do {
                                                try DreamGraphBackup.restore(r.id,app:app,library:memories)
                                                runtime.load(app)
                                                recoveryNotice=""
                                            } catch {
                                                recoveryNotice=t("无法安全恢复。请检查后续修改和权限。","Cannot restore safely. Check later edits and permissions.")
                                            }
                                        }.disabled(runtime.running != nil || app.homeAccess != .full)
                                        if !recoveryNotice.isEmpty { Text(recoveryNotice).foregroundStyle(Aizuri.warning) }
                                    }
                                    if r.restoredAt != nil { Text(t("已撤销","Restored")).foregroundStyle(Aizuri.secondary) }
                                }
                            }
                            if let revived=r.reactivatedIDs, !revived.isEmpty {
                                Text(t("恢复冷冻记忆","Reactivated memories")+" · "+String(revived.count))
                            }
                            if let progress=r.discovery {
                                Text(progress.counts(app.english)).monospacedDigit().foregroundStyle(Aizuri.secondary)
                                let first=r.draftTrace?.audit?.readEvents.count ?? 0
                                let second=r.trace.audit?.readEvents.count ?? 0
                                if let pairs=progress.pairs {
                                    let pending=progress.pendingPairs ?? 0
                                    let merged=r.mergedIDs?.count ?? 0
                                    Text(t("疑似重复 \(pairs) 组 · 尚未判定 \(pending) 组 · 已合并 \(merged) 条",
                                           "\(pairs) possible pairs · \(pending) undecided · \(merged) merged"))
                                        .font(.caption).foregroundStyle(Aizuri.secondary)
                                }
                                Text(t("初稿查阅 \(first) 条 · 提出 \(progress.proposed) 项变更 · 复核查阅 \(second) 条（可重复）",
                                       "Draft retrieved \(first) · \(progress.proposed) proposed changes · Review retrieved \(second), including repeats"))
                                    .font(.caption).foregroundStyle(Aizuri.secondary)
                            }
                            if r.trace.tokensIn > 0 {
                                Text(
                                    "MCP × \(r.trace.tools.count)    ↑ \(r.trace.tokensIn)    ↓ \(r.trace.tokensOut)"
                                ).font(.caption.monospaced()).foregroundStyle(Aizuri.secondary)
                            }
                        }.frame(maxWidth: .infinity, alignment: .leading).padding(.top, 8)
                    } label: {
                        HStack {
                            Text(
                                r.auditKey == "history-70-v1"
                                    ? t("历史补录", "History import") : r.stage.label(app.english)
                            ).fontWeight(.medium)
                            Text(
                                r.start.formatted(
                                    Date.FormatStyle(date: .abbreviated, time: .shortened).locale(app.locale)) + " – "
                                    + r.end.formatted(
                                        Date.FormatStyle(
                                            date: Calendar.current.isDate(r.start, inSameDayAs: r.end)
                                                ? .omitted : .abbreviated, time: .shortened
                                        ).locale(app.locale))
                            ).foregroundStyle(Aizuri.secondary)
                            Spacer()
                            Text("\(r.count)").monospacedDigit()
                        }
                    }.padding(14).printSurface(Aizuri.field)
                }
            }
        }
    }
}
