import SwiftUI

extension View {
    // Constrain the reading column, leaving each enclosing scroll view full width.
    func briefingColumn() -> some View {
        frame(maxWidth: 895).frame(maxWidth: .infinity)
    }
}

/// Generated pages and the dashboard share a fixed action row. Keep the controls visible
/// even if the report, task list or daily notes are longer than a window.
struct BriefingDesk<Dashboard: View>: View {
    @EnvironmentObject private var app: JarvisStore
    @EnvironmentObject private var memory: MemoryStore
    @Environment(\.accessibilityReduceMotion) private var reduce
    @ObservedObject private var book = BriefingStore.shared
    @State private var reading = false
    @State private var seenPage: UUID?
    @State private var newTasksDuringRun = false
    @State private var pending: BriefingRequest?
    @State private var deleting = false
    let kind: BriefingKind
    let day: Date
    let facts: String
    let ready: Bool
    var listRequest = 0
    @ViewBuilder var content: () -> Dashboard

    private var key: BriefingKey { BriefingKey(kind, day: day, home: app.home) }
    private var entry: BriefingPage? { book.pages[key] }
    private var open: Bool { reading && entry != nil }
    private var busy: Bool { book.running[key] != nil }
    private var title: String { kind.name(app.english) }
    private var actionsLabel: String {
        if busy { return app.t("停止生成", "Stop generating") }
        if entry != nil { return app.t("重新生成", "Regenerate") }
        return kind == .guide ? app.t("生成待办指南", "Plan with MemoraX Work") : app.t("交给 MemoraX Work 复盘", "Review with MemoraX Work")
    }
    private var enabled: Bool { ready && !facts.isEmpty && book.issues[key] != .read }
    private var description: String {
        if busy { return app.t("MemoraX Work 正在整理…", "MemoraX Work is writing…") }
        if let issue = book.issues[key] { return issue.text(app.english) }
        if !ready {
            return kind == .guide
                ? app.t("有待办时可生成指南", "Available when there are open tasks")
                : app.t("正在读取活动…", "Loading activity…")
        }
        if let entry {
            return app.t("生成于 ", "Written at ")
                + entry.generated.formatted(Date.FormatStyle().hour().minute().locale(app.locale))
        }
        return app.t("发送前可预览", "Preview before sending")
    }

