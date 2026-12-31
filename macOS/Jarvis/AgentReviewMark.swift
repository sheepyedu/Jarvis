import SwiftUI

/// A single local queue shared by Projects, Tasks and To-dos. A task and its
/// reminder can have different UUIDs. Only explicit links join the two.
struct ArchiveSuggestion: Identifiable, Equatable {
    enum Key: Hashable { case project(UUID), task(UUID), todo(UUID), group(UUID) }
    let id: Key
    let proposal: TodoCompletionProposal
    let records: [MemoryRecord]
    let todos: [JournalTodo]

    var title: String { todos.first?.displayAction ?? records.first?.title ?? "" }
    var isPrivate: Bool { records.contains(where: \.isPrivate) }
    var isProject: Bool { records.first?.category == .projects }
    var includesReminder: Bool { !todos.isEmpty || records.contains { $0.privateReminder != nil } }

    static func pending(_ records: [MemoryRecord], _ desk: PersonalDesk) -> [Self] {
        let live = records.filter { !$0.isFrozen }
        let tasks = live.filter { $0.category == .tasks && $0.state < 4 }
        let open = desk.todos.filter { $0.finished == nil && $0.privateTaskID == nil }
        let todoKeys = Dictionary(open.map { ($0.id, $0.actionGroup.map(Key.group) ?? .todo($0.id)) },
                                  uniquingKeysWith: { a,_ in a })
        var paired: [UUID:Key] = [:]
        for item in desk.taskPairs ?? [] where item.muted != true && !item.done {
            paired[item.task] = todoKeys[item.todo]
        }
        let keyedTodos = Dictionary(grouping: open) { todoKeys[$0.id] ?? .todo($0.id) }
        var keyedRows = Dictionary(grouping: tasks) { row in
            row.isPrivate ? Key.task(row.id) : paired[row.id] ?? .task(row.id)
        }
        for row in live where row.category == .projects && row.state < 3 && row.finishProposal != nil {
            // A new action linked after the suggestion makes the project ineligible.
            guard !tasks.contains(where: { row.links.contains($0.id) || $0.links.contains(row.id) }) else { continue }
            keyedRows[.project(row.id)] = [row]
        }
        var result: [Self] = []
        for key in Set(keyedRows.keys).union(keyedTodos.keys) {
            let work = keyedRows[key] ?? []
            let items = keyedTodos[key] ?? []
            var proposals = items.compactMap(\.proposedCompletion) + work.compactMap(\.finishProposal)
            proposals += work.compactMap { $0.isPrivate ? $0.privateReminder?.proposedCompletion : nil }
            guard let latest = proposals.max(by: { $0.at < $1.at }) else { continue }
            result.append(Self(id: key, proposal: latest,
                records: work.sorted { $0.id.uuidString < $1.id.uuidString },
                todos: items.sorted { $0.id.uuidString < $1.id.uuidString }))
        }
        return result.sorted {
            if $0.proposal.at != $1.proposal.at { return $0.proposal.at > $1.proposal.at }
            if $0.title != $1.title { return $0.title < $1.title }
            return $0.proposal.signature < $1.proposal.signature
        }
    }

    /// Revalidate all shown items on the transaction snapshot. The event
    /// queue may have changed while the sheet was open.
    static func resolve(_ selected: [Self], complete: Bool, rows: inout [MemoryRecord],
                        desk: inout PersonalDesk, at now: Date) throws {
        let current = Dictionary(uniqueKeysWithValues: pending(rows, desk).map { ($0.id, $0) })
        guard !selected.isEmpty, Set(selected.map(\.id)).count == selected.count,
              selected.allSatisfy({ current[$0.id] == $0 })
        else { throw DreamTransaction.Failure.conflict }
        let todoIDs = Set(selected.flatMap(\.todos).map(\.id))
        let recordIDs = Set(selected.flatMap(\.records).map(\.id))
        for i in desk.todos.indices where todoIDs.contains(desk.todos[i].id) {
            var todo = desk.todos[i]
            todo.resolveProposal(completed: complete, at: now)
            if complete { desk.trackTodo(todo, assistant: false) }
            desk.todos[i] = todo
        }
        let prior = rows
        _ = TaskSync.clearObsoleteSuggestions(&rows)
        for i in rows.indices where recordIDs.contains(rows[i].id) {
            var row = rows[i]
            if let signature = row.finishProposal?.signature { row.rejectedFinish = signature }
            row.finishProposal = nil
            if row.isPrivate {
                row.privateReminder?.resolveProposal(completed: complete, at: now)
            }
            if complete {
                row.state = row.category == .projects ? 3 : 4
                row.dreamManaged = nil
                row.updated = now
            }
            rows[i] = row
        }
        desk.record(JarvisChange.memoryChanges(prior, rows, assistant: false))
        _ = TaskSync.reconcile(&rows, &desk, at: now)
    }
}

