import SwiftUI

/// Transient feedback belongs to the desk. Only the card's controls should
/// intercept clicks, so the rest of the screen stays usable.
struct DeskToasts: View {
    @EnvironmentObject private var app: JarvisStore
    @Environment(\.accessibilityReduceMotion) private var reduce

    private var transition: AnyTransition {
        reduce ? .opacity : .opacity.combined(with: .offset(y: 12))
    }

    var body: some View {
        VStack(alignment: .trailing, spacing: 8) {
            if let week = app.weeklyPopup, !app.reportArchive {
                WeeklyPopup(week: week)
                    .transition(transition)
            }
            if let notice = app.notify {
                DeskToastCard(title: notice.title, detail: notice.detail, kind: notice.kind,
                              view: notice.destination.map { destination in
                                  { reveal(destination, for: notice.id) }
                              },
                              close: { app.dismissNotice(notice.id) })
                    .onHover { app.setNoticeHovered($0, id: notice.id) }
                    .id(notice.id)
                    .transition(transition)
            }
        }
        .padding(DeskInsets.outer + 12)
        .animation(.easeOut(duration: 0.2), value: app.notify?.id)
        .animation(.easeOut(duration: 0.2), value: app.reportArchive ? nil : app.weeklyPopup?.id)
    }

    private func reveal(_ destination: DeskNotice.Destination, for id: UUID) {
        guard app.notify?.id == id else { return }
        app.dismissNotice(id)
        switch destination {
        case .page(let link):
            app.navigate(link)
        case .todo(let taskID):
            guard let current = app.desk.todos.first(where: { $0.id == taskID }) else {
                app.flash(app.t("待办已移除", "This to-do has been removed."))
                return
            }
            app.editTodo = current
        }
    }
}

struct DeskToastCard: View {
    @EnvironmentObject private var app: JarvisStore
    @Environment(\.colorScheme) private var scheme
    let title: String
    let detail: String?
    let kind: DeskNotice.Kind
    let view: (() -> Void)?
    let close: () -> Void

    private var icon: (String, Color) {
        switch kind {
        case .success: ("checkmark.circle.fill", Color(red: 0.06, green: 0.79, blue: 0.51))
        case .warning: ("exclamationmark.circle.fill", .orange)
        case .info: ("info.circle.fill", .blue)
        }
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 11, style: .continuous)
        HStack(spacing: 9) {
            Image(deskIcon: icon.0)
                .font(.system(size: 20, weight: .medium))
                .foregroundStyle(icon.1)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: title).deskFont(.system(size: 13, weight: .medium))
                    .fixedSize(horizontal: false, vertical: true)
                if let detail {
                    Text(verbatim: detail).deskFont(.system(size: 11))
                        .foregroundStyle(.secondary).lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if let view {
                Button(action: view) {
                    Text(app.t("查看", "View")).deskFont(.system(size: 12, weight: .medium))
                        .underline().frame(minHeight: 28).contentShape(Rectangle())
                }.deskButtonCursors(.plain)
            }
            Button(action: close) {
                Image(deskIcon: "xmark").font(.system(size: 11, weight: .medium))
                    .frame(width: 24, height: 26).contentShape(Rectangle())
            }
            .buttonStyle(DeskActionStyle(subdued: true))
            .accessibilityLabel(app.t("关闭", "Close"))
            .help(app.t("关闭", "Close"))
        }
        .padding(.leading, 13).padding(.trailing, 7).padding(.vertical, 10)
        .frame(width: 324)
        .background {
            shape.fill(scheme == .dark ? Color(red: 0.127, green: 0.133, blue: 0.144) : .white)
                .shadow(color: .black.opacity(scheme == .dark ? 0.24 : 0.09), radius: 10, y: 3)
        }
        .overlay(shape.strokeBorder(.primary.opacity(0.085)).allowsHitTesting(false))
        .contentShape(shape)
        .accessibilityElement(children: .contain)
    }
}
