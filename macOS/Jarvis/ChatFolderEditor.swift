import SwiftUI

/// Chat folders store Kubai template names, including aliases from the earlier picker.
struct FolderGlyph: View {
    let name: String
    var size: CGFloat = 16

    // Names used by the earlier symbol picker. Resolve them for display only.
    static let aliases = [
        "graduationcap": "graduation-cap", "book": "book-open", "pencil": "notebook-pen",
        "paintpalette": "palette", "chart.bar": "chart-bar", "dollarsign.circle": "wallet",
        "building.2": "building-office", "person.2": "users",
        "chevron.left.forwardslash.chevron.right": "code"
    ]

    private var image: Image {
        let key = Self.aliases[name] ?? name
        if let asset = NSImage(named: "kubai-" + key) { return Image(nsImage: asset) }
        if DeskSymbols.kubai[name] != nil { return Image(deskIcon: name) }
        // Retain older, discontinued choices when opening an existing folder.
        if let symbol = NSImage(systemSymbolName: name, accessibilityDescription: nil) {
            return Image(nsImage: symbol)
        }
        return Image(deskIcon: "folder")
    }

    var body: some View {
        image.renderingMode(.template).resizable().scaledToFit()
            .frame(width: size, height: size).accessibilityHidden(true)
    }
}

/// The editor owns a draft so cancelling either a rename or a new folder is harmless.
struct ChatFolderEditor: View {
    @EnvironmentObject private var app: JarvisStore
    @Environment(\.deskDismiss) private var dismiss
    @FocusState private var typing: Bool
    @State private var name: String
    @State private var icon: String
    @State private var choosing: Bool
    @State private var duplicate = false
    @State private var saved = false
    private let creating: Bool
    private let save: (String, String) -> Bool

    init(folder: ChatFolder?, choosingIcon: Bool = false, save: @escaping (String, String) -> Bool) {
        creating = folder == nil
        _name = State(initialValue: folder?.name ?? "")
        _icon = State(initialValue: folder?.symbol ?? "folder")
        _choosing = State(initialValue: choosingIcon)
        self.save = save
    }

    private var title: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func submit() {
        guard !saved, !choosing, !title.isEmpty else { return }
        if save(title, icon) {
            saved = true
            dismiss()
        } else {
            duplicate = true
            typing = true
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            Button { choosing = true } label: {
                FolderGlyph(name: icon, size: 24)
                    .foregroundStyle(.primary.opacity(0.76))
                    .frame(width: 52, height: 52)
            }
            .buttonStyle(FolderButtonStyle(radius: 12, selected: true))
            .accessibilityLabel(app.t("选择文件夹图标", "Choose folder icon"))
            .accessibilityIdentifier("folder.icon")
            // Match the anchor width to the grid, keeping the button's hit area at 52 pt.
            .frame(width: FolderIconGrid.width)
            .deskMenuPanel(isPresented: $choosing) {
                FolderIconGrid(selection: $icon)
            }
            .onChange(of: choosing) { _, open in if !open { typing = true } }
            .padding(.top, 19)

            TextField("", text: $name, prompt: Text(app.t("未命名文件夹", "Untitled folder"))
                .foregroundColor(.secondary))
                .deskFont(.system(size: 17, weight: .semibold))
                .textFieldStyle(.plain).multilineTextAlignment(.center)
                .lineLimit(1).focused($typing).focusEffectDisabled()
                .accessibilityLabel(app.t("文件夹名称", "Folder name"))
                .accessibilityIdentifier("folder.name")
                .padding(.horizontal, 12).frame(height: 32)
                .padding(.top, 11)
                .onChange(of: name) { duplicate = false }
                .onSubmit(submit)

            Text(duplicate ? app.t("已有同名文件夹，请换个名称", "A folder with this name already exists.") : "")
                .deskFont(.caption).foregroundStyle(.red).frame(height: 33)
            HStack(spacing: 12) {
                Button { dismiss() } label: {
                    Text(app.t("取消", "Cancel")).frame(maxWidth: .infinity, minHeight: 32)
                }
                .buttonStyle(FolderButtonStyle(radius: 9, outlined: true))
                .keyboardShortcut(.cancelAction)
                .accessibilityIdentifier("folder.cancel")
                Button(action: submit) {
                    Text(creating ? app.t("创建", "Create") : app.t("保存", "Save"))
                        .frame(maxWidth: .infinity, minHeight: 32)
                }
                .buttonStyle(FolderButtonStyle(radius: 9, primary: true))
                .keyboardShortcut(.defaultAction)
                .disabled(title.isEmpty || duplicate || saved)
                .accessibilityIdentifier("folder.save")
            }
            .deskFont(.system(size: 13, weight: .medium))
        }
        .padding(12).frame(width: 420)
        .overlay(alignment: .topTrailing) {
            DeskPanelClose(app.t("关闭", "Close"), shortcut: nil) { dismiss() }
        }
        .task {
            await Task.yield()
            if !choosing { typing = true }
        }
    }
}

