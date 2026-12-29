import SwiftUI

extension TodoInspection {
    @MainActor func allowsChat(_ app: OddotStore) -> Bool {
        guard app.pending == nil, app.chatInput.pendingTransfers == 0 else { return false }
        if item.privateTaskID != nil { return app.effectiveHomeAccess == .full }
        return !locked
    }
}

/// A short, unambiguous chat reference. Copying it never includes the title,
/// supporting evidence or links to other records.
struct TodoReferenceButton: View {
    @EnvironmentObject private var app: OddotStore
    let reference: String

    var body: some View {
        let mention = app.t("待办 \(reference)", "To-do \(reference)")
        let local = reference.hasPrefix("#P")
        let hint = local
            ? app.t("复制“\(mention)”以便用 ⌘K 在本机查找", "Copy “\(mention)” to find it locally with ⌘K")
            : app.t("复制“\(mention)”以便在聊天中引用", "Copy “\(mention)” to use in chat")
        Button {
            let board = NSPasteboard.general
            board.clearContents()
            let copied = board.setString(mention, forType: .string)
            let confirmation = local
                ? app.t("已复制\(mention)，按 ⌘K 在本机查找", "Copied \(mention). Use ⌘K to find it locally.")
                : app.t("已复制\(mention)", "Copied \(mention)")
            app.flash(copied ? confirmation : app.t("无法复制待办编号", "Couldn't copy the to-do number"))
        } label: {
            Text(verbatim: reference)
                .font(.system(size: 12, weight: .semibold, design: .rounded)).monospacedDigit()
                .foregroundStyle(Aizuri.lake).padding(.horizontal, 6).padding(.vertical, 3)
                .background(Aizuri.lake.opacity(0.10), in: .rect(cornerRadius: 5))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain).fixedSize().help(hint)
        .accessibilityLabel(app.t("复制\(mention)", "Copy \(mention)"))
    }
}

struct TodoInspector: View {
    @EnvironmentObject private var app: OddotStore
    let selection: TodoSelection
    let inspection: TodoInspection?
    let job: TodoSchedule?
    let scheduleMentions: [TodoConnection]
    let change: (TodoFocus) -> Void
    let close: () -> Void
    let edit: () -> Void
    let chat: () -> Void
    private var en: Bool { app.english }
    private func t(_ zh: String, _ english: String) -> String { app.t(zh, english) }
    private func stamp(_ date: Date) -> String { TodoInspection.timestamp(date, en) }

