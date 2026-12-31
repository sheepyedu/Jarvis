import SwiftUI

struct DreamStartControl: View {
    @EnvironmentObject var app: JarvisStore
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
                        Text(app.t("下次自动整理 ", "Next pass ") + time).deskFont(.callout.weight(.medium))
                        Text(
                            remaining == 0
                                ? app.t("等待执行", "Due now") : app.t("还有 \(remaining) 分钟", "In \(remaining) min")
                        )
                        .deskFont(.caption).foregroundStyle(.secondary)
                    }.monospacedDigit().fixedSize()
                }
            }
            Button(action: start) {
                Label(
                    setup
                        ? app.t("首次整理", "First pass")
                        : running ? app.t("整理中", "Running") : app.t("开始整理", "Start now"), deskIcon: "sparkles"
                )
                .lineLimit(1).fixedSize()
            }.buttonStyle(QuietPill(compact: true)).disabled(disabled)
                .accessibilityIdentifier("dream.start").tourTarget(.dream)
                .help(app.t("立即检查来源，并重新计算下次检查时间", "Check for changes now and restart the interval"))
        }
    }
}

struct DreamAttentionCard: View {
    @EnvironmentObject var app: JarvisStore
    let value: DreamAttention
    let complete: () -> Bool
    let open: () -> Void
    var body: some View {
        HStack(spacing: 12) {
            Button(action: open) {
                HStack(spacing: 13) {
                    Image(deskIcon: "bell.badge").font(.title3).foregroundStyle(.indigo)
                        .frame(width: 36, height: 36).background(.indigo.opacity(0.10), in: .circle)
                    VStack(alignment: .leading, spacing: 5) {
                        HStack(spacing: 8) {
                            Text(app.t("本次整理需要关注", "Needs attention")).deskFont(.headline)
                            if value.read == nil { Circle().fill(.indigo).frame(width: 6, height: 6) }
                            if value.replay { Text(app.t("回放", "Replay")).deskFont(.caption) }
                        }
                        HStack(spacing: 13) {
                            Label(
                                app.t("新增待办 \(value.created.count)", "\(value.created.count) new"),
                                deskIcon: "plus.circle")
                            Label(app.t("即将到期 \(value.due.count)", "\(value.due.count) due soon"), deskIcon: "clock")
                        }.deskFont(.callout).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Text(value.at.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened).locale(app.locale)))
                        .deskFont(.caption).foregroundStyle(.secondary)
                    Image(deskIcon: "chevron.right").font(.callout).foregroundStyle(.tertiary)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain)
            Button(app.t("完成","Done")) {
                if !complete() { app.flash(app.t("未能保存，请重试","Could not save. Please try again.")) }
            }.buttonStyle(QuietPill(compact:true))
                .help(app.t("移除这条整理提醒，保留关联待办。","Dismiss this reminder and keep its to-dos."))
                .accessibilityIdentifier("dream.attention.dismiss")
        }.padding(14).background(.indigo.opacity(0.055), in: .rect(cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16).stroke(.indigo.opacity(0.10)))
    }
}

struct DreamAttentionDetail: View {
    @EnvironmentObject var app: JarvisStore
    @Environment(\.deskDismiss) var dismiss
    let value: DreamAttention
    let history: DreamHistory
    var featured: UUID? = nil
    let complete: () -> Bool
    let show: (UUID) -> Void
    private func items(_ ids: [UUID], title: String, icon: String, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(title, deskIcon: icon).foregroundStyle(tint).deskFont(.headline)
            if ids.isEmpty { Text(app.t("暂无", "None")).foregroundStyle(.secondary) }
            ForEach(ids, id: \.self) { id in
                if let item = app.desk.todos.first(where: { $0.id == id }) {
                    Button {
                        show(id)
                    } label: {
                        HStack(spacing: 10) {
                            Image(
                                deskIcon: item.finished != nil
                                    ? "checkmark.circle.fill"
                                    : item.priority ? "exclamationmark.circle.fill" : "circle"
                            )
                            .foregroundStyle(
                                item.finished != nil ? Color.green : item.priority ? .orange : .secondary)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(verbatim: item.displayAction).strikethrough(item.finished != nil).multilineTextAlignment(
                                    .leading)
                                if let due = item.due {
                                    Text(
                                        due.formatted(
                                            Date.FormatStyle(date: .abbreviated, time: .shortened).locale(app.locale))
                                    )
                                    .deskFont(.caption).foregroundStyle(.secondary)
                                }
                            }
                            Spacer()
                            Image(deskIcon: "chevron.right").foregroundStyle(.tertiary)
                        }.padding(12).background(.primary.opacity(0.045), in: .rect(cornerRadius: 12)).contentShape(
                            Rectangle())
                    }.buttonStyle(.plain)
                } else {
                    Text(app.t("此待办已移除", "This to-do has been removed")).foregroundStyle(.secondary)
                }
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(app.t("本次整理需要关注", "Needs attention")).deskFont(.title2.bold())
                Spacer()
                Button(app.t("完成", "Done")) {
                    if complete() { dismiss() }
                    else { app.flash(app.t("未能保存，请重试", "Could not save. Try again.")) }
                }.accessibilityIdentifier("dream.attention.complete")
            }
            Text(value.at.formatted(Date.FormatStyle(date: .long, time: .shortened).locale(app.locale)))
                .foregroundStyle(.secondary)
            DeskScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    let notes = history.messages.filter { value.notes.contains($0.id) }
                    if let featured, value.created.contains(featured) || value.due.contains(featured) {
                        items([featured], title: app.t("本条提醒", "This reminder"), icon: "bell.fill", tint: .orange)
                        ForEach(notes.filter { $0.todo == featured }) { note in
                            Text(note.title).deskFont(.headline)
                            Text(note.text).textSelection(.enabled)
                        }
                    }
                    let created = value.created.filter { $0 != featured }
                    let due = value.due.filter { $0 != featured }
                    if !created.isEmpty {
                        items(created, title: app.t("新增待办", "New to-dos"), icon: "plus.circle", tint: .indigo)
                    }
                    if !due.isEmpty {
                        items(due, title: app.t("即将到期 · 24 小时内", "Due within 24 hours"), icon: "clock", tint: .orange)
                    }
                    ForEach(notes.filter { featured == nil || $0.todo != featured }) { note in
                        Text(note.title).deskFont(.headline)
                        Text(note.text).textSelection(.enabled)
                    }
                }.padding(.trailing, 7)
            }.deskScrollGutters(DeskSurfaceStyle.contentInset)
        }.padding(DeskSurfaceStyle.contentInset).sheetBounds(width: 510, height: 460)
    }
}