    var body: some View {
        VStack(spacing: 12) {
            if let entry, reading {
                BriefingReader(page: entry, title: title, kind: kind)
                    .id(entry.id).transition(.opacity)
            } else {
                content().frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top).transition(.opacity)
            }
            HStack(spacing: 12) {
                if entry != nil {
                    Button {
                        reading.toggle()
                    } label: {
                        Label(
                            open
                                ? (kind == .review ? app.t("活动与手记", "Activity & notes") : app.t("返回清单", "Task list"))
                                : title,
                            deskIcon: open ? "chevron.left" : "text.document")
                    }.buttonStyle(QuietPill(compact: true)).fixedSize()
                }
                if kind == .review || open {
                    Button(action: save) {
                        if entry == nil {
                            Label(app.t("保存到记忆", "Save to memory"), deskIcon: "bookmark")
                        } else {
                            Image(deskIcon: "bookmark")
                        }
                    }.buttonStyle(QuietPill(compact: true))
                        .accessibilityLabel(app.t("保存为私密记忆", "Save as a private memory"))
                        .help(app.t("保存为私密记忆", "Save as a private memory"))
                        .disabled(!open && !ready)
                        .deskMeasure("保存到记忆", .control)
                }
                if open {
                    ToolGlyph("trash", app.t("删除本地生成稿", "Delete local draft")) { deleting = true }.disabled(busy)
                }
                Spacer(minLength: 0)
                VStack(alignment: .trailing, spacing: 2) {
                    if kind == .review {
                        Text(app.t("每天 22:00 生成日报 · 每周日 22:00 生成周报", "Daily at 22:00 · Weekly on Sundays at 22:00"))
                            .deskFont(.caption).foregroundStyle(.secondary).multilineTextAlignment(.trailing)
                    }
                    Text(description).deskFont(.caption)
                        .foregroundStyle(book.issues[key] == nil ? Color.secondary : Color.orange)
                        .lineLimit(2).multilineTextAlignment(.trailing).fixedSize(horizontal: false, vertical: true)
                }
                BriefingAction(label: actionsLabel, running: busy) {
                    if busy {
                        book.cancel(key)
                    } else {
                        pending = BriefingRequest(key: key, prompt: kind.prompt(facts, english: app.english))
                    }
                }.disabled(!busy && !enabled).tourTarget(.daily, when:kind == .review)
                    .deskMeasure("生成复盘", .control)
            }.deskActionGroup()
            .padding(.horizontal, 5).padding(.vertical, 5)
            .overlay(alignment: .top) { Divider().opacity(0.4).offset(y: -4) }
            .deskMeasure("复盘操作栏", .region)
            .briefingColumn()
        }
        .animation(reduce ? nil : .smooth(duration: 0.2), value: open)
        .onChange(of: key, initial: true) { _, next in
            book.load(next)
            seenPage = book.pages[next]?.id
            reading = next.kind == .review
            newTasksDuringRun = false
        }
        .onChange(of: busy) { _, started in
            if started { newTasksDuringRun = false }
        }
        .onChange(of: entry?.id) { _, next in
            if next != seenPage {
                reading = kind == .review || !newTasksDuringRun
                seenPage = next
            }
        }
        .onChange(of: listRequest) { _, _ in
            reading = false
            newTasksDuringRun = busy
        }
        // A preview must never submit stale counts after its date or scope changes.
        .onChange(of: facts) { _, _ in
            if kind == .review && pending != nil { pending = nil }
        }
        .deskSheet(item: $pending) { request in
            BriefingPreview(request: request, replacing: book.pages[request.key] != nil)
        }
        .deskAlert(app.t("删除这份本地生成稿？", "Delete this local copy?"), isPresented: $deleting) {
            DeskAlertButton(app.t("取消", "Cancel"), role: .cancel) {}
            DeskAlertButton(app.t("删除", "Delete"), role: .destructive) { book.remove(key) }
        } message: {
            Text(app.t("保留原始待办、手记和已保存的记忆。", "Tasks, notes and saved memories will remain."))
        }
    }

    private func save() {
        let label = open ? title : app.t("复盘", "Review")
        let date = day.formatted(Date.FormatStyle().year().month().day().locale(app.locale))
        let ok = memory.save(MemoryRecord(
            title: label + " · " + date, body: open ? entry?.body ?? facts : facts,
            category: .knowledge, source: "MemoraX Work", isPrivate: true))
        app.flash(ok ? app.t("已保存为私密记忆", "Saved as a private memory") : app.t("无法保存", "Could not save"),
                  kind: ok ? .success : .warning)
    }
}

private struct BriefingPreview: View {
    @EnvironmentObject private var app: JarvisStore
    @Environment(\.deskDismiss) private var dismiss
    let request: BriefingRequest
    let replacing: Bool
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                BriefingGlyph(symbol: "sparkles", color: .indigo)
                Text(request.key.kind.name(app.english)).deskFont(.title2.weight(.semibold))
                Spacer()
                Text("Codex").deskFont(.callout).foregroundStyle(.secondary)
            }
            Text(
                app.t(
                    "确认后将下方文本发给已登录的 Codex，生成结果保存在这台 Mac。",
                    "Only the text below goes to your signed-in Codex account. The result stays on this Mac.")
            )
            .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if replacing {
                Text(app.t("生成成功后会替换这一天的旧稿。", "On success, this will replace the previous version for this date."))
                    .deskFont(.callout).foregroundStyle(.secondary)
            }
            DeskScrollView {
                Text(verbatim: request.prompt).deskSelectableText().lineSpacing(5)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(15)
            }.background(.primary.opacity(0.042), in: .rect(cornerRadius: 14))
            HStack {
                if app.draft.isEmpty {
                    Button(app.t("转为对话草稿", "Edit in chat")) {
                        dismiss()
                        app.ask(request.prompt)
                    }
                }
                Spacer()
                Button(app.t("取消", "Cancel")) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(app.t("确认并发送", "Confirm and send")) {
                    dismiss()
                    BriefingStore.shared.start(request)
                }.buttonStyle(.deskPrimary)
            }.deskSheetFooter(outerInset: DeskSurfaceStyle.contentInset)
        }.padding(DeskSurfaceStyle.contentInset).sheetBounds(width: 560, height: 506)
    }
}

