import SwiftUI

struct DeskShortcuts: View {
    @EnvironmentObject private var app: JarvisStore
    @Environment(\.deskDismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(app.t("全部快捷键", "All keyboard shortcuts"))
                    .deskFont(.system(size: 16, weight: .semibold))
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                DeskPanelClose(app.t("关闭", "Close"), shortcut: nil) { dismiss() }
            }
            .padding(.leading, 22).padding(.trailing, 12).frame(height: 54)
            DeskScrollView(.vertical) {
                VStack(spacing: 12) {
                    group(app.t("常用", "General")) {
                        row(app.t("新建对话", "New chat"), "⌘", "N")
                        row(app.t("全局搜索", "Search everywhere"), "⌘", "F")
                        row(app.t("添加待办", "Add to-do"), "⇧", "⌘", "T")
                        row(app.t("显示或隐藏侧边栏", "Toggle sidebar"), "⌃", "⌘", "S")
                        row(app.t("打开设置", "Open settings"), "⌘", ",")
                    }
                    group(app.t("侧边栏导航", "Sidebar navigation")) {
                        // Mirror the Go menu after the user reorders or hides destinations.
                        ForEach(Array(app.sidebar.visible.prefix(9).enumerated()), id: \.element.id) { index, link in
                            row(link.name(app.english), "⌘", String(index + 1))
                        }
                    }
                    group(app.t("对话输入", "Message composer")) {
                        row(app.t("展开首页输入框", "Expand composer on home screen"), "⌘", "L")
                        row(app.t("发送消息", "Send message"), "↩")
                        row(app.t("直接发送输入内容", "Send without choosing a suggestion"), "⌘", "↩")
                        row(app.t("换行", "Insert line break"), "⇧", "↩")
                        row(app.t("粘贴文字、图片或文件", "Paste text, images or files"), "⌘", "V")
                        row(app.t("查看命令", "Show commands"), "/")
                        row(app.t("引用文件", "Mention a file"), "@")
                        row(app.t("补全命令或选择文件", "Complete command or select file"), "⇥")
                    }
                    group(app.t("对话查找", "Find in conversation")) {
                        row(app.t("在对话中查找", "Find in conversation"), "⇧", "⌘", "F")
                        row(app.t("下一处", "Next match"), "⌘", "G")
                        row(app.t("上一处", "Previous match"), "⇧", "⌘", "G")
                        row(app.t("关闭查找", "Close find bar"), "Esc")
                    }
                }
                .padding(.horizontal, 18).padding(.bottom, 18)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .frame(minWidth: 0, idealWidth: 760, maxWidth: 760, minHeight: 0, maxHeight: 640)
        .onExitCommand { dismiss() }
    }

    private func group<Rows: View>(_ title: String, @ViewBuilder rows: () -> Rows) -> some View {
        let minimum: CGFloat = app.english ? 310 : 235
        let gap: CGFloat = 36
        return VStack(alignment: .leading, spacing: 5) {
            Text(verbatim: title).deskFont(.system(size: 12, weight: .medium))
                .foregroundStyle(.secondary).padding(.leading, 4).accessibilityAddTraits(.isHeader)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: minimum), spacing: gap)], spacing: 0) {
                rows()
            }
            .overlay {
                GeometryReader { grid in
                    if grid.size.width >= 2 * minimum + gap {
                        Rectangle().fill(.primary.opacity(0.09)).frame(width: 1)
                            .frame(maxWidth: .infinity).padding(.vertical, 4)
                    }
                }
                .allowsHitTesting(false).accessibilityHidden(true)
            }
            .padding(.horizontal, 8).sheetInset(6)
        }
    }

    private func row(_ title: String, _ keys: String...) -> some View {
        HStack(spacing: 4) {
            Text(verbatim: title).deskFont(.system(size: 13))
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 10)
            ForEach(keys, id: \.self) { key in
                Text(verbatim: key).font(.system(size: 12, weight: .medium, design: .rounded))
                    .padding(.horizontal, 5).frame(minWidth: 23, minHeight: 22)
                    .fixedSize()
                    .background(.primary.opacity(0.065), in: .rect(cornerRadius: 6, style: .continuous))
            }
        }
        .frame(minHeight: 28)
        .accessibilityElement(children: .combine)
    }
}
