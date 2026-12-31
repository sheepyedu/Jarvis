import SwiftUI

private struct MaterialDecision<Details: View>: View {
    @Environment(\.deskDismiss) private var dismiss
    @EnvironmentObject private var app: JarvisStore
    let title: String
    let removing: Bool
    var fileCount: Int = 0
    let confirm: () -> Void
    @ViewBuilder let details: () -> Details
    @State private var submitted = false

    var body: some View {
        let height: CGFloat = removing ? 368 : min(532, 312 + CGFloat(fileCount) * 62)
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 10) {
                let color = removing ? MemoryPalette.danger : MemoryPalette.project
                Image(deskIcon: removing ? "trash" : "sparkles")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(color).frame(width: 34, height: 34)
                    .background(color.opacity(0.11), in: .rect(cornerRadius: 10))
                Text(title).font(.system(size: 18, weight: .semibold)).accessibilityAddTraits(.isHeader)
                Spacer()
                DeskPanelClose(app.t("关闭", "Close"), shortcut: nil) { dismiss() }
            }
            details()
            if !removing { Divider() }
            HStack(spacing: 10) {
                Spacer()
                Button(removing ? app.t("取消", "Cancel") : app.t("暂不发送", "Not now"), role: .cancel) { dismiss() }
                    .buttonStyle(QuietPill(compact: true)).keyboardShortcut(.cancelAction)
                    #if JARVIS_TODO_WINDOW_TEST
                    .windowTarget(removing ? "removal-cancel" : "material-defer")
                    #endif
                Button(removing ? app.t("撤下并清除", "Remove and clear") : app.t("确认发送", "Send once"),
                       role: removing ? .destructive : nil) {
                    guard !submitted else { return }
                    submitted = true
                    dismiss()
                    confirm()
                }
                .buttonStyle(.deskPrimary)
                .accessibilityIdentifier(removing ? "materials.confirmRemoval" : "materials.confirm")
                #if JARVIS_TODO_WINDOW_TEST
                .windowTarget(removing ? "removal-confirm" : "material-once")
                #endif
            }.deskSheetFooter(outerInset: DeskSurfaceStyle.contentInset)
        }
        .font(.system(size: 13)).foregroundStyle(MemoryPalette.ink)
        .padding(DeskSurfaceStyle.contentInset)
        .frame(minWidth: 0, idealWidth: 520, maxWidth: 520,
               minHeight: 0, idealHeight: height, maxHeight: height)
    }
}

struct MaterialApprovalSheet: View {
    @EnvironmentObject private var app: JarvisStore
    let request: MaterialApproval
    let confirm: () -> Void
    @State private var project = ""
    @State private var preview: MaterialRecord?