struct BriefingReader: View {
    @EnvironmentObject private var app: JarvisStore
    let page: BriefingPage
    let title: String
    let kind: BriefingKind

    private var copy: some View {
        ToolGlyph("doc.on.doc", app.t("复制全文", "Copy brief")) {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(page.body, forType: .string)
            app.flash(app.t("已复制", "Copied"), kind: .success)
        }
    }
    private var heading: some View {
        HStack(spacing: 10) {
            Image(deskIcon: kind == .review ? "book.pages.fill" : "sparkles")
                .font(.system(size: 17, weight: .medium))
                .foregroundStyle(
                    LinearGradient(
                        colors: [.cyan, .indigo, .purple], startPoint: .topLeading, endPoint: .bottomTrailing))
            Text("MemoraX Work · " + title).deskFont(.system(size: 17, weight: .semibold))
            Spacer()
            copy
        }.padding(.horizontal, 10)
    }

    var body: some View {
        DeskScrollView {
            VStack(alignment: .leading, spacing: 0) {
                heading
                WorkReply(source: page.body, english: app.english, numberedSections: true)
                    .equatable().padding(.horizontal, 12).padding(.vertical, 17)
            }.padding(3).briefingColumn()
        }
        .deskScrollGutters(kind == .weekly ? 16 : DeskInsets.side)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Group full Markdown blocks. Splitting on raw "#" lines broke tables,
/// indentation and embedded shell snippets containing comments.
struct BriefingArticle: View {
    let document: WorkMarkdown
    let english: Bool

    var sections: [[WorkMarkdown.Block]] {
        var result = [[WorkMarkdown.Block]()]
        for block in document.blocks {
            if case .prose(_, let level) = block.content,
                level > 0, !block.nest.quote, block.nest.marker == nil
            {
                result.append([])
            }
            result[result.count - 1].append(block)
        }
        return result
    }

    private func paragraphs(_ blocks: [WorkMarkdown.Block]) -> some View {
        let preview = document.previewID
        return VStack(alignment: .leading, spacing: 9) {
            ForEach(blocks) { block in
                WorkParagraph(block: block, english: english, preview: block.id == preview)
            }
        }
    }

    private func chapter(_ blocks: [WorkMarkdown.Block], number: Int) -> some View {
        let colors: [Color] =
            number % 3 == 1 ? [.cyan, .blue] : number % 3 == 2 ? [.blue, .indigo] : [.indigo, .purple]
        return HStack(alignment: .top, spacing: 14) {
            Text(String(format: "%02d", number))
                .deskFont(.system(size: 12, weight: .semibold, design: .rounded))
                .monospacedDigit().foregroundStyle(.white)
                .frame(width: 30, height: 30)
                .background(
                    LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing),
                    in: .rect(cornerRadius: 10)
                )
                .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.white.opacity(0.32)))
                .shadow(color: colors[0].opacity(0.13), radius: 7, y: 3)
            paragraphs(blocks)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    var body: some View {
        let rows = sections
        VStack(alignment: .leading, spacing: 15) {
            if let lead = rows.first, !lead.isEmpty {
                paragraphs(lead)
                    .padding(.leading, 16).padding(.vertical, 4)
                    .overlay(alignment: .leading) {
                        Capsule().fill(
                            LinearGradient(
                                colors: [.cyan, .indigo, .purple], startPoint: .top, endPoint: .bottom)
                        ).frame(width: 3)
                    }
            }
            ForEach(rows.indices.dropFirst(), id: \.self) { i in
                if i > 1 { Divider().opacity(0.55).padding(.leading, 44) }
                chapter(rows[i], number: i)
            }
        }
    }
}