struct AutoArchiveButton: View {
    @EnvironmentObject private var app: JarvisStore
    @EnvironmentObject private var memory: MemoryStore
    @State private var presented = false
    var body: some View {
        let count = ArchiveSuggestion.pending(memory.records, app.desk).count
        Button { presented = true } label: {
            HStack(spacing: 6) {
                Image(deskIcon: "checkmark.seal")
                Text(app.t("自动归档", "Auto-archive"))
                Text(String(count)).monospacedDigit().contentTransition(.numericText())
                    .foregroundStyle(count > 0 ? app.accent : Color.secondary)
            }
        }.buttonStyle(QuietPill(compact: true)).fixedSize()
            .help(app.t("核对 MemoraX Work 发现的已完成工作", "Review work MemoraX Work thinks is complete"))
            .accessibilityIdentifier("archive.open")
            .deskSheet(isPresented: $presented) { AutoArchiveSheet() }
    }
}

struct AutoArchiveSheet: View {
    @EnvironmentObject private var app: JarvisStore
    @EnvironmentObject private var memory: MemoryStore
    @Environment(\.deskDismiss) private var dismiss
    @State private var issue: String?
    private func resolve(_ selection: [ArchiveSuggestion], completed: Bool) {
        do {
            try DreamTransaction.reviewArchive(selection, complete: completed, app: app, library: memory)
            issue = nil
        } catch DreamTransaction.Failure.conflict {
            issue = app.t("清单刚刚有更新，请核对后再确认。", "The list has changed. Check it again before confirming.")
        } catch {
            issue = app.t("保存失败，请稍后重试。", "Could not save. Please try again.")
        }
    }
    var body: some View {
        let rows = ArchiveSuggestion.pending(memory.records, app.desk)
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                SheetHeading(app.t("自动归档", "Auto-archive") + "  \(rows.count)", "checkmark.seal", tone: .indigo)
                Spacer()
                DeskPanelClose(app.t("关闭", "Close")) { dismiss() }
            }
            Text(app.t("MemoraX Work 认为这些工作可能已经完成。确认后，项目、任务和待办中的对应记录会一起更新。选择「仍需跟进」可保留当前进度。",
                       "Review work MemoraX Work thinks is done. Confirming updates matching entries in Projects, Tasks and To-dos. Choose Keep open to preserve progress."))
                .deskFont(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if rows.isEmpty {
                ContentUnavailableView(app.t("暂无待确认的工作", "Nothing to review"), deskIcon: "checkmark.seal",
                    description: Text(app.t("下次整理发现完成线索时，你可以在这里核对。", "Suggestions from future reviews will appear here.")))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .multilineTextAlignment(.center)
            } else {
                DeskScrollView {
                    LazyVStack(spacing: 10) {
                        ForEach(rows) { entry in suggestion(entry) }
                    }.padding(.trailing, 3)
                }.deskSheetScroll()
            }
            if let issue { Text(issue).deskFont(.callout).foregroundStyle(.orange) }
            HStack {
                Text(app.t("同一件事只计一次", "Linked items count once")).deskFont(.caption).foregroundStyle(.secondary)
                Spacer()
                Button(app.t("全部确认完成", "Confirm all") + "  \(rows.count)") { resolve(rows, completed: true) }
                    .buttonStyle(.deskPrimary).disabled(rows.isEmpty)
                    .accessibilityIdentifier("archive.acceptAll")
            }.deskSheetFooter(outerInset: DeskSurfaceStyle.contentInset)
        }.padding(DeskSurfaceStyle.contentInset).sheetBounds(width: 590, height: 520)
    }
    private func suggestion(_ entry: ArchiveSuggestion) -> some View {
        let candidate = entry.proposal
        let label = entry.isProject ? app.t("项目", "Project") :
            entry.includesReminder ? app.t("任务与待办", "Task & to-do") : app.t("任务", "Task")
        return VStack(alignment: .leading, spacing: 9) {
            HStack {
                let category: MemoryCategory = entry.isProject ? .projects : .tasks
                category.artworkLabel(label).foregroundStyle(app.accent)
                if entry.isPrivate { Image(deskIcon: "lock.fill") }
                Spacer()
                Text(candidate.at.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened).locale(app.locale)))
            }.deskFont(.caption).foregroundStyle(.secondary)
            Text(verbatim: entry.title).deskFont(.body.weight(.semibold)).fixedSize(horizontal: false, vertical: true)
            if !candidate.reason.isEmpty {
                Text(verbatim: candidate.reason).deskFont(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            }
            HStack {
                Text(candidate.sources.map { id in
                    id == "wechat" ? app.t("微信", "WeChat") : TrackingPolicy.name(id, app.english)
                }.joined(separator: " · ")).deskFont(.caption).foregroundStyle(.secondary).lineLimit(1)
                Spacer()
                Button(app.t("仍需跟进", "Keep open")) { resolve([entry], completed: false) }
                Button(app.t("确认完成", "Confirm")) { resolve([entry], completed: true) }
                    .accessibilityIdentifier("archive.confirm")
            }.deskActionGroup()
        }.padding(15)
        .deskCard(14, lightFill: Color.primary.opacity(0.043), lightBorder: Color.clear)
    }
}
