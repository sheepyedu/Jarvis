import SwiftUI

struct TodoDesk: View {
    @EnvironmentObject private var app:OddotStore
    var body:some View { TodoWorkspace(planner:app.planner) }
}
private struct TodoWorkspace: View {
    @ObservedObject var planner:TodoPlanner
    @EnvironmentObject private var app: OddotStore
    @EnvironmentObject private var memories: MemoryStore
    @Environment(\.accessibilityReduceMotion) private var reduce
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
        VStack(alignment: .leading, spacing: 13) {
            header
            TodoAssistantPanel(planner:planner).padding(.horizontal,4)
            HStack(spacing: 8) {
                filters
                Button { help.toggle() } label: {
                    Image(systemName:"questionmark.circle").foregroundStyle(Aizuri.secondary)
                }.buttonStyle(.plain).accessibilityLabel(app.t("待办说明","About to-dos"))
                 .popover(isPresented:$help) { TodoGuideHelp() }
            }
            if filter==3 { ScheduleRows(planner:planner) } else if items.isEmpty {
                empty.frame(maxWidth:.infinity,maxHeight:.infinity)
            } else { rows }
        }.animation(reduce ? nil : .smooth(duration:0.2),value:items.map(\.id))
        .padding(.top, 6).frame(maxWidth: 895, maxHeight: .infinity, alignment: .top)
        .sheet(item: Binding(get: {planner.largeChat ? nil:planner.draft},set:{if !planner.largeChat {planner.draft=$0}})) { job in
            ScheduleEditor(planner:planner,job:job)
        }
        .onChange(of:planner.showScheduled,initial:true){_,open in
            if open {showList(3);planner.showScheduled=false}
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in day = Date() }
        .alert(
            app.t("删除这项待办？", "Delete this to-do?"),
            isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })
        ) {
            Button(app.t("取消", "Cancel"), role: .cancel) {}
            Button(app.t("删除", "Delete"), role: .destructive) { if let deleting { app.discardTodo(deleting) } }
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
                Text(app.t("奇异点待办", "Oddot tasks")).font(.system(size: 24, weight: .semibold))
                Text(date).font(.system(size: 13, weight: .medium)).foregroundStyle(Aizuri.secondary)
            }
            Spacer(minLength: 4)
            Button {
                showList(2)
            } label: {
                HStack(spacing: 8) {
                    metric(completed, app.t("今日完成", "Done today"), symbol: "checkmark.circle.fill", tint: Aizuri.jade)
                    Image(systemName: "chevron.right").font(.caption.weight(.medium)).foregroundStyle(Aizuri.caption)
                }.padding(.vertical, 5).contentShape(Rectangle())
            }.buttonStyle(.plain)
                #if ODDOT_TODO_WINDOW_TEST
                .windowTarget("completed")
                #endif
                .help(app.t("查看全部已完成的待办", "View all completed tasks"))
        }.padding(.horizontal, 10).frame(height: 72)
    }

    private func metric(_ count: Int, _ label: String, symbol: String, tint: Color) -> some View {
        HStack(spacing: 8) {
            Image(systemName: symbol).font(.system(size: 15, weight: .medium))
                .foregroundStyle(tint).frame(width: 32, height: 32).background(Aizuri.selected, in: .rect(cornerRadius: 7))
            VStack(alignment: .leading, spacing: 2) {
                Text(String(count)).font(.system(size: 20, weight: .semibold))
                    .monospacedDigit().contentTransition(reduce ? .identity : .numericText())
                Text(label).font(.caption).foregroundStyle(Aizuri.secondary)
            }
        }.padding(.horizontal, 3)
    }

    private var filters: some View {
        HStack {
            Picker(app.t("筛选", "Filter"), selection: $filter) {
                Text(app.t("未完成", "Open") + "  \(active.count)").tag(0)
                Text(app.t("今天与逾期", "Today & overdue") + "  \(today.count)").tag(1)
                Text(app.t("已完成", "Done") + "  \(finished.count)").tag(2)
                Text(app.t("定时任务","Scheduled")+"  \(planner.jobs.count)").tag(3)
            }.labelsHidden().pickerStyle(.segmented).controlSize(.large).tourTarget(.scheduled).fixedSize(horizontal:true,vertical:false)
            Spacer()
            if filter != 3 && !items.isEmpty {
                Text(filter == 2 ? app.t("最近完成", "Latest first") : app.t("按重要程度与进度排序", "Priority and progress"))
                    .font(.caption).foregroundStyle(Aizuri.secondary)
            }
        }.padding(.horizontal, 5)
    }

    private var rows: some View {
        let displayed = items
        return ScrollView {
            LazyVStack(spacing: 6) {
                ForEach(displayed) { item in
                    row(item)
                }
            }.padding(.vertical, 2).padding(.horizontal, 4)
        }.id(listRequest)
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
            .font(.system(size: 17, weight: .semibold))
            if filter == 0 {
                Text(
                    app.t(
                        "奇异点发现需要你跟进的事项后，会把待办和来源放在这里。",
                        "Tasks Oddot identifies will appear here with their sources.")
                )
                .font(.callout).foregroundStyle(Aizuri.secondary).multilineTextAlignment(.center)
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
                Image(systemName: item.finished == nil ? "square" : "checkmark.square.fill")
                    .font(.system(size: 19, weight: .regular)).frame(width: 24, height: 30)
                    .foregroundStyle(item.finished == nil ? Aizuri.secondary : Aizuri.jade)
            }.buttonStyle(.plain).disabled(app.memoryReadOnly)
                #if ODDOT_TODO_WINDOW_TEST
                .windowTarget("toggle")
                #endif
                .help(item.proposedCompletion == nil ? app.t("切换完成状态", "Toggle completion") : app.t("确认已完成", "Confirm completion"))
            TodoSourceButton(item:item)
            Button {
                app.editTodo = app.desk.todos.first(where:{ $0.id == item.id }) ?? item
            } label: {
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 7) {
                        if item.priority && item.finished == nil {
                            Image(systemName: "flag.fill").font(.caption).foregroundStyle(Aizuri.accent)
                                .accessibilityLabel(app.t("重要", "Important"))
                        }
                        Text(verbatim: item.displayAction).lineLimit(3).multilineTextAlignment(.leading)
                            .font(.system(size: 14, weight: item.priority ? .semibold : .medium))
                            .foregroundStyle(item.finished == nil ? Aizuri.ink : Aizuri.caption)
                            .strikethrough(item.finished != nil)
                    }
                    if let date = item.due {
                        Label(
                            date.formatted(Date.FormatStyle().month().day().hour().minute().locale(app.locale)),
                            systemImage: "calendar"
                        )
                        .font(.caption).foregroundStyle(
                            date < Date() && item.finished == nil ? Aizuri.danger : Aizuri.secondary)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
            }.buttonStyle(.plain)
            Button { app.sendToOddot(item) } label: {
                DispatchPlane()
            }.buttonStyle(.plain).disabled(app.pending != nil || app.chatInput.pendingTransfers > 0)
                .accessibilityIdentifier("todo.oddot."+item.id.uuidString)
                .accessibilityLabel(app.t("发送给奇异点","Send to Oddot"))
                .help(app.t("把这条待办附加到奇异点输入框，编辑后再发送。","Attach this to-do to your Oddot draft. Send when ready."))
            Menu {
                Button(app.t("编辑", "Edit")) { app.editTodo = item }.disabled(app.memoryReadOnly)
                Button(app.t("在任务中查看", "Open in Tasks")) {
                    app.syncTasks()
                    let id = app.desk.taskPairs?.first { $0.todo == item.id }?.task ?? item.id
                    app.taskDestination = TaskDestination(task: id, sample: false)
                    app.navigate(.topic(.tasks))
                }
                if item.privateTaskID == nil && !app.memoryReadOnly { Button(app.t("删除", "Delete"), role: .destructive) { deleting = item } }
            } label: {
                Image(systemName: "ellipsis").font(.title3)
            }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        }.padding(.horizontal, 16).padding(.vertical, 12)
            .printSurface(item.priority && item.finished == nil ? Aizuri.well : Aizuri.field, radius: 8)
            .overlay(alignment: .leading) {
                if item.priority && item.finished == nil {
                    Rectangle().fill(Aizuri.accent).frame(width: 3).padding(.vertical, 10)
                        .allowsHitTesting(false).accessibilityHidden(true)
                }
            }
    }
}

