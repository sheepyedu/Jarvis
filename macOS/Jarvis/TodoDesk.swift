import SwiftUI

struct TodoDesk: View {
    @EnvironmentObject private var app:JarvisStore
    var body:some View { TodoWorkspace(planner:app.planner) }
}
private struct TodoWorkspace: View {
    @ObservedObject var planner:TodoPlanner
    @EnvironmentObject private var app: JarvisStore
    @EnvironmentObject private var memories: MemoryStore
    @Environment(\.accessibilityReduceMotion) private var reduce
    @Environment(\.colorScheme) private var scheme
    @State private var filter = 0
    @State private var deleting: JournalTodo?
    @State private var day = Date()
    @State private var listRequest = 0
    private var active: [JournalTodo] {
        TaskSync.visible(memories.records, app.desk, at: Date(), finished: false)
    }
    private var finished: [JournalTodo] { TaskSync.visible(memories.records,app.desk,at:Date(),finished:true) }
    private var today: [JournalTodo] {
        active.filter { task in task.due.map { Calendar.current.isDateInToday($0) || $0 < Date() } ?? false }
    }
    private var completed: Int {
        finished.filter { $0.finished.map { Calendar.current.isDateInToday($0) } ?? false }.count
    }
    private var items: [JournalTodo] {
        switch filter {
        case 1: return today
        case 2: return finished
        default: return active
        }
    }
    @State private var help = false
    var body: some View {
        VStack(spacing: 13) {
            header.deskMeasure("待办概览", .region).briefingColumn()
            TodoAssistantPanel(planner:planner).deskMeasure("待办助手", .region).padding(.horizontal,4).briefingColumn()
            HStack(spacing: 8) {
                filters
                Button { help.toggle() } label: {
                    Image(deskIcon:"questionmark.circle").foregroundStyle(.secondary)
                        .deskMeasure("待办说明图标", .glyph)
                }.deskButtonCursors(.plain).accessibilityLabel(app.t("待办说明","About to-dos"))
                 .deskPopover(isPresented:$help) { TodoGuideHelp() }
            }.briefingColumn()
            if filter==3 { ScheduleRows(planner:planner) } else if items.isEmpty {
                empty.frame(maxWidth:.infinity,maxHeight:.infinity)
            } else { rows }
        }.animation(reduce ? nil : .smooth(duration:0.2),value:items.map(\.id))
        .padding(.top, 6).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .deskSheet(item: Binding(get: {planner.largeChat ? nil:planner.draft},set:{if !planner.largeChat {planner.draft=$0}})) { job in
            ScheduleEditor(planner:planner,job:job)
        }
        .onChange(of:planner.showScheduled,initial:true){_,open in
            if open {showList(3);planner.showScheduled=false}
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in day = Date() }
        .deskAlert(
            app.t("删除这项待办？", "Delete this to-do?"),
            isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })
        ) {
            DeskAlertButton(app.t("取消", "Cancel"), role: .cancel) {}
            DeskAlertButton(app.t("删除", "Delete"), role: .destructive) { if let deleting { app.discardTodo(deleting) } }
        }
        .onChange(of: app.desk.todos.map(\.id)) { old, new in
            let previous = Set(old)
            if filter != 3, new.contains(where: { !previous.contains($0) }) { showList(0) }
        }
    }

    private func showList(_ index: Int) {
        filter = index
        listRequest += 1
    }

    private var header: some View {
        let date = day.formatted(Date.FormatStyle().month().day().weekday(.wide).locale(app.locale))
        return HStack(spacing: 14) {
            BriefingListArt().scaleEffect(0.67).frame(width: 64, height: 67)
            VStack(alignment: .leading, spacing: 5) {
                Text(app.t("Jarvis 待办", "Jarvis tasks")).deskFont(.system(size: 24, weight: .semibold, design: .rounded))
                    .deskMeasure("待办标题", .label)
                Text(date).deskFont(.system(size: 13, weight: .medium, design: .rounded)).foregroundStyle(.secondary)
            }
            Spacer(minLength: 4)
            Button {
                showList(2)
            } label: {
                HStack(spacing: 8) {
                    metric(completed, app.t("今日完成", "Done today"), symbol: "checkmark.circle.fill", tint: .teal)
                    Image(deskIcon: "chevron.right").font(.caption.weight(.medium)).foregroundStyle(.tertiary)
                }.padding(.vertical, 5).contentShape(Rectangle())
            }.deskButtonCursors(.plain)
                #if JARVIS_TODO_WINDOW_TEST
                .windowTarget("completed")
                #endif
                .help(app.t("查看全部已完成的待办", "View all completed tasks"))
                .deskMeasure("今日完成", .control)
        }.padding(.horizontal, 10).frame(height: 72)
    }

    private func metric(_ count: Int, _ label: String, symbol: String, tint: Color) -> some View {
        HStack(spacing: 8) {
            Image(deskIcon: symbol).font(.system(size: 15, weight: .medium))
                .foregroundStyle(tint).frame(width: 32, height: 32).background(tint.opacity(0.105), in: Circle())
            VStack(alignment: .leading, spacing: 2) {
                Text(String(count)).deskFont(.system(size: 20, weight: .semibold, design: .rounded))
                    .monospacedDigit().contentTransition(.numericText())
                Text(label).deskFont(.caption).foregroundStyle(.secondary)
            }
        }.padding(.horizontal, 3)
    }

    private var filters: some View {
        HStack {
            Picker(app.t("筛选", "Filter"), selection: $filter) {
                Text(app.t("未完成", "Open") + "  \(active.count)").tag(0)
                Text(app.t("今天与逾期", "Today & overdue") + "  \(today.count)").tag(1)
                Text(app.t("已完成", "Done") + "  \(finished.count)").tag(2)
                Text(app.t("定时任务","Scheduled")+"  \(planner.jobs.filter { $0.work == nil }.count)").tag(3)
            }.labelsHidden().deskPageTabs().controlSize(.large).tourTarget(.scheduled).fixedSize(horizontal:true,vertical:false)
                .deskMeasure("待办分页", .control)
            Spacer()
            if filter != 3 && !items.isEmpty {
                Text(filter == 2 ? app.t("最近完成", "Latest first") : app.t("按重要程度与进度排序", "Priority and progress"))
                    .deskFont(.caption).foregroundStyle(.secondary)
            }
        }.padding(.horizontal, 5)
    }

    private var rows: some View {
        let displayed = items
        return DeskScrollView {
            LazyVStack(spacing: 0) {
                ForEach(displayed) { item in
                    row(item).deskMeasure("待办行", .region)
                    if item.id != displayed.last?.id { Divider().padding(.leading, 52).opacity(0.55) }
                }
            }.padding(.vertical, 4).modifier(BriefingSurface())
                .deskMeasure("待办列表", .region).padding(.horizontal, 4)
                .briefingColumn()
        }.deskScrollGutters().id(listRequest)
    }

    private var empty: some View {
        VStack(spacing: 10) {
            BriefingInboxArt()
            Text(
                filter == 2
                    ? app.t("还没有完成记录", "No completed tasks")
                    : filter == 1
                        ? app.t("没有今天到期或逾期的待办", "Nothing due today or overdue")
                        : app.t("暂无待跟进的事项", "Nothing to follow up on")
            )
            .deskFont(.system(size: 17, weight: .semibold))
            if filter == 0 {
                Text(
                    app.t(
                        "Jarvis 发现需要你跟进的事项后，会把待办和来源放在这里。",
                        "Tasks Jarvis identifies will appear here with their sources.")
                )
                .deskFont(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
        }
    }

    private func row(_ item: JournalTodo) -> some View {
        HStack(spacing: 12) {
            Button {
                if item.proposedCompletion != nil {
                    app.resolveCompletion(item, completed:true)
                    return
                }
                var updated = app.desk.todos.first(where: { $0.id == item.id }) ?? item
                updated.finished = item.finished == nil ? Date() : nil
                app.persist(updated)
                app.syncTasks()
            } label: {
                Image(deskIcon: item.finished == nil ? "circle" : "checkmark.circle.fill")
                    .font(.system(size: 19, weight: .regular)).frame(width: 24, height: 30)
                    .foregroundStyle(item.finished == nil ? Color.secondary : Color.teal)
            }.deskButtonCursors(.plain)
                #if JARVIS_TODO_WINDOW_TEST
                .windowTarget("toggle")
                #endif
                .help(item.proposedCompletion == nil ? app.t("切换完成状态", "Toggle completion") : app.t("确认已完成", "Confirm completion"))
            TodoSourceButton(item:item)
            Button {
                app.editTodo = app.desk.todos.first(where:{ $0.id == item.id }) ?? item
            } label: {
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 7) {
                        Text(verbatim: item.displayAction).lineLimit(3).multilineTextAlignment(.leading)
                            .deskFont(.system(size: 14, weight: .medium)).strikethrough(item.finished != nil)
                    }
                    if let date = item.due {
                        Label(
                            date.formatted(Date.FormatStyle().month().day().hour().minute().locale(app.locale)),
                            deskIcon: "calendar"
                        )
                        .deskFont(.caption).foregroundStyle(
                            date < Date() && item.finished == nil ? Color.red : .secondary)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
            }.deskButtonCursors(.plain)
            Button { app.sendToJarvis(item) } label: {
                Image(deskIcon:"paperplane.fill").font(.system(size:14)).foregroundStyle(.blue)
                    .frame(width:29,height:29).background(.blue.opacity(0.10),in:Circle())
            }.deskButtonCursors(.plain).disabled(app.pending != nil || app.chatInput.pendingTransfers > 0)
                .accessibilityIdentifier("todo.jarvis."+item.id.uuidString)
                .accessibilityLabel(app.t("发送给 Jarvis","Send to Jarvis"))
                .help(app.t("把这条待办附加到 Jarvis 输入框，编辑后再发送。","Attach this to-do to your Jarvis draft. Send when ready."))
            DeskMenu {
                DeskMenuAction(app.t("编辑", "Edit")) { app.editTodo = item }
                DeskMenuAction(app.t("在任务中查看", "Open in Tasks")) {
                    app.syncTasks()
                    let id = app.desk.taskPairs?.first { $0.todo == item.id }?.task ?? item.id
                    app.taskDestination = TaskDestination(task: id, sample: false)
                    app.navigate(.topic(.tasks))
                }
                if item.privateTaskID == nil { DeskMenuAction(app.t("删除", "Delete"), role: .destructive) { deleting = item } }
            } label: {
                Image(deskIcon: "ellipsis").font(.title3)
            }.fixedSize().deskTooltip(app.t("待办操作", "To-do actions"))
        }.padding(.horizontal, 17).padding(.vertical, 13)
    }
}

struct TodoEditor: View {
    @EnvironmentObject var app: JarvisStore
    @Environment(\.deskDismiss) var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduced
    @FocusState private var writing: Bool
    @State private var failed = false
    @State private var fallbackDate: Date?
    @State var item: JournalTodo
    private var title: String { item.text.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var valid: Bool { !title.isEmpty && title.count <= 1600 }
    private var tint: Color { item.taskDomain == TopicArea.life.rawValue ? .pink : app.accent }
    private func save() {
        guard valid else { return }
        var saved = item
        saved.text = title
        guard app.persist(saved) else { failed = true; return }
        app.flash(app.t("已保存到待办", "Saved to to-dos"), kind: .success,
                  detail: saved.privateTaskID == nil ? saved.text : nil,
                  destination: saved.privateTaskID == nil ? .todo(saved.id) : nil)
        dismiss()
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            HStack {
                SheetHeading(app.t("待办详情", "To-do details"), "checkmark.circle.fill", tone: tint)
                Spacer()
                if item.privateTaskID != nil {
                    Label(app.t("私密", "Private"), deskIcon: "lock.fill").foregroundStyle(.secondary)
                }
            }
            DeskScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    TextField(app.t("需要做什么？", "What needs doing?"), text: $item.text, axis: .vertical)
                        .textFieldStyle(.plain).lineLimit(3...6)
                        .deskFont(.system(size: 16, weight: .medium)).focused($writing)
                        .sheetInset().accessibilityLabel(app.t("待办内容", "To-do"))
                        .chatReturn { save() }
                    VStack(alignment: .leading, spacing: 11) {
                        HStack {
                            Label(app.t("任务类型", "Area"), deskIcon: "square.grid.2x2")
                            Spacer()
                            Picker(app.t("任务类型", "Area"), selection: $item.taskDomain) {
                                ForEach(TopicArea.allCases, id: \.self) { area in
                                    Text(area.label(app.english)).tag(area.stored)
                                }
                            }.labelsHidden().pickerStyle(.segmented).fixedSize()
                        }
                        Divider()
                        Toggle(isOn: $item.priority) {
                            HStack {
                                Label(app.t("标为重要", "Mark as important"), deskIcon: item.priority ? "flag.fill" : "flag")
                                    .foregroundStyle(item.priority ? Color.orange : Color.primary)
                                Spacer()
                            }
                        }
                        Divider()
                        Toggle(isOn: Binding(
                            get: { item.due != nil },
                            set: { on in
                                if let due = item.due { fallbackDate = due }
                                item.due = on ? fallbackDate ?? Date().addingTimeInterval(3600) : nil
                            }
                        )) {
                            HStack {
                                Label(app.t("设置截止时间", "Set due date"), deskIcon: "calendar")
                                Spacer()
                            }
                        }
                        if item.due != nil {
                            DatePicker(app.t("截止时间", "Due"),
                                       selection: Binding(get: { item.due ?? Date() }, set: { item.due = $0 }))
                                .datePickerStyle(.field).frame(maxWidth: .infinity, alignment: .trailing)
                                .transition(reduced ? .identity : .opacity.combined(with: .move(edge: .top)))
                        }
                    }.toggleStyle(.switch).sheetInset()
                }.padding(2)
            }.scrollBounceBehavior(.basedOnSize)
            .animation(reduced ? nil : .smooth(duration: 0.2), value: item.due != nil)
            HStack(spacing: 10) {
                if failed {
                    SheetNote(app.t("保存失败，请检查权限后重试。", "Couldn’t save. Check permissions and try again."), warning: true)
                } else if title.count > 1600 {
                    SheetNote(app.t("请精简至 1,600 字以内。", "Limit the text to 1,600 characters."), warning: true)
                }
                Spacer(minLength: 0)
                Button(app.t("取消", "Cancel")) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(app.t("保存", "Save")) { save() }
                    #if JARVIS_TODO_WINDOW_TEST
                    .windowTarget("save")
                    #endif
                    .keyboardShortcut(.defaultAction).deskButtonCursors(.borderedProminent).disabled(!valid)
            }.sheetControls()
        }
        .padding(22).sheetBounds(width: 488, height: 424).sheetTint(tint)
        .onAppear { writing = true }
    }
}

private struct TodoGuideHelp: View {
    @EnvironmentObject private var app: JarvisStore
    var body: some View {
        VStack(alignment:.leading,spacing:11) {
            Text(app.t("待办是怎样更新的？","How do to-dos change?")).deskFont(.headline)
            Label(app.t("私密任务只在本机显示，打开来源可查看隐私状态。","Private tasks stay on this Mac. Select the icon to see the privacy status."),deskIcon:"lock.fill")
            Label(app.t("点击 Jarvis 图标可查看来源，角标表示更多依据。","Select the Jarvis icon to see the evidence. The badge counts additional references."),deskIcon:"doc.text.magnifyingglass")
            Label(app.t("点「自动归档」查看 Jarvis 建议完成的工作，确认后会同步更新任务和待办。","Open Auto-archive to review suggestions. Confirmation updates linked tasks and to-dos."),deskIcon:"checkmark.seal")
            Label(app.t("可逐条确认或点「全部确认完成」。还在做的事请选「仍需跟进」。","Confirm individually or choose Confirm all. Use Keep open for work in progress."),deskIcon:"info.circle")
        }.deskFont(.callout).fixedSize(horizontal:false,vertical:true).padding(18).frame(width:350,alignment:.leading)
    }
}