    var body: some View {
        let target = UUID(uuidString: project)
        let originals = request.originals(for: target)
        let fileCount = request.selectedFiles.count + originals.count
        MaterialDecision(title: app.t("确认发送并整理", "Confirm analysis"), removing: false,
                         fileCount: request.selectedFiles.count + (request.skipped.isEmpty ? 0 : 1) + (request.comparisons.isEmpty ? 0 : 3),
                         confirm: {
                             request.compare(with: target)
                             confirm()
                         }) {
            Text(app.t("仅本轮将下列版本的标题、正文和相关记忆发送给当前模型。读过的版本可在首页完整访问模式下回查。取消后不会自动发送。",
                       "This pass sends the listed titles, text and related memories to the current model. Home with Full Access can look up versions read in this pass. Cancel to keep them local."))
                .lineSpacing(4).fixedSize(horizontal: false, vertical: true)
            if !request.skipped.isEmpty {
                Text(MaterialLibrary.skipNotice(request.skipped, english: app.english))
                    .foregroundStyle(.secondary).lineLimit(2)
            }
            HStack {
                Label(request.provider == "Codex" ? "Codex" : "Codex · " + request.provider,
                      deskIcon: "person.crop.circle").lineLimit(1)
                Spacer()
                if !request.repairs.isEmpty {
                    Text(app.english ? "Recheck · \(request.repairs.count)" : "重整 \(request.repairs.count) 份")
                        .foregroundStyle(MemoryPalette.task).monospacedDigit().fixedSize()
                }
                Text(app.english ? (fileCount == 1 ? "1 file" : "\(fileCount) files") : "\(fileCount) 份资料")
                    .monospacedDigit().fixedSize()
            }.foregroundStyle(MemoryPalette.muted)
            if !request.comparisons.isEmpty {
                DeskPicker(app.t("补充或更正已有项目", "Check an existing project"), selection: $project) {
                    Text(app.t("不追加原资料", "No additional files")).tag("")
                    ForEach(request.comparisons) { item in
                        Text(verbatim: item.title).lineLimit(1).tag(item.id.uuidString)
                    }
                }.accessibilityIdentifier("materials.compare")
            }
            DeskScrollView {
                let originalIDs = Set(originals.map(\.id))
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(originals + request.selectedFiles) { file in
                        HStack(spacing: 10) {
                            Image(deskIcon: "doc.text").foregroundStyle(MemoryPalette.project)
                            VStack(alignment: .leading, spacing: 5) {
                                Text(verbatim: file.name).fontWeight(.medium).fixedSize(horizontal: false, vertical: true)
                                Text(file.updatedAt, format: .dateTime.year().month().day().hour().minute().second())
                                    .font(.memoryNumber(11)).foregroundStyle(MemoryPalette.muted)
                            }
                            Spacer(minLength: 0)
                            if originalIDs.contains(file.id) {
                                Text(app.t("原资料 · 一并发送", "Original · Included"))
                                    .foregroundStyle(.secondary).fixedSize()
                            } else if target != nil {
                                Button(app.t("核对全文", "Review text")) { preview = file }.deskButtonCursors(.link)
                            }
                            if request.repairs.contains(MaterialDream.reference(file)) {
                                MemoryChip(title: app.t("撤权后重整", "Recheck"), color: MemoryPalette.task,
                                           icon: "arrow.clockwise").fixedSize()
                            }
                        }.padding(.vertical, 12)
                        Divider()
                    }
                    if let match = request.comparisons.first(where: { $0.id == target }) {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(verbatim: match.title).fontWeight(.semibold)
                            Text(app.t("原项目记忆", "Existing project")).foregroundStyle(.secondary)
                            Text(verbatim: match.previous)
                            ForEach(request.selectedFiles) { file in
                                if let excerpt = request.excerpts[file.id] {
                                    Text(verbatim: file.name).foregroundStyle(.secondary)
                                    Text(verbatim: excerpt)
                                }
                            }
                        }.padding(.vertical, 12).fixedSize(horizontal: false, vertical: true)
                        Divider()
                    }
                }.padding(.horizontal, 13)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(MemoryPalette.soft, in: .rect(cornerRadius: 10))
            .clipShape(.rect(cornerRadius: 10))
        }
        .deskSheet(item: $preview) { item in
            MaterialApprovalPreview(file: item).environmentObject(app)
        }
    }
}

private struct MaterialApprovalPreview: View {
    @EnvironmentObject private var app: JarvisStore
    @Environment(\.deskDismiss) private var dismiss
    let file: MaterialRecord
    @State private var row: DreamEvidence?
    @State private var failed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(verbatim: file.name).deskFont(.headline).lineLimit(1)
                Spacer()
                DeskPanelClose(app.t("关闭", "Close")) { dismiss() }
            }
            DeskScrollView {
                if let row {
                    MaterialPages(row: row).id(row.ref)
                } else if failed {
                    Text(app.t("资料已更改或无法读取，请关闭并重新选择。", "This file changed or is unreadable. Close and reselect it."))
                } else { ProgressView() }
            }
        }.padding(DeskSurfaceStyle.contentInset).sheetBounds(width: 680, height: 520)
            .task {
                row = await MaterialDream.preview(file, store: app.materials.store)
                failed = row == nil
            }
    }
}

/// Keep imported cards out of general search. Show exactly the excerpts that
/// can be attached, and add only the user's choices to the existing draft.
struct MaterialProjectAttachments: View {
    @EnvironmentObject private var app: JarvisStore
    @EnvironmentObject private var memories: MemoryStore
    @Environment(\.deskDismiss) private var dismiss
    let ids: Set<UUID>
    let changed: Set<UUID>
    @State private var selected = Set<UUID>()