/// The negative diagonal is the fold of the sheet. A short translation moves
/// just the paper on hover, keeping the button and its hit region stationary.
private struct DispatchPlane: View {
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.isEnabled) private var enabled
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var hover = false

    var body: some View {
        Canvas { context, size in
            let scale = min(size.width, size.height) / 24
            context.scaleBy(x: scale, y: scale)
            var sheet = Path()
            sheet.move(to: CGPoint(x: 1, y: 10))
            sheet.addLine(to: CGPoint(x: 23, y: 1))
            sheet.addLine(to: CGPoint(x: 15, y: 23))
            sheet.addLine(to: CGPoint(x: 10, y: 14))
            sheet.addLine(to: CGPoint(x: 19, y: 5))
            sheet.addLine(to: CGPoint(x: 8, y: 12.8))
            sheet.closeSubpath()
            context.fill(sheet, with: .color(Aizuri.daylight))
            var fold = Path()
            fold.addLines([CGPoint(x: 9, y: 15), CGPoint(x: 11.2, y: 18.4), CGPoint(x: 8, y: 21)])
            fold.closeSubpath()
            context.fill(fold, with: .color(Aizuri.pale))
        }
        .frame(width: 18, height: 18)
        .offset(x: enabled && hover && !reduced ? 1.4 : 0, y: enabled && hover && !reduced ? -1.4 : 0)
        .frame(width: 31, height: 31)
        .background(enabled ? Aizuri.seal : Aizuri.azurite, in: .rect(cornerRadius: 7))
        .overlay {
            if contrast == .increased {
                RoundedRectangle(cornerRadius: 7).strokeBorder(Aizuri.ink, lineWidth: 1.5)
            }
        }
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .animation(reduced ? nil : .easeOut(duration: 0.15), value: hover)
    }
}

