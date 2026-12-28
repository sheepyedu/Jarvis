import OddotMobileCore
import SwiftUI

struct MobileTodoView: View {
    @Environment(MobileAppStore.self) private var app
    @State private var filter = 0
    @State private var editing: MobileTodo?
    @FocusState private var focused: Bool

    private var rows: [MobileTodo] {
        let tomorrow =
            Calendar.current.date(byAdding: .day, value: 1, to: Calendar.current.startOfDay(for: Date())) ?? Date()
        return app.data.todos.filter {
            if filter == 2 { return $0.isFinished }
            return !$0.isFinished && (filter == 0 || ($0.due ?? .distantFuture) < tomorrow)
        }.sorted { a, b in
            a.priority != b.priority ? a.priority : (a.due ?? .distantFuture) < (b.due ?? .distantFuture)
        }
    }
    private func add() {
        guard !app.todoDraft.clean.isEmpty, app.submit("todo.create", ["text": .string(app.todoDraft.clean)]) != nil else { return }
        filter = 0
        app.todoDraft = ""
        focused = false
    }

    var body: some View {
        @Bindable var app = app
        ScrollPage {
            HStack(spacing: 4) {
                TextField(app.t("添加待办", "Add a to-do"), text: $app.todoDraft).focused($focused)
                    .accessibilityIdentifier("todo.input").submitLabel(.done).onSubmit(add).padding(.leading, 14)
                GlyphButton("plus.circle.fill", app.t("添加", "Add"), action: add).foregroundStyle(app.accent)
                    .disabled(app.todoDraft.clean.isEmpty).accessibilityIdentifier("todo.add")
            }.padding(5).glass(27).tourTarget(2)
            let names = [app.t("未完成", "Open"), app.t("今天与逾期", "Due & overdue"), app.t("已完成", "Done")]
            Picker(app.t("筛选待办", "Filter to-dos"), selection: $filter) {
                ForEach(names.indices, id: \.self) { i in
                    Text(names[i]).tag(i).accessibilityIdentifier("todo.filter.\(i)")
                }
            }.pickerStyle(.segmented).labelsHidden()
            if filter != 2, let item = rows.first(where: { $0.proposedCompletion != nil }),
                let proposal = item.proposedCompletion
            {
                VStack(alignment: .leading, spacing: 9) {
                    Label(app.t("整理时发现一项可能已完成", "Dreaming found a possible completion"), systemImage: "moon.stars.fill")
                        .font(.subheadline.weight(.semibold)).foregroundStyle(.indigo)
                    Text(item.text).font(.headline)
                    Text(proposal.reason).font(.subheadline).foregroundStyle(.secondary)
                    HStack(spacing: 22) {
                        ForEach([true, false], id: \.self) { accept in
                            Button(accept ? app.t("采纳完成", "Mark done") : app.t("忽略", "Dismiss")) {
                                app.submit(
                                    "todo.resolve_proposal",
                                    [
                                        "todo_id": .string(item.id), "signature": .string(proposal.signature),
                                        "accept": .bool(accept),
                                    ], rev: item.rev)
                            }.hitArea().foregroundStyle(accept ? app.accent : Color.secondary)
                        }
                    }.font(.subheadline.weight(.semibold))
                }.tile()
            }
            if rows.isEmpty {
                EmptyHint(app.t("这里暂时没有待办。", "Nothing on this list yet."))
            } else {
                VStack(spacing: 0) {
                    ForEach(rows) { row in
                        HStack(alignment: .center, spacing: 0) {
                            GlyphButton(
                                row.isFinished ? "checkmark.circle.fill" : "circle",
                                (row.isFinished ? app.t("重新打开", "Reopen") : app.t("标为完成", "Complete")) + " · " + row.text
                            ) {
                                update(row, ["finished": .bool(!row.isFinished)])
                            }.foregroundStyle(row.isFinished ? app.accent : Color.secondary)
                                .accessibilityIdentifier("todo.toggle." + row.id)
                            Button {
                                editing = row
                            } label: {
                                VStack(alignment: .leading, spacing: 7) {
                                    Text(row.text).strikethrough(row.isFinished).multilineTextAlignment(.leading)
                                    HStack(spacing: 7) {
                                        if let due = row.due {
                                            Label(
                                                due.formatted(
                                                    .dateTime.month().day().hour().minute().locale(
                                                        app.english
                                                            ? Locale(identifier: "en_US") : Locale(identifier: "zh_CN"))
                                                ), systemImage: "clock"
                                            )
                                            .foregroundStyle(due < Date() && !row.isFinished ? Color.red : .secondary)
                                        }
                                        Text(row.taskDomain ?? (row.dreamManaged == true ? "Dreaming" : app.t("奇异点", "Oddot")))
                                            .foregroundStyle(.secondary)
                                    }.font(.caption)
                                }.padding(.vertical, 14).frame(maxWidth: .infinity, minHeight: 50, alignment: .leading)
                                    .contentShape(Rectangle())
                            }.buttonStyle(.plain).accessibilityIdentifier("todo.edit." + row.id)
                            GlyphButton(row.priority ? "flag.fill" : "flag",
                                        (row.priority ? app.t("取消重点", "Unflag") : app.t("标为重点", "Flag")) + " · " + row.text) {
                                update(row, ["priority": .bool(!row.priority)])
                            }.foregroundStyle(row.priority ? Color.orange : .secondary.opacity(0.65))
                                .accessibilityIdentifier("todo.priority." + row.id)
                        }
                        if row.id != rows.last?.id { Divider().padding(.leading, 44) }
                    }
                }.tile(padding: 6)
            }
        }
        .sheet(item: $editing) { row in
            TodoEditor(row: row) { patch in update(row, patch) }.oddotSheet()
        }
    }
    @discardableResult private func update(_ row: MobileTodo, _ patch: MobileBody) -> Bool {
        app.submit("todo.update", ["todo_id": .string(row.id), "patch": .object(patch)], rev: row.rev) != nil
    }
}

private struct TodoEditor: View {
    @Environment(MobileAppStore.self) private var app
    @Environment(\.dismiss) private var dismiss
    let row: MobileTodo
    var save: (MobileBody) -> Bool
    @State private var title = ""
    @State private var date = Date()
    @State private var scheduled = false
    var body: some View {
        VStack {
            SheetHeader(app.t("编辑待办", "Edit to-do"))
            Form {
                TextField(app.t("事项", "Title"), text: $title, axis: .vertical)
                Toggle(app.t("设置截止时间", "Due date"), isOn: $scheduled)
                if scheduled { DatePicker(app.t("截止", "Due"), selection: $date) }
            }.scrollContentBackground(.hidden).background(Color.paper)
            Button {
                var patch: MobileBody = [:]
                if title.clean != row.text { patch["text"] = .string(title.clean) }
                if (scheduled ? date : nil) != row.due {
                    patch["due"] = scheduled ? .string(date.formatted(.iso8601)) : .null
                }
                if patch.isEmpty || save(patch) { dismiss() }
            } label: {
                Label(app.t("保存", "Save"), systemImage: "checkmark")
            }.actionStyle(.approve).disabled(title.clean.isEmpty).padding()
        }.onAppear {
            title = row.text
            scheduled = row.due != nil
            date = row.due ?? Date()
        }
    }
}