struct FolderIconGrid: View {
    private static let columns = 7
    static let icons: [(key: String, cn: String, en: String)] = [
        ("folder", "文件夹", "Folder"), ("briefcase", "工作", "Work"), ("kanban", "看板", "Kanban"),
        ("target", "目标", "Target"), ("clipboard-check", "任务", "Tasks"),
        ("calendar", "日程", "Calendar"), ("flag", "里程碑", "Milestone"),
        ("users", "团队", "Team"), ("messages", "沟通", "Messages"), ("video-call", "会议", "Meetings"),
        ("mail", "邮件", "Mail"), ("contact-book", "联系人", "Contacts"),
        ("megaphone", "公告", "Announcements"), ("building-office", "公司", "Office"),
        ("file-text", "文档", "Documents"), ("notebook-pen", "笔记", "Notes"), ("book-open", "阅读", "Reading"),
        ("lightbulb", "灵感", "Ideas"), ("palette", "设计", "Design"),
        ("camera", "摄影", "Photography"), ("graduation-cap", "学习", "Study"),
        ("code", "代码", "Code"), ("terminal", "终端", "Terminal"), ("database", "数据库", "Database"),
        ("bot", "助手", "Assistant"), ("chart-bar", "数据分析", "Analytics"),
        ("wallet", "财务", "Finance"), ("rocket", "发布", "Launch")
    ]
    static let width: CGFloat = 252
    @EnvironmentObject private var app: JarvisStore
    @Environment(\.deskDismiss) private var dismiss
    @Binding var selection: String
    @FocusState private var focused: Bool
    @State private var cursor: Int?

    private var selectionKey: String { FolderGlyph.aliases[selection] ?? selection }
    private var current: Int { cursor ?? Self.icons.firstIndex { $0.key == selectionKey } ?? 0 }
    private func choose(_ index: Int) {
        selection = Self.icons[index].key
        dismiss()
    }

    private func move(_ step: Int) -> KeyPress.Result {
        cursor = (current + step + Self.icons.count) % Self.icons.count
        return .handled
    }

    var body: some View {
        Grid(horizontalSpacing: 2, verticalSpacing: 2) {
            ForEach(0 ..< Self.icons.count / Self.columns, id: \.self) { row in
                GridRow {
                    ForEach(0 ..< Self.columns, id: \.self) { column in
                        let index = row * Self.columns + column
                        let icon = Self.icons[index]
                        Button { choose(index) } label: {
                            FolderGlyph(name: icon.key)
                                .foregroundStyle(.primary.opacity(0.8))
                                .frame(width: 32, height: 32)
                        }
                        .buttonStyle(FolderButtonStyle(radius: 8, selected: selectionKey == icon.key))
                        .focusable(false)
                        .overlay {
                            if cursor == index {
                                RoundedRectangle(cornerRadius: 8).strokeBorder(.primary.opacity(0.4))
                                    .allowsHitTesting(false)
                            }
                        }
                        .onHover { if $0 { cursor = nil } }
                        .accessibilityLabel(app.t(icon.cn, icon.en))
                        .accessibilityIdentifier("folder.icon." + icon.key)
                        .accessibilityAddTraits(selectionKey == icon.key ? .isSelected : [])
                    }
                }
            }
        }
        .padding(8).frame(width: Self.width)
        .focusable().focusEffectDisabled().focused($focused)
        .onAppear { focused = true }
        .onKeyPress(.leftArrow) { move(-1) }
        .onKeyPress(.rightArrow) { move(1) }
        .onKeyPress(.upArrow) { move(-Self.columns) }
        .onKeyPress(.downArrow) { move(Self.columns) }
        .onKeyPress(.return) { choose(current); return .handled }
        .onKeyPress(.escape) { dismiss(); return .handled }
    }
}

private struct FolderButtonStyle: ButtonStyle {
    let radius: CGFloat
    var selected = false
    var outlined = false
    var primary = false
    @Environment(\.isEnabled) private var enabled
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        let emphasis = configuration.isPressed ? 0.12 : hovering && enabled ? 0.06 : 0
        let fill = Color.primary.opacity(primary ? 1 - emphasis : (selected ? 0.1 : 0) + emphasis)
        return configuration.label
            .foregroundStyle(primary ? (scheme == .dark ? Color.black : Color.white) : Color.primary)
            .background(fill, in: shape)
            .overlay { if outlined { shape.strokeBorder(.primary.opacity(0.12)) } }
            .contentShape(shape)
            .opacity(enabled ? 1 : 0.36)
            .deskHandCursor()
            .onHover { hovering = $0 }
            .animation(reduced ? nil : .easeOut(duration: 0.1), value: hovering)
    }
}