struct TodoEditor: View {
    @EnvironmentObject var app: OddotStore
    @Environment(\.dismiss) var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduced
    @FocusState private var writing: Bool
    @State private var failed = false
    @State private var fallbackDate: Date?
    @State var item: JournalTodo
    private var title: String { item.text.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var valid: Bool { !title.isEmpty && title.count <= 1600 }
    private var tint: Color { item.taskDomain == TopicArea.life.rawValue ? Aizuri.jade : app.accent }
    private func save() {
        guard !app.memoryReadOnly, valid else { return }
        var saved = item
        saved.text = title
        guard app.persist(saved) else { failed = true; return }
        app.flash(app.t("已保存到待办", "Saved to to-dos"))
        dismiss()
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            HStack {
                SheetHeading(app.t("待办详情", "To-do details"), "checkmark.circle.fill", tone: tint)
                Spacer()
                if item.privateTaskID != nil {
                    Label(app.t("私密", "Private"), systemImage: "lock.fill").foregroundStyle(Aizuri.secondary)
                }
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    TextField(app.t("需要做什么？", "What needs doing?"), text: $item.text, axis: .vertical)
                        .textFieldStyle(.plain).lineLimit(3...6)
                        .font(.system(size: 16, weight: .medium)).focused($writing)
                        .sheetInset().accessibilityLabel(app.t("待办内容", "To-do"))
                        .chatReturn { save() }
                    VStack(alignment: .leading, spacing: 11) {
                        HStack {
                            Label(app.t("任务类型", "Area"), systemImage: "square.grid.2x2")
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
                                Label(app.t("标为重要", "Mark as important"), systemImage: item.priority ? "flag.fill" : "flag")
                                    .foregroundStyle(item.priority ? Aizuri.accent : Aizuri.ink)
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
                                Label(app.t("设置截止时间", "Set due date"), systemImage: "calendar")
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
                }.padding(2).disabled(app.memoryReadOnly)
            }.scrollBounceBehavior(.basedOnSize)
            .animation(reduced ? nil : .smooth(duration: 0.2), value: item.due != nil)
            HStack(spacing: 10) {
                if app.memoryReadOnly {
                    SheetNote(app.dreamReadOnlyHint)
                } else if failed {
                    SheetNote(app.t("保存失败，请检查权限后重试。", "Couldn’t save. Check permissions and try again."), warning: true)
                } else if title.count > 1600 {
                    SheetNote(app.t("请精简至 1,600 字以内。", "Limit the text to 1,600 characters."), warning: true)
                }
                Spacer(minLength: 0)
                Button(app.t("取消", "Cancel")) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(app.t("保存", "Save")) { save() }
                    #if ODDOT_TODO_WINDOW_TEST
                    .windowTarget("save")
                    #endif
                    .keyboardShortcut(.defaultAction).buttonStyle(SheetPrimary()).disabled(app.memoryReadOnly || !valid)
            }.sheetControls()
        }
        .padding(22).sheetBounds(width: 488, height: 424).sheetTint(tint)
        .onAppear { writing = true }
    }
}

private struct TodoGuideHelp: View {
    @EnvironmentObject private var app: OddotStore
    var body: some View {
        VStack(alignment:.leading,spacing:11) {
            Text(app.t("待办是怎样更新的？","How do to-dos change?")).font(.headline)
            Label(app.t("私密任务只在本机显示，打开来源可查看隐私状态。","Private tasks stay on this Mac. Select the icon to see the privacy status."),systemImage:"lock.fill")
            Label(app.t("点击奇异点图标可查看来源，角标表示更多依据。","Select the Oddot icon to see the evidence. The badge counts additional references."),systemImage:"doc.text.magnifyingglass")
            Label(app.t("点「自动归档」查看奇异点建议完成的工作，确认后会同步更新任务和待办。","Open Auto-archive to review suggestions. Confirmation updates linked tasks and to-dos."),systemImage:"checkmark.seal")
            Label(app.t("可逐条确认或点「全部确认完成」。还在做的事请选「仍需跟进」。","Confirm individually or choose Confirm all. Use Keep open for work in progress."),systemImage:"info.circle")
        }.font(.callout).fixedSize(horizontal:false,vertical:true).padding(18).frame(width:350,alignment:.leading)
    }
}