    var body: some View {
        let projects = memories.records.filter {
            ids.contains($0.id) && $0.category == .projects && !$0.isPrivate && !$0.isFrozen
        }
        let choices = projects.map(\.id).filter { selected.contains($0) && !app.chosen.contains($0) }
        VStack(alignment: .leading, spacing: 14) {
            Text(app.t("核对项目摘录", "Review project excerpts")).deskFont(.headline)
            Text(app.t("勾选要附到当前对话的项目。请核对更正依据和计算所需的基数。最多附加 5 条，发送前可以移除。",
                       "Choose projects for this chat. Check the correction and baseline figures. You can remove any of the five attachments before sending."))
            DeskScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    ForEach(projects) { row in
                        Toggle(isOn: Binding(get: { selected.contains(row.id) || app.chosen.contains(row.id) }, set: {
                            if $0 { selected.insert(row.id) } else { selected.remove(row.id) }
                        })) {
                            Text(verbatim: row.title).fontWeight(.semibold)
                            Text(changed.contains(row.id) ? app.t("本轮有变更", "Changed") : app.t("本轮未修改", "Unchanged"))
                                .foregroundStyle(.secondary)
                        }.toggleStyle(.checkbox).disabled(app.chosen.contains(row.id))
                        Text(verbatim: JarvisStore.context(row)).fixedSize(horizontal: false, vertical: true)
                        Divider()
                    }
                }
            }
            HStack {
                Spacer()
                Button(app.t("取消", "Cancel")) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(app.t("附到当前对话", "Attach to current chat")) {
                    guard app.chosen.count + choices.count <= 5 else { return }
                    app.chosen += choices
                    dismiss()
                    app.section = .jarvis
                    app.mode = .chat
                    app.composing = true
                }.buttonStyle(.deskPrimary).disabled(choices.isEmpty || app.chosen.count + choices.count > 5)
            }.deskSheetFooter(outerInset: DeskSurfaceStyle.contentInset)
        }.padding(DeskSurfaceStyle.contentInset).sheetBounds(width: 560, height: 480)
    }
}

struct MaterialRemovalSheet: View {
    @EnvironmentObject private var app: JarvisStore
    let record: MaterialRecord
    let confirm: () -> Void

    var body: some View {
        MaterialDecision(title: app.t("撤下这份资料？", "Remove this material?"), removing: true, confirm: confirm) {
            DeskScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Label { Text(verbatim: record.name).fontWeight(.medium) } icon: { Image(deskIcon: "doc.text") }
                        .padding(12).frame(maxWidth: .infinity, alignment: .leading)
                        .background(MemoryPalette.soft, in: .rect(cornerRadius: 9))
                    Text(app.t("将停止进行中的整理和对话，删除本机副本、历次版本关联的记忆和待办，以及回查过该资料的首页对话。",
                               "Stops active analysis and chats. Removes the local copy, memories and tasks derived from any revision, and Home conversations that used this material."))
                    Text(app.t("若有派生内容，还会清空整理摘要、简报、记忆对话和撤销记录。此操作无法撤销。",
                               "If there is derived content, all generated summaries, briefs, memory chat and undo history will also be cleared. This cannot be undone."))
                        .foregroundStyle(MemoryPalette.danger)
                    Label(app.t("原文件不变。其他资料如需重整，必须另行确认。",
                                "Original files stay intact. Rechecking other materials requires separate approval."),
                          deskIcon: "checkmark.shield").foregroundStyle(MemoryPalette.muted)
                }
                .lineSpacing(4).fixedSize(horizontal: false, vertical: true)
            }
            .deskSheetScroll()
            .frame(maxHeight: .infinity)
        }
    }
}

struct MaterialPages: View {
    @EnvironmentObject private var app: JarvisStore
    let row: DreamEvidence
    @State private var offsets = [0]
    @State private var window: DreamV4Index.WindowSlice?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let window {
                HStack {
                    Text("L\(window.startLine)–L\(window.endLine) · \(window.endOffset)/\(window.totalChars)")
                        .font(.memoryNumber(11.5)).foregroundStyle(MemoryPalette.muted)
                    Spacer()
                    Button(app.t("上一页", "Previous")) { offsets.removeLast() }.disabled(offsets.count < 2)
                    Button(app.t("下一页", "Next")) {
                        if let next = window.nextOffset { offsets.append(next) }
                    }.disabled(window.nextOffset == nil)
                }
                .deskActionGroup()
                Text(verbatim: window.text).lineSpacing(4)
            } else { ProgressView().controlSize(.small) }
        }.task(id: offsets.last) {
            let offset = offsets.last ?? 0
            window = nil
            let next = await Task.detached {
                DreamV4Index.readWindow(text: row.text, offset: offset, maxChars: 3000, includeTableHints: false)
            }.value
            if !Task.isCancelled { window = next }
        }
    }
}