    private var heading: String {
        switch selection.focus {
        case .overview: job == nil ? t("待办", "To-do") : t("定时任务", "Schedule")
        case .timing: t("时间", "Timing")
        case .sources: t("来源摘要", "Sources")
        case .work: t("预览 Work 草稿", "Work draft preview")
        case .record, .role: t("关联信息", "Linked information")
        case .mentions: t("文中提及", "Mentions")
        case .result: t("执行结果", "Run result")
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 5) {
                if selection.focus != .overview {
                    ToolGlyph("chevron.left", t("返回概览", "Back to overview")) { change(.overview) }
                } else {
                    Image(systemName: job == nil ? "checklist" : "clock.arrow.circlepath")
                        .foregroundStyle(Aizuri.accent).padding(.horizontal, 5)
                }
                Text(heading).font(.system(size: 15, weight: .semibold)).accessibilityAddTraits(.isHeader)
                    #if ODDOT_TODO_WINDOW_TEST
                    .windowTarget("inspectHeading", value: heading)
                    #endif
                if let inspection, let reference = app.todoReference(inspection.item) {
                    TodoReferenceButton(reference: reference)
                        #if ODDOT_TODO_WINDOW_TEST
                        .windowTarget("todoInspectorReference", value: reference)
                        #endif
                }
                Spacer(minLength: 2)
                if selection.focus == .overview {
                    ToolGlyph("pencil", t("编辑", "Edit"), action: edit)
                        .disabled(job?.running ?? app.memoryReadOnly)
                        #if ODDOT_TODO_WINDOW_TEST
                        .windowTarget("inspectEdit")
                        #endif
                }
                ToolGlyph("xmark", t("收起检查栏", "Close inspector"), action: close)
                    .keyboardShortcut(.cancelAction)
                    #if ODDOT_TODO_WINDOW_TEST
                    .windowTarget("inspectClose")
                    #endif
            }.padding(.horizontal, 9).padding(.vertical, 7)
            Divider()
            if let inspection, selection.focus == .work {
                TodoDraftReview(inspection: inspection)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        if let job {
                            schedule(job)
                        } else if let inspection {
                            details(inspection)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(16).textSelection(.enabled)
                }.id(selection.focus).scrollBounceBehavior(.basedOnSize)
                if let inspection {
                    Divider()
                    HStack(spacing: 8) {
                        Button(action: chat) {
                            Label(t("奇异点聊天", "Oddot chat"), systemImage: "bubble.left")
                        }.buttonStyle(QuietPill(compact: true))
                            .disabled(!inspection.allowsChat(app))
                            .help(t("将待办添加到奇异点聊天草稿", "Add to an Oddot chat draft"))
                            .accessibilityLabel(t("添加到奇异点聊天", "Add to Oddot chat"))
                            .accessibilityIdentifier("todo.oddot." + inspection.item.id.uuidString)
                            #if ODDOT_TODO_WINDOW_TEST
                            .windowTarget("oddotChat")
                            #endif
                        Spacer(minLength: 0)
                        Button { change(.work) } label: {
                            Label(t("预览 Work", "Preview Work"), systemImage: "paperplane")
                        }.buttonStyle(SheetPrimary())
                    }.padding(12)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .printSurface(Aizuri.surface, radius: Aizuri.paneRadius, edge: Aizuri.outline)
        .accessibilityElement(children: .contain).accessibilityIdentifier("todo.inspector")
    }

    @ViewBuilder private func details(_ info: TodoInspection) -> some View {
        let item = info.item
        switch selection.focus {
        case .overview:
            title(info.title)
            if let original = TodoInspection.clean(item.text), original != info.title {
                field(t("待办原文", "Original to-do"), original)
            }
            HStack {
                Label(info.status(en, at: Date()), systemImage: item.finished == nil ? "circle" : "checkmark.circle.fill")
                    .foregroundStyle(item.finished == nil ? Aizuri.accent : Aizuri.jade)
                if item.priority { Label(t("重要", "Important"), systemImage: "flag.fill") }
                if let area = item.taskDomain.flatMap(TopicArea.init(rawValue:)), area != .unassigned {
                    Label(area.label(en), systemImage: area.icon)
                }
            }.font(.caption.weight(.medium))
            if let plan = item.plan, item.finished == nil, (0...100).contains(plan.progress) {
                ProgressView(value: Double(plan.progress), total: 100) {
                    Text(t("预计进度", "Estimated progress") + " · \(plan.progress)%").font(.caption)
                }.tint(Aizuri.jade)
            }
            if !info.locked, let suggestion = item.proposedCompletion {
                field(t("建议完成", "Completion suggested"), TodoInspection.clean(suggestion.reason) ?? stamp(suggestion.at))
            }
            jump(t("截止时间", "Due"), value: item.due.map(stamp) ?? t("未设置", "Not set"), icon: "calendar", focus: .timing)
            groupedReferences(info)
            if !info.connections.isEmpty {
                section(t("人物与项目", "People and projects"))
                ForEach(info.connections) { link in
                    jump(link.kind(en), value: link.title, icon: link.symbol, focus: link.id)
                }
            }
            if !info.mentions.isEmpty {
                section(t("文中提及", "Mentioned in the text"))
                ForEach(info.mentions) { link in
                    jump(link.kind(en), value: link.title, icon: link.symbol, focus: link.id)
                }
            }
            jump(t("来源", "Sources"), value: sourceLabel(info), icon: info.locked ? "lock" : "doc.text", focus: .sources)
            if let reason = info.reason { field(t("跟进原因", "Reason"), reason) }
            ForEach(info.tasks.filter { !$0.isTodoMirror || $0.title != item.text || !$0.body.isEmpty || !$0.fields.isEmpty }) { task in
                section(t("关联任务", "Linked task"))
                record(task, showTitle: info.tasks.count > 1 || task.title != item.text)
            }
            field(t("创建时间", "Created"), stamp(item.created))
            if let finished = item.finished { field(t("完成时间", "Completed"), stamp(finished)) }
        case .timing:
            title(info.title)
            field(t("截止时间", "Due"), item.due.map(stamp) ?? t("未设置", "Not set"))
            groupedReferences(info)
            if let due = item.due, item.finished == nil, due < Date() {
                Label(t("已逾期", "Overdue"), systemImage: "exclamationmark.circle").foregroundStyle(Aizuri.danger)
            }
            forMentions(in: info.title, focus: .timing)
            ForEach(info.tasks) { task in
                if let text = task.topicField(3) { field(t("任务提醒原文", "Task reminder"), text) }
            }
            field(t("创建时间", "Created"), stamp(item.created))
            if let finished = item.finished { field(t("完成时间", "Completed"), stamp(finished)) }
            if !info.locked, let proposed = item.proposedCompletion {
                field(t("建议完成时间", "Completion suggested at"), stamp(proposed.at))
            }
            if info.hasSources { jump(t("来源", "Sources"), value: sourceLabel(info), icon: "doc.text", focus: .sources) }
        case .sources:
            title(info.title)
            if info.locked {
                privateNote
            } else if !info.hasSources {
                note(t("创建这条待办时未记录来源。", "No source was recorded when this to-do was created."))
            } else {
                if let reason = info.reason { field(t("跟进原因", "Reason"), reason) }
                ForEach(info.proofs.indices, id: \.self) { index in
                    Divider()
                    TodoProofRow(proof: info.proofs[index], english: en)
                }
            }
        case .record, .role:
            if let link = (info.connections + info.mentions).first(where: { $0.id == selection.focus }) {
                title(link.title)
                Label(link.kind(en), systemImage: link.symbol).font(.callout).foregroundStyle(Aizuri.accent)
                if info.mentions.contains(where: { $0.id == link.id }) {
                    note(t("根据待办中的名称匹配，仅供查看。这张卡片不会附到 Work 草稿。",
                           "Matched by name in this to-do. The card stays out of the Work draft."))
                }
                if let row = link.record {
                    record(row, showTitle: false)
                } else if case .role(let id, _) = link.id, let task = info.tasks.first(where: { $0.id == id }) {
                    field(t("来源任务", "Source task"), task.title)
                    field(t("任务状态", "Task status"), task.topicStatus(en))
                    field(t("更新时间", "Updated"), stamp(task.updated))
                }
                field(t("相关待办", "Related to-do"), info.title)
            } else { note(t("这条关联已不可用。", "This link is no longer available.")) }
        case .mentions:
            title(info.title)
            forMentions(in: info.title, focus: .mentions)
            if info.hasSources { jump(t("来源", "Sources"), value: sourceLabel(info), icon: "doc.text", focus: .sources) }
        case .work, .result: EmptyView()
        }
    }

    // A row can display the earliest date from several original reminders.
    // Show which number actually owns each date before the user references it.
    @ViewBuilder private func groupedReferences(_ info: TodoInspection) -> some View {
        if !info.locked, let group = info.item.actionGroup {
            let members = app.desk.todos.filter {
                $0.actionGroup == group && ($0.finished == nil) == (info.item.finished == nil)
            }
            if members.count > 1 {
                VStack(alignment: .leading, spacing: 9) {
                    section(t("合并显示的待办", "To-dos shown together"))
                    note(t("列表显示最早的截止时间，点编号可单独引用每条待办。",
                           "The list shows the earliest due date. Click a number to refer to one to-do."))
                    ForEach(members) { member in
                        if let ref = app.todoReference(member) {
                            HStack(alignment: .firstTextBaseline, spacing: 7) {
                                TodoReferenceButton(reference: ref)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(verbatim: member.text).fixedSize(horizontal: false, vertical: true)
                                    note(member.due.map(stamp) ?? t("未设置截止时间", "No due date"))
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder private func record(_ row: MemoryRecord, showTitle: Bool) -> some View {
        if showTitle { title(row.title) }
        if row.category.states.indices.contains(row.state) {
            field(row.category == .people ? t("关系", "Relationship") : t("状态", "Status"), row.topicStatus(en))
        }
        if let text = TodoInspection.clean(row.body) { field(t("记录", "Notes"), text) }
        ForEach(row.category.prompts.indices, id: \.self) { index in
            if let text = row.topicField(index) {
                let prompt = row.category.prompts[index]
                field(t(prompt.0, prompt.1), text)
            }
        }
        if let source = TodoInspection.clean(row.source) { field(t("记录来源", "Record source"), ProfileMigration.sourceLabel(source)) }
        field(t("更新时间", "Updated"), stamp(row.updated))
    }

    @ViewBuilder private func schedule(_ job: TodoSchedule) -> some View {
        if case .record = selection.focus {
            if let link = scheduleMentions.first(where: { $0.id == selection.focus }), let row = link.record {
                title(link.title)
                note(t("根据名称匹配，仅供查看。定时任务不会附带这张卡片。",
                       "Matched by name for reference. The schedule does not include this card."))
                record(row, showTitle: false)
            } else { note(t("这条关联已不可用。", "This link is no longer available.")) }
            field(t("任务内容", "Instructions"), job.prompt)
        } else if selection.focus == .result {
            if let run = job.lastRun { field(t("上次执行", "Last run"), stamp(run)) }
            if job.running { ProgressView(t("正在执行", "Running")) }
            else if let result = TodoInspection.clean(job.result) {
                if job.failed { Label(t("执行失败", "Run failed"), systemImage: "exclamationmark.circle").foregroundStyle(Aizuri.warning) }
                Text(verbatim: result).fixedSize(horizontal: false, vertical: true)
            } else {
                note(job.failed ? t("任务被中断或执行失败，请检查登录并重新安排。", "Run interrupted or failed. Check sign-in and reschedule.")
                     : t("暂无结果", "No result yet"))
            }
            field(t("任务内容", "Instructions"), job.prompt)
        } else {
            title(job.prompt)
            let state = job.running ? t("正在执行", "Running") : job.enabled ? t("已启用", "Enabled") : t("已停用", "Disabled")
            field(t("状态", "Status"), state + " · " + job.frequency.title(en))
            field(job.enabled ? t("下次执行", "Next run") : t("设定时间", "Scheduled time"), stamp(job.date))
            if selection.focus != .overview { forMentions(in: job.prompt, focus: selection.focus) }
            if selection.focus == .overview && !scheduleMentions.isEmpty {
                section(t("文中提及", "Mentioned in the text"))
                ForEach(scheduleMentions) { link in
                    jump(link.kind(en), value: link.title, icon: link.symbol, focus: link.id)
                }
            }
            if let run = job.lastRun {
                jump(t("查看上次结果", "View last run"), value: stamp(run), icon: "doc.text", focus: .result)
            }
            if let target = job.work {
                field("Work", target.agent.title + " · " + target.folder.lastPathComponent)
                field(t("权限", "Access"), WorkAccess(rawValue: target.access)?.label(target.agent, english: en) ?? target.access)
                field(t("记忆范围", "Memory scope"), target.scope.mode.title(en))
            } else {
                let scope = job.todos ? t("附上未完成待办（不含私密任务）", "Include open non-private to-dos")
                    : job.web ? t("允许搜索公开网页", "Public web search allowed") : t("仅任务内容", "Instructions only")
                field(t("执行范围", "Scope"), scope)
            }
        }
    }

    @ViewBuilder private func forMentions(in text: String, focus: TodoFocus) -> some View {
        let parts = TodoMark.matches(text, connections: inspection?.titleLinks ?? scheduleMentions)
            .filter { $0.focus == focus }.map { String(text[$0.range]) }
        if !parts.isEmpty {
            field(t("文中提及", "Mentioned in the text"), parts.joined(separator: " · "))
            note(focus == .timing ? t("文中时间仅供参考，以设定时间为准。", "Only the configured time is used for scheduling.")
                 : t("仅根据原文标记显示，未关联人物或项目记录。", "These are text mentions only, without a linked record."))
        }
    }

    private func sourceLabel(_ info: TodoInspection) -> String {
        if info.locked { return t("仅限本机", "Local only") }
        guard let first = info.proofs.first else { return info.reason == nil ? t("未记录", "Not recorded") : t("跟进原因", "Reason") }
        return TrackingPolicy.name(first.appID, en) + (info.proofs.count > 1 ? " +\(info.proofs.count - 1)" : "")
    }

    private func jump(_ label: String, value: String, icon: String, focus: TodoFocus) -> some View {
        Button { change(focus) } label: {
            HStack(spacing: 8) {
                Image(systemName: icon).foregroundStyle(Aizuri.accent).frame(width: 16)
                Text(label).font(.caption).foregroundStyle(Aizuri.secondary)
                Spacer(minLength: 2)
                Text(verbatim: value).font(.callout.weight(.medium)).multilineTextAlignment(.trailing)
                Image(systemName: "chevron.right").font(.caption2).foregroundStyle(Aizuri.caption)
            }.padding(10).background(Aizuri.well, in: .rect(cornerRadius: 7)).contentShape(Rectangle())
        }.buttonStyle(.plain).textSelection(.disabled)
    }

    private var privateNote: some View {
        Label(t("私密或已失效的任务仅可在本机查看，来源不会带入 Work。",
                "Private or unavailable tasks stay local. Sources are excluded from Work."), systemImage: "lock")
            .font(.callout).foregroundStyle(Aizuri.secondary).fixedSize(horizontal: false, vertical: true)
    }
    private func section(_ value: String) -> some View {
        Text(value).font(.headline).accessibilityAddTraits(.isHeader)
    }
    private func title(_ value: String) -> some View {
        Text(verbatim: value.isEmpty ? t("未命名", "Untitled") : value)
            .font(.system(size: 16, weight: .semibold)).lineSpacing(3).fixedSize(horizontal: false, vertical: true)
    }
    private func field(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).font(.caption.weight(.medium)).foregroundStyle(Aizuri.secondary)
            Text(verbatim: value).font(.callout).lineSpacing(2).fixedSize(horizontal: false, vertical: true)
        }
    }
    private func note(_ value: String) -> some View {
        Text(value).font(.callout).foregroundStyle(Aizuri.secondary).fixedSize(horizontal: false, vertical: true)
    }
}

private struct TodoDraftReview: View {
    @EnvironmentObject private var app: OddotStore
    @EnvironmentObject private var memories: MemoryStore
    @State private var options = TodoWorkOptions()
    let inspection: TodoInspection
    private var unavailable: Bool { app.storageProblem || memories.error }

    var body: some View {
        let preview = inspection.workText(english: app.english, options: options)
        ScrollView {
            VStack(alignment: .leading, spacing: 13) {
                if let preview {
                    Label(app.t("新建本机 Work 草稿，保留原草稿。不会自动发送，也不带入附件、对话历史或记忆权限。",
                                "Creates a new local Work draft and keeps existing drafts. No automatic send, attachments, chat history or memory access."),
                          systemImage: "doc.badge.plus")
                        .font(.callout).foregroundStyle(Aizuri.secondary).fixedSize(horizontal: false, vertical: true)
                    if inspection.hasLinks {
                        Toggle(inspection.connections.isEmpty
                               ? app.t("关联任务及状态", "Linked tasks and status")
                               : app.t("关联任务、人物与项目", "Linked tasks, people and projects"), isOn: $options.links)
                    }
                    if inspection.hasSources {
                        Toggle(app.t("跟进原因与来源摘录", "Reason and source excerpts"), isOn: $options.sources)
                            #if ODDOT_TODO_WINDOW_TEST
                            .windowTarget("workSources")
                            #endif
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        Text(app.t("草稿全文", "Full draft")).font(.caption.weight(.semibold)).foregroundStyle(Aizuri.secondary)
                        Text(verbatim: preview).font(.body).lineSpacing(3).textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("todo.work.text")
                            #if ODDOT_TODO_WINDOW_TEST
                            .windowTarget("workText", value: preview)
                            #endif
                    }
                    .frame(maxWidth: .infinity, alignment: .leading).padding(12).printSurface(Aizuri.well, radius: 8)
                    if unavailable {
                        Text(app.t("本地数据暂不可用。", "Local data unavailable."))
                            .font(.callout).foregroundStyle(Aizuri.warning)
                    }
                } else {
                    Label(inspection.locked
                          ? app.t("私密或已失效的任务无法交给 Work。", "Private or unavailable tasks can’t be handed to Work.")
                          : app.t("请先补充待办内容。", "Add to-do text first."), systemImage: inspection.locked ? "lock" : "pencil")
                        .foregroundStyle(Aizuri.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }.toggleStyle(.checkbox).frame(maxWidth: .infinity, alignment: .leading).padding(16)
        }.scrollBounceBehavior(.basedOnSize)
        if let preview {
            Divider()
            Button { stage(preview) } label: {
                Label(app.t("在 Work 中新建草稿", "Create draft in Work"), systemImage: "arrow.up.forward.square")
                    .frame(maxWidth: .infinity)
            }.buttonStyle(SheetPrimary()).disabled(unavailable)
                .accessibilityIdentifier("todo.work.stage")
                #if ODDOT_TODO_WINDOW_TEST
                .windowTarget("workStage")
                #endif
                .padding(12)
        }
    }

    private func stage(_ preview: String) {
        guard !unavailable, app.section == .oddot, app.mode == .tasks,
              TodoInspection.validates(preview, item: inspection.item, desk: app.desk, records: memories.allRecords,
                                       english: app.english, options: options) else {
            app.flash(app.t("待办或关联已变化，请重新核对。", "The to-do or its links changed. Review the draft again."))
            return
        }
        app.stageTodoInWork(preview)
    }
}
