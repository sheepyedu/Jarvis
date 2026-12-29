import SwiftUI

struct DreamStartControl: View {
    @EnvironmentObject var app: OddotStore
    let next: Date?
    let disabled: Bool
    let paused: Bool
    let running: Bool
    let setup: Bool
    let start: () -> Void
    var body: some View {
        HStack(spacing: 10) {
            if let next, !paused, !setup {
                TimelineView(.periodic(from: .now, by: 15)) { tick in
                    let time = next.formatted(Date.FormatStyle().hour().minute().locale(app.locale))
                    let remaining = max(0, Int(ceil(next.timeIntervalSince(tick.date) / 60)))
                    VStack(alignment: .trailing, spacing: 2) {
                        Text(app.t("下次自动整理 ", "Next pass ") + time).font(.callout.weight(.medium))
                        Text(
                            remaining == 0
                                ? app.t("等待执行", "Due now") : app.t("还有 \(remaining) 分钟", "In \(remaining) min")
                        )
                        .font(.caption).foregroundStyle(Aizuri.secondary)
                    }.monospacedDigit().fixedSize()
                }
            }
            Button(action: start) {
                Label(
                    setup
                        ? app.t("首次整理", "First pass")
                        : running ? app.t("整理中", "Running")
                        : paused ? app.t("恢复整理", "Resume") : app.t("立即整理", "Run now"), systemImage: "sparkles"
                )
                .lineLimit(1).fixedSize()
            }.buttonStyle(QuietPill(compact: true)).disabled(disabled)
                .accessibilityIdentifier("dream.start").tourTarget(.dream)
                .help(app.t("检查新资料和遗漏的历史导入记录，重新计算下次检查时间", "Check new and missed imports and restart the interval"))
        }
    }
}

struct DreamAttentionCard: View {
    @EnvironmentObject var app: OddotStore
    let value: DreamAttention
    let complete: () -> Bool
    let open: () -> Void
    var body: some View {
        HStack(spacing: 12) {
            Button(action: open) {
                HStack(spacing: 13) {
                    Image(systemName: "bell.badge").font(.title3).foregroundStyle(Aizuri.accent)
                        .frame(width: 36, height: 36).background(Aizuri.selected, in: .rect(cornerRadius: 7))
                    VStack(alignment: .leading, spacing: 5) {
                        HStack(spacing: 8) {
                            Text(app.t("本次整理需要关注", "Needs attention")).font(.headline)
                            if value.read == nil { Circle().fill(Aizuri.seal).frame(width: 6, height: 6) }
                            if value.replay { Text(app.t("回放", "Replay")).font(.caption) }
                        }
                        HStack(spacing: 13) {
                            Label(
                                app.t("新增待办 \(value.created.count)", "\(value.created.count) new"),
                                systemImage: "plus.circle")
                            Label(app.t("即将到期 \(value.due.count)", "\(value.due.count) due soon"), systemImage: "clock")
                        }.font(.callout).foregroundStyle(Aizuri.secondary)
                    }
                    Spacer()
                    Text(value.at.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened).locale(app.locale)))
                        .font(.caption).foregroundStyle(Aizuri.secondary)
                    Image(systemName: "chevron.right").font(.callout).foregroundStyle(Aizuri.caption)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain)
            Button(app.t("完成","Done")) {
                if !complete() { app.flash(app.t("未能保存，请重试","Could not save. Please try again.")) }
            }.buttonStyle(QuietPill(compact:true))
                .help(app.t("移除这条整理提醒，保留关联待办。","Dismiss this reminder and keep its to-dos."))
                .accessibilityIdentifier("dream.attention.dismiss")
        }.padding(14).printSurface(Aizuri.well)
    }
}

struct DreamAttentionDetail: View {
    @EnvironmentObject var app: OddotStore
    @Environment(\.dismiss) var dismiss
    let value: DreamAttention
    let history: DreamHistory
    var featured: UUID? = nil
    let complete: () -> Bool
    let show: (UUID) -> Void
    private func items(_ ids: [UUID], title: String, icon: String, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(title, systemImage: icon).foregroundStyle(tint).font(.headline)
            if ids.isEmpty { Text(app.t("暂无", "None")).foregroundStyle(Aizuri.secondary) }
            ForEach(ids, id: \.self) { id in
                if let item = app.desk.todos.first(where: { $0.id == id }) {
                    Button {
                        show(id)
                    } label: {
                        HStack(spacing: 10) {
                            Image(
                                systemName: item.finished != nil
                                    ? "checkmark.circle.fill"
                                    : item.priority ? "exclamationmark.circle.fill" : "circle"
                            )
                            .foregroundStyle(
                                item.finished != nil ? Aizuri.jade : item.priority ? Aizuri.warning : Aizuri.secondary)
                            if let ref = app.desk.todoReference(item) {
                                Text(verbatim: ref).font(.callout.weight(.semibold)).monospacedDigit()
                                    .foregroundStyle(Aizuri.lake).fixedSize()
                            }
                            VStack(alignment: .leading, spacing: 4) {
                                Text(verbatim: item.displayAction).strikethrough(item.finished != nil).multilineTextAlignment(
                                    .leading)
                                if let due = item.due {
                                    Text(
                                        due.formatted(
                                            Date.FormatStyle(date: .abbreviated, time: .shortened).locale(app.locale))
                                    )
                                    .font(.caption).foregroundStyle(Aizuri.secondary)
                                }
                            }
                            Spacer()
                            Image(systemName: "chevron.right").foregroundStyle(Aizuri.caption)
                        }.padding(12).printSurface(Aizuri.field, radius: 8).contentShape(
                            Rectangle())
                    }.buttonStyle(.plain)
                } else {
                    Text(app.t("此待办已移除", "This to-do has been removed")).foregroundStyle(Aizuri.secondary)
                }
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(app.t("本次整理需要关注", "Needs attention")).font(.title2.bold())
                Spacer()
                Button(app.t("完成", "Done")) {
                    if complete() { dismiss() }
                    else { app.flash(app.t("未能保存，请重试", "Could not save. Try again.")) }
                }.accessibilityIdentifier("dream.attention.complete")
            }
            Text(value.at.formatted(Date.FormatStyle(date: .long, time: .shortened).locale(app.locale)))
                .foregroundStyle(Aizuri.secondary)
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    let notes = history.messages.filter { value.notes.contains($0.id) }
                    if let featured, value.created.contains(featured) || value.due.contains(featured) {
                        items([featured], title: app.t("本条提醒", "This reminder"), icon: "bell.fill", tint: Aizuri.warning)
                        ForEach(notes.filter { $0.todo == featured }) { note in
                            Text(note.title).font(.headline)
                            Text(note.text).textSelection(.enabled)
                        }
                    }
                    let created = value.created.filter { $0 != featured }
                    let due = value.due.filter { $0 != featured }
                    if !created.isEmpty {
                        items(created, title: app.t("新增待办", "New to-dos"), icon: "plus.circle", tint: Aizuri.accent)
                    }
                    if !due.isEmpty {
                        items(due, title: app.t("即将到期 · 24 小时内", "Due within 24 hours"), icon: "clock", tint: Aizuri.warning)
                    }
                    ForEach(notes.filter { featured == nil || $0.todo != featured }) { note in
                        Text(note.title).font(.headline)
                        Text(note.text).textSelection(.enabled)
                    }
                }.padding(.trailing, 7)
            }
        }.padding(22).sheetBounds(width: 510, height: 460).sheetTint(Aizuri.accent)
    }
}
