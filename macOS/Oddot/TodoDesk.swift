import SwiftUI

struct TodoDesk: View {
    @EnvironmentObject private var app: OddotStore
    @EnvironmentObject private var memories: MemoryStore

    var body: some View {
        // Keep the graph outside the planner observer. Typing into the assistant
        // should not re-index every visible person and project on each keypress.
        TodoWorkspace(planner: app.planner, index: TodoInspectionIndex(desk: app.desk, records: memories.allRecords))
    }
}
private struct TodoWorkspace: View {
    @ObservedObject var planner:TodoPlanner
    let index: TodoInspectionIndex
    @EnvironmentObject private var app: OddotStore
    @EnvironmentObject private var memories: MemoryStore
    @Environment(\.accessibilityReduceMotion) private var reduce
    @State private var filter = 0
    @State private var deleting: JournalTodo?
    @State private var day = Date()
    @State private var listRequest = 0
    @State private var selection: TodoSelection?
    @State private var help = false

    var body: some View {
        let now = Date()
        let records = memories.records
        let open = TaskSync.visible(records, app.desk, at: now, finished: false)
        let done = TaskSync.visible(records, app.desk, at: now, finished: true)
        let today = open.filter { $0.due.map { Calendar.current.isDateInToday($0) || $0 < now } ?? false }
        let completed = done.filter { $0.finished.map { Calendar.current.isDateInToday($0) } ?? false }.count
        let displayed = filter == 2 ? done : filter == 1 ? today : open
        let current = filter == 3 ? nil : displayed.first { $0.id == selection?.id }
        let job = filter == 3 ? planner.jobs.first { $0.id == selection?.id } : nil
        let showing = current != nil || job != nil

        GeometryReader { size in
            // The full-width composer and picker remain usable even when the
            // list narrows. On a small canvas, use a trailing overlay instead.
            let overlay = size.size.width < 680 || size.size.height < 465 || planner.expanded
            let width = overlay ? min(398, size.size.width) : min(430, max(314, size.size.width * 0.40))
            ZStack(alignment: .trailing) {
                VStack(alignment: .leading, spacing: 13) {
                    header(completed)
                    TodoAssistantPanel(planner: planner).padding(.horizontal, 4)
                    filters(open: open.count, today: today.count, done: done.count)
                    HStack(alignment: .top, spacing: 12) {
                        if filter == 3 {
                            ScheduleRows(planner: planner, selected: job?.id, index: index) { job, section in
                                selection = TodoSelection(id: job.id, focus: section)
                            }
                        } else if displayed.isEmpty {
                            empty.frame(maxWidth: .infinity, maxHeight: .infinity)
                        } else {
                            rows(displayed)
                        }
                        if showing && !overlay {
                            inspector(current, job).frame(width: width)
                        }
                    }
                }.disabled(overlay && showing).allowsHitTesting(!(overlay && showing)).accessibilityHidden(overlay && showing)
                if showing && overlay {
                    Aizuri.night.opacity(0.16).contentShape(Rectangle())
                        .onTapGesture { selection = nil }.accessibilityHidden(true)
                    inspector(current, job).frame(width: width)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .animation(reduce ? nil : .easeInOut(duration: 0.17), value: showing)
            .onChange(of: showing) { _, visible in if !visible { selection = nil } }
        }
        .padding(.top, 6).frame(maxWidth: showing ? 1160 : 895, maxHeight: .infinity, alignment: .top)
        .sheet(item: Binding(get: {planner.largeChat ? nil:planner.draft},set:{if !planner.largeChat {planner.draft=$0}})) { job in
            ScheduleEditor(planner:planner,job:job)
        }
        .onChange(of: planner.showScheduled, initial: true) { _, show in
            guard show else { return }
            let requested = planner.selected
            showList(3)
            if let id = requested, planner.jobs.contains(where: { $0.id == id }) {
                selection = TodoSelection(id: id, focus: .result)
            }
            planner.selected = nil
            planner.showScheduled = false
        }
        .onChange(of: app.todoInspectionID, initial: true) { _, value in
            guard let id = value else { return }
            defer { app.todoInspectionID = nil }
            if open.contains(where: { $0.id == id }) { showList(0) }
            else if done.contains(where: { $0.id == id }) { showList(2) }
            else { app.flash(app.t("待办已移除", "This to-do has been removed.")); return }
            selection = TodoSelection(id: id, focus: .overview)
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in day = Date() }
        .alert(
            app.t("删除这项待办？", "Delete this to-do?"),
            isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), presenting: deleting
        ) { item in
            Button(app.t("取消", "Cancel"), role: .cancel) {}
            Button(app.t("删除", "Delete"), role: .destructive) {
                guard !app.memoryReadOnly, item.privateTaskID == nil, live(item) != nil else { return }
                app.discardTodo(item)
            }
        }
        .onChange(of: app.desk.todos.map(\.id)) { old, new in
            // Background additions shouldn't close a preview or override a
            // search/Dreaming jump delivered with the same desk update.
            guard selection == nil, app.todoInspectionID == nil, filter != 3 else { return }
            let previous = Set(old)
            if new.contains(where: { !previous.contains($0) }) { showList(0) }
        }
    }

    private func showList(_ index: Int) {
        selection = nil
        filter = index
        listRequest += 1
    }

    @ViewBuilder private func inspector(_ item: JournalTodo?, _ job: TodoSchedule?) -> some View {
        if let selection {
            TodoInspector(selection: selection, inspection: item.map(index.inspect), job: job,
                          scheduleMentions: job.map { index.mentions(in: $0.prompt) } ?? [],
                          change: { self.selection?.focus = $0 }, close: { self.selection = nil },
                          edit: {
                              if let item { edit(item) }
                              if let job, !job.running, planner.jobs.contains(job) { planner.draft = job }
                          }, chat: { if let item { chat(item) } })
                .id(selection.id)
                .transition(reduce ? .identity : .move(edge: .trailing).combined(with: .opacity))
        }
    }

    private func live(_ item: JournalTodo) -> JournalTodo? {
        let rows = TaskSync.visible(memories.records, app.desk, at: Date(), finished: item.finished != nil)
        guard rows.contains(item) else {
            app.flash(app.t("待办已变化，请重新查看。", "The to-do changed. Review it again."))
            return nil
        }
        // A grouped action aggregates proofs and ranking only for display.
        return item.privateTaskID == nil ? app.desk.todos.first(where: { $0.id == item.id }) : item
    }

    private func edit(_ item: JournalTodo) {
        guard !app.memoryReadOnly, let original = live(item) else { return }
        app.editTodo = original
    }

    private func chat(_ item: JournalTodo) {
        guard live(item) != nil else { return }
        let snapshot = TodoInspectionIndex(desk: app.desk, records: memories.allRecords).inspect(item)
        guard snapshot.allowsChat(app) else { return }
        app.sendToOddot(item)
    }

    private func header(_ completed: Int) -> some View {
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

    private func filters(open: Int, today: Int, done: Int) -> some View {
        HStack(spacing: 8) {
            Picker(app.t("筛选", "Filter"), selection: Binding(get: { filter }, set: showList)) {
                Text(app.t("未完成", "Open") + "  \(open)").tag(0)
                Text(app.t("今天与逾期", "Today & overdue") + "  \(today)").tag(1)
                Text(app.t("已完成", "Done") + "  \(done)").tag(2)
                Text(app.t("定时任务","Scheduled")+"  \(planner.jobs.count)").tag(3)
            }.labelsHidden().pickerStyle(.segmented).controlSize(.large).tourTarget(.scheduled)
                .fixedSize(horizontal: true, vertical: false)
            Spacer(minLength: 0)
            if filter != 3 && (filter == 2 ? done : filter == 1 ? today : open) > 0 {
                ViewThatFits(in: .horizontal) {
                    Text(filter == 2 ? app.t("最近完成", "Latest first") : app.t("按重要程度与进度排序", "Priority and progress"))
                        .font(.caption).foregroundStyle(Aizuri.secondary).fixedSize()
                    Color.clear.frame(width: 0, height: 0)
                }
            }
            Button { help.toggle() } label: {
                Image(systemName: "questionmark.circle").foregroundStyle(Aizuri.secondary)
            }.buttonStyle(.plain).accessibilityLabel(app.t("待办说明", "About to-dos"))
                .popover(isPresented: $help) { TodoGuideHelp() }
        }.padding(.horizontal, 5)
    }

    private func rows(_ displayed: [JournalTodo]) -> some View {
        ScrollViewReader { scroll in
            ScrollView {
                LazyVStack(spacing: 6) {
                    ForEach(displayed) { item in
                        row(index.inspect(item)).id(item.id)
                    }
                }.padding(.vertical, 2).padding(.horizontal, 4)
            }
            .onChange(of: selection?.id, initial: true) { _, id in
                if let id { scroll.scrollTo(id) }
            }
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

    private func row(_ info: TodoInspection) -> some View {
        let item = info.item
        let selected = selection?.id == item.id
        let important = item.priority && item.finished == nil
        let inspect: (TodoFocus) -> Void = { selection = TodoSelection(id: item.id, focus: $0) }
        let toggleHint = item.proposedCompletion == nil
            ? app.t("切换完成状态", "Toggle completion") : app.t("确认已完成", "Confirm completion")
        let expand = app.t("展开待办", "Inspect to-do")
        let preview = app.t("预览 Work 草稿", "Preview Work draft")
        return HStack(spacing: 8) {
            Button {
                guard !app.memoryReadOnly, var updated = live(item) else { return }
                if item.proposedCompletion != nil {
                    app.resolveCompletion(item, completed: true)
                    return
                }
                updated.finished = item.finished == nil ? Date() : nil
                if app.persist(updated) { app.syncTasks() }
            } label: {
                Image(systemName: item.finished == nil ? "square" : "checkmark.square.fill")
                    .font(.system(size: 19, weight: .regular)).frame(width: 24, height: 30)
                    .foregroundStyle(item.finished == nil ? Aizuri.secondary : Aizuri.jade)
            }.buttonStyle(.plain).disabled(app.memoryReadOnly)
                #if ODDOT_TODO_WINDOW_TEST
                .windowTarget("toggle")
                #endif
                .help(toggleHint).accessibilityLabel(toggleHint + " · " + info.title)
            TodoSourceButton(inspection: info) { inspect(.sources) }
            TodoRowSummary(inspection: info, inspect: inspect)
            Button { inspect(.work) } label: {
                DispatchPlane()
            }.buttonStyle(.plain)
                #if ODDOT_TODO_WINDOW_TEST
                .windowTarget("workPreview")
                #endif
                .accessibilityIdentifier("todo.work.preview." + item.id.uuidString)
                .accessibilityLabel(preview).help(preview)
            Menu {
                Button(app.t("编辑", "Edit"), systemImage: "pencil") { edit(item) }.disabled(app.memoryReadOnly)
                Button(app.t("添加到奇异点聊天", "Add to Oddot chat"), systemImage: "bubble.left") { chat(item) }
                    .disabled(!info.allowsChat(app))
                Button(app.t("在任务中查看", "Open in Tasks"), systemImage: "square.stack.3d.up") {
                    guard live(item) != nil else { return }
                    app.syncTasks()
                    let id = item.privateTaskID ?? app.desk.taskPairs?.first {
                        $0.todo == item.id && $0.muted != true
                    }?.task ?? item.id
                    app.taskDestination = TaskDestination(task: id, sample: false)
                    app.navigate(.topic(.tasks))
                }
                if item.privateTaskID == nil && !app.memoryReadOnly {
                    Divider()
                    Button(app.t("删除", "Delete"), systemImage: "trash", role: .destructive) { deleting = item }
                }
            } label: {
                Image(systemName: "ellipsis").font(.title3).frame(width: 22, height: 28)
            }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .accessibilityLabel(app.t("更多待办操作", "More to-do actions"))
            Button {
                if selected { selection = nil } else { inspect(.overview) }
            } label: {
                Image(systemName: selected ? "chevron.left" : "chevron.right")
                    .font(.system(size: 12, weight: .semibold)).frame(width: 21, height: 32)
                    .foregroundStyle(selected ? Aizuri.accent : Aizuri.caption).contentShape(Rectangle())
            }.buttonStyle(.plain)
                .accessibilityLabel((selected ? app.t("收起待办", "Collapse to-do") : expand) + " · " + info.title)
                .help(selected ? app.t("收起待办", "Collapse to-do") : expand)
        }.padding(.leading, 12).padding(.trailing, 6).padding(.vertical, 11)
            .background {
                // Keep the corner in the row's existing tap target, behind all controls.
                Color.clear.overlay(alignment: .topLeading) {
                    if important || info.locked {
                        TodoCornerBands(important: important, localOnly: info.locked)
                    }
                }.contentShape(Rectangle()).onTapGesture { inspect(.overview) }
            }
            .printSurface(selected ? Aizuri.selected : important ? Aizuri.well : Aizuri.field,
                          radius: 8, focused: selected)
            .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// The solid and split bands stay distinct even without color.
private struct TodoCornerBands: View {
    @EnvironmentObject private var app: OddotStore
    @Environment(\.colorScheme) private var scheme
    let important: Bool
    let localOnly: Bool

    private var label: String {
        if important && localOnly { return app.t("重要 · 仅限本机", "Important · Local only") }
        return important ? app.t("重要", "Important") : app.t("仅限本机", "Local only")
    }

    private func band(_ start: CGFloat, _ end: CGFloat) -> Path {
        Path { path in
            path.move(to: CGPoint(x: start, y: 0))
            path.addLine(to: CGPoint(x: end, y: 0))
            path.addLine(to: CGPoint(x: 0, y: end))
            path.addLine(to: CGPoint(x: 0, y: start))
            path.closeSubpath()
        }
    }

    var body: some View {
        let side: CGFloat = important && localOnly ? 28 : 21
        ZStack {
            if important {
                band(8, localOnly ? 16 : 21)
                    .fill(Color(cgColor: Aizuri.pigment(scheme == .dark ? 0xFF926C : 0xCD411C)))
            }
            if localOnly {
                let start: CGFloat = important ? 18 : 11
                let blue = Color(cgColor: Aizuri.pigment(scheme == .dark ? 0x63D1F5 : 0x006D9F))
                band(start, start + 4).fill(blue)
                band(start + 6, start + 10).fill(blue)
            }
        }
        .frame(width: side, height: side)
        .accessibilityElement(children: .ignore).accessibilityAddTraits(.isImage)
        .accessibilityLabel(label)
        .help(label)
    }
}

private struct TodoRowSummary: View {
    @EnvironmentObject private var app: OddotStore
    let inspection: TodoInspection
    let inspect: (TodoFocus) -> Void
    private var item: JournalTodo { inspection.item }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                if let reference = app.todoReference(item) {
                    TodoReferenceButton(reference: reference)
                        #if ODDOT_TODO_WINDOW_TEST
                        .windowTarget("todoRowReference", value: reference)
                        #endif
                }
                TodoLinkedTitle(title: inspection.title, connections: inspection.titleLinks, inspect: inspect)
                    .font(.system(size: 14, weight: item.priority ? .semibold : .medium))
                    .foregroundStyle(item.finished == nil ? Aizuri.ink : Aizuri.caption)
                    .strikethrough(item.finished != nil).lineLimit(3)
                    #if ODDOT_TODO_WINDOW_TEST
                    .windowTarget("inspect")
                    #endif
            }
            if item.due != nil || !inspection.connections.isEmpty || item.proposedCompletion != nil {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 5) {
                        if let due = item.due {
                            let date = due.formatted(Date.FormatStyle().month().day().hour().minute().locale(app.locale))
                            let late = due < Date() && item.finished == nil
                            chip(date, icon: late ? "exclamationmark.circle" : "calendar",
                                 color: late ? Aizuri.danger : Aizuri.lake, focus: .timing)
                                .accessibilityLabel((late ? app.t("已逾期", "Overdue") : app.t("截止时间", "Due")) + " · " + date)
                        }
                        if item.proposedCompletion != nil {
                            chip(app.t("待确认", "Review"), icon: "checkmark.seal", color: Aizuri.warning, focus: .overview)
                        }
                        ForEach(inspection.badges) { link in
                            chip(link.title, icon: link.symbol, color: link.record?.category.color ?? Aizuri.jade, focus: link.id)
                                .accessibilityLabel(link.kind(app.english) + " · " + link.title)
                        }
                    }
                }.scrollBounceBehavior(.basedOnSize)
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private func chip(_ text: String, icon: String, color: Color, focus: TodoFocus) -> some View {
        Button { inspect(focus) } label: {
            Label(text, systemImage: icon).lineLimit(1).font(.caption.weight(.medium)).foregroundStyle(color)
                .frame(maxWidth: 165).padding(.horizontal, 7).frame(height: 23)
                .background(color.opacity(0.10), in: .rect(cornerRadius: 5))
                .contentShape(Rectangle())
        }.buttonStyle(.plain).help(text)
    }
}

/// Attach each highlight to its actual text runs, including wrapped runs. The
/// ordinary title and the highlights are separate keyboard actions. No URLs or
/// guesses about glyph widths are needed to route a click.
struct TodoLinkedTitle: View {
    @EnvironmentObject private var app: OddotStore
    let title: String
    var connections: [TodoConnection] = []
    let inspect: (TodoFocus) -> Void

    private struct Target: TextAttribute { let index: Int }
    private struct Hit {
        let index: Int
        let rect: CGRect
        let first: Bool
    }

    var body: some View {
        let marks = TodoMark.matches(title, connections: connections)
        let label = Button { inspect(.overview) } label: {
            markup(marks).multilineTextAlignment(.leading).contentShape(Rectangle())
        }.buttonStyle(.plain)
        if marks.isEmpty {
            label
        } else {
            label.overlayPreferenceValue(Text.LayoutKey.self) { layouts in
                GeometryReader { proxy in
                    let hits = targets(in: layouts, proxy: proxy)
                    ForEach(hits.indices, id: \.self) { i in
                        let hit = hits[i]
                        if marks.indices.contains(hit.index) {
                            let mark = marks[hit.index]
                            Button { inspect(mark.focus) } label: {
                                Color.clear.frame(width: hit.rect.width, height: hit.rect.height)
                                    .contentShape(Rectangle())
                            }.buttonStyle(.plain)
                                .focusable(hit.first).accessibilityHidden(!hit.first)
                                .accessibilityLabel(String(title[mark.range]))
                                .position(x: hit.rect.midX, y: hit.rect.midY)
                        }
                    }
                }
            }
        }
    }

    private func targets(in layouts: Text.LayoutKey.Value, proxy: GeometryProxy) -> [Hit] {
        var result: [Hit] = []
        var seen = Set<Int>()
        for layout in layouts {
            let origin = proxy[layout.origin]
            for line in layout.layout {
                for run in line {
                    guard let target = run[Target.self] else { continue }
                    let rect = run.typographicBounds.rect.offsetBy(dx: origin.x, dy: origin.y)
                    result.append(Hit(index: target.index, rect: rect, first: seen.insert(target.index).inserted))
                }
            }
        }
        return result
    }

    private func markup(_ marks: [TodoMark]) -> Text {
        guard !marks.isEmpty else { return Text(verbatim: title.isEmpty ? app.t("未命名", "Untitled") : title) }
        var result = Text(verbatim: "")
        var cursor = title.startIndex
        for (index, mark) in marks.prefix(64).enumerated() {
            let before = Text(verbatim: String(title[cursor..<mark.range.lowerBound]))
            var span = AttributedString(title[mark.range])
            let color = mark.focus == .timing ? Aizuri.lake : Aizuri.jade
            span.foregroundColor = color
            span.backgroundColor = color.opacity(0.12)
            span.underlineStyle = .single
            let link = Text(span).customAttribute(Target(index: index))
            result = Text("\(result)\(before)\(link)")
            cursor = mark.range.upperBound
        }
        return Text("\(result)\(Text(verbatim: String(title[cursor...])))")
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
                SheetHeading(item.privateTaskID != nil || app.desk.todos.contains(where: { $0.id == item.id })
                             ? app.t("编辑待办", "Edit to-do") : app.t("新建待办", "New to-do"),
                             "checkmark.circle.fill", tone: tint)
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
            Label {
                Text(app.t("红橙实带表示重要，完成后隐藏。", "A solid red-orange band marks an important to-do until it’s done."))
            } icon: {
                TodoCornerBands(important: true, localOnly: false).accessibilityHidden(true)
            }
            Label {
                Text(app.t("青蓝双线表示仅限本机。私密编号（如 #P1）只用于本机搜索（⌘K）。",
                           "Twin blue lines mean local only. Use private numbers like #P1 only in local search (⌘K)."))
            } icon: {
                TodoCornerBands(important: false, localOnly: true).accessibilityHidden(true)
            }
            Label(app.t("点普通编号复制引用，在聊天里问“待办 #12 什么时候到期？”排序或完成后编号不变。",
                        "Click a regular number to copy it, then ask “When is to-do #12 due?” Numbers stay the same after sorting or completion."),
                  systemImage: "number")
            Label(app.t("点击待办或高亮项，在右侧核对任务、时间和关联。","Select a row or a highlight to inspect the task, dates and links."),systemImage:"sidebar.right")
            Label(app.t("纸飞机可预览 Work 草稿。要添加到奇异点聊天，请选更多操作。","The paper plane previews a Work draft. Use More to add the task to Oddot chat."),systemImage:"paperplane")
            Label(app.t("点击奇异点图标可查看来源和隐私状态，角标表示更多依据。","Select the Oddot icon to check sources and privacy. The badge counts additional references."),systemImage:"doc.text.magnifyingglass")
            Label(app.t("点「自动归档」查看奇异点建议完成的工作，确认后会同步更新任务和待办。","Open Auto-archive to review suggestions. Confirmation updates linked tasks and to-dos."),systemImage:"checkmark.seal")
            Label(app.t("可逐条确认或点「全部确认完成」。还在做的事请选「仍需跟进」。","Confirm individually or choose Confirm all. Use Keep open for work in progress."),systemImage:"info.circle")
        }.font(.callout).fixedSize(horizontal:false,vertical:true).padding(18).frame(width:350,alignment:.leading)
    }
}
