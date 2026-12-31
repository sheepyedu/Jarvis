import SwiftUI

/// Only the trailing × removes a memory, quote or file from the draft.
struct ComposerAttachments: View {
    static let height: CGFloat = 30
    @EnvironmentObject private var app: JarvisStore
    @EnvironmentObject private var memory: MemoryStore
    @Binding var references: [TranscriptQuote.Reference]
    let english: Bool
    var memoryIDs: [UUID] = []
    var files: [URL] = []
    var pasted: Set<URL> = []
    var removeFile: (URL) -> Void = { _ in }

    private enum Preview: Identifiable {
        case memory(UUID)
        case reference(TranscriptQuote.Reference)
        case file(URL)

        var fitsOwner: Bool {
            if case .memory = self { return true }
            return false
        }

        var id: String {
            switch self {
            case .memory(let id): "memory." + id.uuidString
            case .reference(let value): value.id.uuidString
            case .file(let url): url.absoluteString
            }
        }
    }

    @State private var preview: Preview?

    var body: some View {
        let available = memoryIDs.isEmpty ? [] : app.chatAttachments(in: memory.records)
        DeskScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(memoryIDs, id: \.self) { id in
                    memoryTag(id, row: available.first { $0.id == id })
                }
                ForEach(Array(references.enumerated()), id: \.offset) { index, reference in
                    ComposerTag(
                        title: reference.label(english: english), icon: reference.language == nil
                            ? "arrowshape.turn.up.left" : "chevron.left.forwardslash.chevron.right",
                        color: .orange, hint: english ? "Preview quote" : "预览引用",
                        english: english, identifier: "chat.quote.\(index)",
                        open: { preview = .reference(reference) },
                        remove: { if references.indices.contains(index) { references.remove(at: index) } }
                    )
                }
                ForEach(files, id: \.self) { url in fileTag(url) }
            }
        }
        .frame(height: Self.height)
        .onChange(of: available.map(\.id)) { _, ids in
            if case .memory(let id) = preview, !ids.contains(id) { preview = nil }
        }
        .deskSheet(item: $preview, fitsOwner: preview?.fitsOwner == true) { item in
            switch item {
            case .memory(let id):
                if let row = available.first(where: { $0.id == id }) {
                    MemoryDetail(initial: row, preview: false)
                }
            case .reference(let reference):
                ReaderQuotePreview(markdown: reference.markdown, english: english)
            case .file(let url):
                ComposerFilePreview(url: url, english: english, isTemporary: pasted.contains(url))
            }
        }
    }

    private func memoryTag(_ id: UUID, row: MemoryRecord?) -> some View {
        let title = row?.title ?? (memory.records.contains { $0.id == id && $0.isPrivate }
            ? app.t("私密条目需完全访问", "Private item requires full access")
            : app.t("记忆已不可用", "Memory unavailable"))
        let hint = row == nil ? title : app.t("查看记忆详情", "View memory details")
        return ComposerTag(
            title: title, icon: row == nil ? "exclamationmark.triangle" : SectionID.memory.icon,
            color: row == nil ? .orange : .purple, hint: hint,
            english: english, identifier: "chat.memory." + id.uuidString,
            actionLabel: row == nil ? title : "\(hint) · \(title)", locked: row?.isPrivate == true,
            open: row == nil ? nil : { openMemory(id) },
            remove: { app.chosen.removeAll { $0 == id } }
        )
    }

    private func openMemory(_ id: UUID) {
        guard app.chatAttachments(in: memory.records).contains(where: { $0.id == id }) else { return }
        if memory.records.contains(where: { $0.id == id }) {
            preview = .memory(id)
        } else {
            // A new to-do can be attached before TaskSync has written its memory.
            app.editTodo = app.desk.todos.first { $0.id == id && $0.privateTaskID == nil }
        }
    }

    private func fileTag(_ url: URL) -> some View {
        let style = MaterialFileType(extension: url.pathExtension).styles
        let identifier = "chat.file." + url.lastPathComponent
        if url.hasDirectoryPath {
            return ComposerTag(
                title: url.lastPathComponent, icon: "folder", color: .blue, hint: url.path,
                english: english, identifier: identifier, folder: true,
                actionLabel: app.t("在访达中打开", "Open in Finder") + " · " + url.lastPathComponent,
                open: { openFolder(url) }, remove: { removeFile(url) }
            )
        }
        let temporary = pasted.contains(url)
        let name = temporary ? (english ? "Pasted image" : "粘贴的图片") : url.lastPathComponent
        let input = WorkFiles.inlineImage(url) ? (english ? "Image input" : "图片输入")
            : WorkFiles.canInline(url) ? (english ? "Text input" : "文本输入")
            : (english ? "Path reference" : "路径引用")
        return ComposerTag(
            title: name, icon: style.icon, color: style.color,
            hint: temporary ? input : "\(input) · \(url.path)",
            english: english, identifier: identifier,
            open: { preview = .file(url) }, remove: { removeFile(url) }
        )
    }

    private func openFolder(_ url: URL) {
        guard ChatPreviewWindows.shared.canPresent() else { return }
        guard let directory = TranscriptFile.attachment(url).resolve(in: url.deletingLastPathComponent()),
              (try? directory.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true,
              NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: directory.path) else {
            app.flash(app.t("无法在访达中打开文件夹", "Could not open the folder in Finder."), kind: .warning)
            return
        }
    }
}

private struct ComposerTag: View {
    let title: String
    let icon: String
    let color: Color
    let hint: String
    let english: Bool
    let identifier: String
    var folder = false
    var actionLabel: String?
    var locked = false
    let open: (() -> Void)?
    let remove: () -> Void
    @Environment(\.colorScheme) private var scheme
    @State private var hovered = false

    var body: some View {
        let dark = scheme == .dark
        HStack(spacing: 0) {
            Button { open?() } label: {
                HStack(spacing: 6) {
                    Image(deskIcon: icon).font(.system(size: 14)).accessibilityHidden(true)
                    if locked { Image(deskIcon: "lock.fill").font(.system(size: 11)) }
                    Text(verbatim: title).deskFont(.system(size: 12, weight: .medium))
                        .lineLimit(1).truncationMode(.middle).frame(maxWidth: 156)
                }
                .padding(.leading, 11).padding(.trailing, 2)
                .frame(height: ComposerAttachments.height).contentShape(Capsule())
            }
            .deskButtonCursors(.plain)
            .disabled(open == nil)
            .deskAttachmentHint(hint, folder: folder)
            .accessibilityLabel(actionLabel ?? ((english ? "Preview " : "预览") + title))
            .accessibilityIdentifier(identifier)
            Button(action: remove) {
                Image(deskIcon: "xmark").font(.system(size: 12, weight: .medium))
                    .frame(width: 22, height: 22)
            }
            .buttonStyle(DeskActionStyle())
            .padding(.trailing, 5)
            .accessibilityLabel((english ? "Remove " : "移除") + title)
            .accessibilityIdentifier(identifier + ".remove")
        }
        .foregroundStyle(color.mix(with: dark ? .white : .black, by: dark ? 0.32 : 0.30))
        .background(color.opacity((dark ? 0.19 : 0.10) + (hovered ? 0.07 : 0)), in: Capsule())
        .onHover { hovered = $0 }
    }
}
