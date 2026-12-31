import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Only this in-memory handoff survives a trip through ConnectorSetup.
@MainActor final class MaterialLibrary: ObservableObject {
    let store: MaterialStore
    let search = MaterialSearch()
    @Published private(set) var records = [MaterialRecord]()
    @Published private(set) var progress: String?
    @Published var filter = MaterialFilter()
    @Published private(set) var lastImport = Set<UUID>()
    @Published var notice = ""
    enum Operation {
        case importing, analyzing, removing, loading
        func failureTitle(_ en: Bool) -> String {
            switch self {
            case .importing: en ? "Import failed" : "导入失败"
            case .analyzing: en ? "Analysis failed" : "提炼失败"
            case .removing: en ? "Removal failed" : "撤下失败"
            case .loading: en ? "Could not load materials" : "资料读取失败"
            }
        }
    }
    private(set) var failedOperation = Operation.importing
    @Published private(set) var failures = [String]()
    @Published private(set) var noText = Set<MaterialRecord>()
    var pending: (account: ConnectorInfo, session: FeishuMaterialSession)?
    var resume: FeishuMaterialSession?

    init(root: URL) { store = MaterialStore(root: root) }

    func report(_ operation: Operation, _ messages: [String]) {
        failedOperation = operation
        failures = messages
    }

    static func skipNotice(_ files: [MaterialRecord], english: Bool) -> String {
        let names = files.prefix(2).map(\.name).joined(separator: english ? ", " : "、") + (files.count > 2 ? "…" : "")
        return english ? "Skipped \(files.count) with no extractable text · \(names)" : "已跳过 \(files.count) 份空白或无可提炼文本的资料 · \(names)"
    }

    func prepareApproval(_ files: [MaterialRecord], app: JarvisStore) async throws -> MaterialApproval? {
        notice = ""
        failures = []
        let skipped = try await MaterialDream.noText(in: files, store: store)
        try Task.checkCancellation()
        guard store.current(files) else { throw MaterialStore.Failure.changedDuringRead }
        noText.formUnion(skipped)
        if !skipped.isEmpty { notice = Self.skipNotice(skipped, english: app.english) }
        let eligible = files.filter { !noText.contains($0) }
        guard !eligible.isEmpty else { return nil }
        // Demo checks stop before accessing the signed-in user's approval scope.
        if app.isDemo {
            let count = eligible.count
            let result = app.t("本机检查完成，\(count) 份可读取。未发送资料。", "Checked locally. \(count) readable. Nothing sent.")
            notice = [result, notice].filter { !$0.isEmpty }.joined(separator: " ")
            return nil
        }
        return MaterialApproval(eligible, history: try DreamHistory.read(app.home), app: app, skipped: skipped)
    }

    func finishAuthorization(in app: JarvisStore) {
        guard pending != nil else { return }
        pending = nil
        app.openMaterials()
    }

    func reload(english: Bool) async {
        do {
            records = try await store.list()
            noText.formIntersection(records)
        }
        catch is CancellationError { return }
        catch { report(.loading, [(error as? MaterialStore.Failure)?.message(english: english) ?? error.localizedDescription]) }
    }

    func didRevoke(_ record: MaterialRecord, english: Bool) async {
        records.removeAll { $0.id == record.id }
        lastImport.remove(record.id)
        failures = []
        notice = english ? "Removed the local copy and its derived memories." : "已撤下本机副本并清除关联记忆。"
        await reload(english: english)
    }

    func upload(_ urls: [URL], english: Bool) async {
        guard progress == nil, !urls.isEmpty else { return }
        defer { progress = nil }
        var added = 0, updated = 0, skipped = 0
        var errors = [String]()
        var imported = Set<UUID>()
        notice = ""
        failures = []
        for (index, url) in urls.enumerated() {
            progress = "\(index + 1) / \(urls.count)   \(url.lastPathComponent)"
            guard TranscriptFile.previewExtensions.contains(url.pathExtension.lowercased()) else {
                errors.append(url.lastPathComponent + (english ? " · Unsupported format" : " · 不支持此格式"))
                continue
            }
            do {
                if try url.resourceValues(forKeys: [.isPackageKey]).isPackage == true && url.hasDirectoryPath {
                    errors.append(url.lastPathComponent + (english ? " · Save as a single file first" : " · 请先另存为单个文件"))
                    continue
                }
                let result = try await store.upload(url)
                imported.insert(result.record.id)
                switch result.outcome {
                case .added: added += 1
                case .updated: updated += 1
                case .skipped: skipped += 1
                }
            } catch {
                let message = (error as? MaterialStore.Failure)?.message(english: english) ?? error.localizedDescription
                errors.append(url.lastPathComponent + " · " + message)
            }
        }
        lastImport = imported
        report(.importing, errors)
        notice = english ? "\(added) added · \(updated) updated · \(skipped) unchanged"
                         : "新增 \(added) 份 · 覆盖 \(updated) 份 · 跳过 \(skipped) 份"
        await reload(english: english)
    }

    func save(_ payload: FeishuMaterialPayload, english: Bool) async throws {
        let result = try await store.importFeishu(
            data: payload.data, title: payload.title, format: payload.format, account: payload.account,
            kind: payload.kind, sourceID: payload.sourceID, revision: payload.revision)
        lastImport = [result.record.id]
        failures = []
        switch result.outcome {
        case .added: notice = english ? "Imported" : "导入成功"
        case .updated: notice = english ? "Local copy updated" : "已更新本机副本"
        case .skipped: notice = english ? "Unchanged · Skipped" : "内容相同，已跳过"
        }
        await reload(english: english)
    }
}

/// Present the existing connector setup in its own section, never run chat setup's apply/sync.
struct MaterialAuthorization: ViewModifier {
    @EnvironmentObject private var app: JarvisStore
    let library: MaterialLibrary
    @State private var target: ConnectorInfo?

    func body(content: Content) -> some View {
        content.onAppear { target = library.pending?.account }
            .sheet(item: $target, onDismiss: {
                library.finishAuthorization(in: app)
            }) { item in
                let session = library.pending?.session
                ConnectorSetup(item: item, materialKind: session?.kind, cliPurpose: session?.cliPurpose,
                               cliAccount: session?.account ?? "", materialsAuthorized: {
                    guard let session, library.pending?.session === session else { return }
                    library.resume = session
                }).environmentObject(app)
            }
    }
}

enum MaterialFileType: CaseIterable {
    case image, markdown, html, presentation, spreadsheet, document, pdf, text, audio, video, code, json, diagram

    init(extension ext: String) {
        let key = ext.lowercased()
        switch key {
        case "md", "markdown": self = .markdown
        case "htm", "html": self = .html
        case "ppt", "pptx", "key": self = .presentation
        case "xls", "xlsx", "numbers", "ods", "csv", "tsv": self = .spreadsheet
        case "pdf": self = .pdf
        case "txt", "log", "eml": self = .text
        case "json": self = .json
        case "mmd", "mermaid": self = .diagram
        case "svg": self = .image
        default:
            if TranscriptFile.imageExtensions.contains(key) { self = .image }
            else if TranscriptFile.audioExtensions.contains(key) { self = .audio }
            else if TranscriptFile.videoExtensions.contains(key) { self = .video }
            else if TranscriptFile.officeExtensions.contains(key) { self = .document }
            else { self = .code }
        }
    }

    var styles: (zh: String, en: String, icon: String, color: Color) {
        switch self {
        case .image: ("图像", "Images", "photo", .teal)
        case .markdown: ("Markdown", "Markdown", "text.alignleft", .indigo)
        case .html: ("网页", "Web pages", "globe", .blue)
        case .presentation: ("演示文稿", "Presentations", "rectangle.on.rectangle.angled", .orange)
        case .spreadsheet: ("表格", "Spreadsheets", "tablecells", .green)
        case .document: ("文档", "Documents", "doc.text", .blue)
        case .pdf: ("PDF", "PDF", "doc.richtext", .red)
        case .text: ("纯文本", "Plain text", "doc.plaintext", .secondary)
        case .audio: ("音频", "Audio", "waveform", .purple)
        case .video: ("视频", "Videos", "film", .pink)
        case .code: ("代码", "Code", "chevron.left.forwardslash.chevron.right", .indigo)
        case .json: ("JSON", "JSON", "curlybraces", .orange)
        case .diagram: ("图表", "Diagrams", "point.3.connected.trianglepath.dotted", .teal)
        }
    }
}

struct MaterialFilter: Hashable {
    enum Source: CaseIterable { case all, feishu, local }
    var source = Source.all
    var type: MaterialFileType?
    var query = ""

    func matches(_ record: MaterialRecord) -> Bool {
        switch source {
        case .all: break
        case .feishu: guard record.kind == "document" || record.kind == "meeting" else { return false }
        case .local: guard record.kind == "local" else { return false }
        }
        guard type == nil || type == record.fileType else { return false }
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return term.isEmpty || record.name.localizedCaseInsensitiveContains(term)
    }
}

private extension MaterialRecord {
    var fileType: MaterialFileType { MaterialFileType(extension: fileURL.pathExtension) }
    func sourceLabel(_ en: Bool) -> String {
        switch kind {
        case "meeting": en ? "Meeting notes" : "飞书会议纪要"
        case "document": en ? "Feishu doc" : "飞书文档"
        default: en ? "Local file" : "本地上传"
        }
    }
}

/// Search the same list used to build the single-use approval. This is strictly
/// a local filename filter and never opens a document or calls the model.
struct MaterialNameSearch: View {
    @EnvironmentObject private var app: JarvisStore
    @ObservedObject var library: MaterialLibrary

    var body: some View {
        MemorySearch(text: $library.filter.query, hint: app.t("搜索文件名", "Search file names"))
            .accessibilityIdentifier("materials.search")
    }
}

private struct MaterialToolbar: View {
    @Binding var filter: MaterialFilter
    @Binding var grid: Bool
    let en: Bool

    var body: some View {
        HStack(spacing: 6) {
            HStack(spacing: 3) {
                tab(.all, en ? "All" : "全部")
                tab(.feishu, en ? "Feishu" : "飞书导入", icon: "paperplane")
                tab(.local, en ? "Local" : "本地上传", icon: "square.and.arrow.up")
            }
            .padding(3).background(MemoryPalette.hover, in: .rect(cornerRadius: 10))
            Spacer(minLength: 8)
            Menu {
                Picker(en ? "File type" : "文件类型", selection: $filter.type) {
                    Text(en ? "All types" : "全部类型").tag(nil as MaterialFileType?)
                    ForEach(MaterialFileType.allCases, id: \.self) { type in
                        Label(en ? type.styles.en : type.styles.zh, systemImage: type.styles.icon).tag(Optional(type))
                    }
                }.pickerStyle(.inline)
            } label: {
                let title = filter.type.map { en ? $0.styles.en : $0.styles.zh } ?? (en ? "Filter" : "筛选")
                Label(title, systemImage: "line.3.horizontal.decrease")
                    .foregroundStyle(filter.type == nil ? Color.secondary : Color.accentColor)
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .padding(.horizontal, 10).frame(height: 32)
            .background(Color.primary.opacity(filter.type == nil ? 0.045 : 0.08), in: .rect(cornerRadius: 9))
            .help(en ? "Filter by file type" : "按文件类型筛选")
            .accessibilityIdentifier("materials.filter")
            if filter.type != nil {
                Button { filter.type = nil } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary).frame(width: 20, height: 32)
                }.help(en ? "Clear file type" : "清除文件类型筛选")
                .accessibilityLabel(en ? "Clear file type" : "清除文件类型筛选")
            }
            layout(false, "list.bullet", en ? "List view" : "列表视图")
            layout(true, "square.grid.2x2", en ? "Grid view" : "网格视图")
        }
        .buttonStyle(.plain).lineLimit(1)
    }

    private func tab(_ source: MaterialFilter.Source, _ name: String, icon: String? = nil) -> some View {
        let selected = filter.source == source
        return Button { filter.source = source } label: {
            HStack(spacing: 6) {
                if let icon { Image(systemName: icon) }
                Text(name)
            }.font(.system(size: 13, weight: .medium)).padding(.horizontal, 10).frame(height: 28)
        }.buttonStyle(MaterialOptionStyle(selected: selected))
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("materials.source.\(source)")
    }

    private func layout(_ isGrid: Bool, _ icon: String, _ name: String) -> some View {
        Button { grid = isGrid } label: {
            Image(systemName: icon).font(.system(size: 15, weight: .medium)).frame(width: 34, height: 32)
        }.buttonStyle(MaterialOptionStyle(selected: grid == isGrid))
        .help(name).accessibilityLabel(name).accessibilityAddTraits(grid == isGrid ? .isSelected : [])
        .accessibilityIdentifier(isGrid ? "materials.grid" : "materials.list")
    }
}

private struct MaterialOptionStyle: ButtonStyle {
    let selected: Bool
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(selected ? MemoryPalette.ink : MemoryPalette.muted)
            .background(configuration.isPressed ? MemoryPalette.hover : selected ? MemoryPalette.paper : .clear,
                        in: .rect(cornerRadius: 7))
            .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(selected ? MemoryPalette.line : .clear))
            .contentShape(Rectangle())
    }
}

private struct MaterialCard: View {
    let record: MaterialRecord
    let en: Bool
    let processing: MaterialProcessing
    @State private var thumbnail: CGImage?
    @State private var hovered = false

    var body: some View {
        let style = record.fileType.styles
        VStack(alignment: .leading, spacing: 10) {
            Rectangle().fill(style.color.opacity(0.085)).frame(height: 92)
                .overlay {
                    if let thumbnail {
                        Image(decorative: thumbnail, scale: 1).resizable().scaledToFill()
                    } else {
                        Image(systemName: style.icon).font(.system(size: 32, weight: .regular)).foregroundStyle(style.color)
                    }
                }
                .clipShape(.rect(cornerRadius: 8))
            Text(verbatim: record.name).font(.system(size: 14, weight: .medium)).lineLimit(1).truncationMode(.middle)
            HStack(spacing: 4) {
                Text(record.sourceLabel(en))
                Spacer(minLength: 0)
                Text(record.fileURL.pathExtension.uppercased()).fontWeight(.medium)
            }.foregroundStyle(.secondary).lineLimit(1)
            MaterialStateLabel(status: processing, en: en)
            Text(record.updatedAt, format: .dateTime.year().month(.twoDigits).day().hour().minute())
                .font(.memoryNumber(11)).foregroundStyle(MemoryPalette.muted)
                .lineLimit(1).minimumScaleFactor(0.85)
        }
        .font(.callout).padding(13)
        .modifier(MemoryPanel(selected: hovered, color: MemoryPalette.project))
        .contentShape(Rectangle()).onHover { hovered = $0 }
        .task(id: record.fileURL) {
            thumbnail = nil
            let file = TranscriptFile(path: record.fileURL.lastPathComponent, location: "")
            guard file.image || file.video else { return }
            let image = await ThumbnailJobs.shared.load(file, in: record.fileURL.deletingLastPathComponent())
            if !Task.isCancelled { thumbnail = image }
        }
    }
}

enum MaterialProcessing {
    case preview, waiting, repair, partial, paused, running, done, held, failed, unreadable
    func label(_ en: Bool) -> String {
        switch self {
        case .preview: en ? "Preview only" : "仅预览"
        case .waiting: en ? "Local · confirm to analyze" : "仅本机 · 待确认提炼"
        case .repair: en ? "Recheck needs consent" : "待确认重整"
        case .partial: en ? "Partly read" : "部分已读"
        case .paused: en ? "Dreaming paused" : "提炼已暂停"
        case .running: en ? "Processing" : "记忆提炼中"
        case .done: en ? "Processed" : "已处理"
        case .held: en ? "On hold" : "暂缓处理"
        case .failed: en ? "Processing failed" : "提炼失败"
        case .unreadable: en ? "Unavailable or unreadable text" : "副本不可用或无可读正文"
        }
    }

    @MainActor static func status(_ record: MaterialRecord, runtime: DreamRuntime) -> Self {
        guard let date = record.dreamChangedAt, MaterialDream.supports(record) else { return .preview }
        let ref = MaterialDream.reference(record)
        if runtime.processingMaterials[ref] == date { return .running }
        if runtime.unreadableMaterials[ref] == date { return .unreadable }
        if runtime.failedMaterials[ref] == date || runtime.materialScanFailed { return .failed }
        if runtime.history.repairQueue?.contains(ref) == true { return .repair }
        if runtime.history.heldRefs?.contains(ref) == true { return .held }
        if runtime.history.seen[ref]?.at == date {
            if let n = runtime.history.materialLengths?[ref],
               DreamHistory.firstUncoveredOffset(spans: runtime.history.coveredIntervals(for: ref), totalLength: n) != nil {
                return .partial
            }
            return .done
        }
        return runtime.paused ? .paused : .waiting
    }
}

private struct MaterialStateLabel: View {
    let status: MaterialProcessing
    let en: Bool

    private var tint: Color {
        switch status {
        case .done: MemoryPalette.knowledge
        case .repair, .held, .partial, .paused: MemoryPalette.task
        case .unreadable, .failed: MemoryPalette.danger
        case .running: MemoryPalette.project
        case .waiting, .preview: MemoryPalette.muted
        }
    }

    var body: some View {
        HStack(spacing: 5) {
            Circle().fill(tint).frame(width: 6, height: 6).accessibilityHidden(true)
            Text(status.label(en)).lineLimit(1).minimumScaleFactor(0.85)
        }
        .font(.system(size: 11.5, weight: .medium))
        .foregroundStyle(tint)
        .help(status.label(en))
    }
}

struct MaterialsView: View {
    @EnvironmentObject private var runtime: DreamRuntime
    private func status(_ record: MaterialRecord) -> MaterialProcessing {
        library.noText.contains(record) ? .preview : MaterialProcessing.status(record, runtime: runtime)
    }
    @ViewBuilder private func memoryProgress(_ rows: [MaterialRecord]) -> some View {
        let latest = library.filter == MaterialFilter() && !library.notice.isEmpty && !library.lastImport.isEmpty
        let states = rows.filter { !latest || library.lastImport.contains($0.id) }.map(status).filter { $0 != .preview }
        let done = states.filter { $0 == .done }.count
        let repairs = states.filter { $0 == .repair }.count
        if !states.isEmpty {
            HStack(spacing: 10) {
                let scope = latest ? app.t("本次导入", "Latest import") : app.t("可提炼资料", "Eligible files")
                Image(systemName: "doc.text.magnifyingglass").foregroundStyle(MemoryPalette.project)
                Text(scope)
                Text("\(done)/\(states.count)").font(.memoryNumber(12))
                Text(app.t("已处理", "processed"))
                ProgressView(value: Double(done), total: Double(states.count))
                    .tint(MemoryPalette.bar).frame(maxWidth: 160)
                if states.contains(.running) { ProgressView().controlSize(.small) }
                Spacer(minLength: 0)
                if repairs > 0 {
                    Label(en ? "Rechecks pending · \(repairs)" : "\(repairs) 份待确认重整", systemImage: "arrow.clockwise")
                        .foregroundStyle(MemoryPalette.task).monospacedDigit()
                }
            }
            .font(.callout).foregroundStyle(MemoryPalette.muted)
            .padding(.horizontal, 12).padding(.vertical, 10)
            .background(MemoryPalette.soft, in: .rect(cornerRadius: 9))
            .help(app.t("仅统计可提炼的资料，处理后不一定产生新记忆。", "Only eligible files count. Processing may yield no new memories."))
        }
    }

    @EnvironmentObject private var app: JarvisStore
    @ObservedObject var library: MaterialLibrary
    @State private var importing: FeishuMaterialSession?
    @EnvironmentObject private var memories: MemoryStore
    @State private var preview: MaterialRecord?
    @State private var approval: MaterialApproval?
    @State private var checking: [MaterialRecord]?
    @State private var removal: MaterialRecord?
    @State private var removing = false
    @State private var errorsVisible = false
    @AppStorage("jarvis.materials.grid") private var grid = false
    private var en: Bool { app.english }

    var body: some View {
        let rows = library.records.filter(library.filter.matches)
        VStack(spacing: 14) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) {
                    fileCount(rows)
                    Spacer(minLength: 6)
                    importActions(rows)
                }
                VStack(alignment: .leading, spacing: 10) {
                    fileCount(rows)
                    importActions(rows)
                }
            }.disabled(library.progress != nil)
            MaterialToolbar(filter: $library.filter, grid: $grid, en: en)
            if !library.notice.isEmpty || !library.failures.isEmpty {
                let hidden = library.records.filter { library.lastImport.contains($0.id) && !library.filter.matches($0) }
                HStack {
                    Text(library.notice).lineLimit(2).foregroundStyle(.secondary)
                    if !library.notice.isEmpty && !hidden.isEmpty {
                        Text(en ? "\(hidden.count) hidden by filters" : "当前筛选未显示 \(hidden.count) 份")
                            .foregroundStyle(.secondary)
                        if hidden.count == 1 {
                            Button(app.t("查看本次上传", "View import")) { preview = hidden.first }.buttonStyle(.link)
                        } else {
                            Menu(app.t("查看未显示的资料", "Hidden imports")) {
                                ForEach(hidden) { item in
                                    Button(item.name) { preview = item }
                                }
                            }.menuStyle(.borderlessButton).fixedSize()
                        }
                    }
                    Spacer()
                    if !library.failures.isEmpty {
                        Button(en ? "Errors (\(library.failures.count))" : "查看失败原因（\(library.failures.count)）") {
                            errorsVisible = true
                        }.buttonStyle(.link).foregroundStyle(.orange)
                    }
                    Button { library.notice = ""; library.report(.importing, []) } label: {
                        Image(systemName: "xmark").accessibilityLabel(app.t("关闭", "Close"))
                    }.buttonStyle(.plain)
                }.font(.callout)
            }
            memoryProgress(rows)
            if library.records.isEmpty {
                VStack(spacing: 12) {
                    Image(systemName: "folder.badge.plus").font(.system(size: 42, weight: .light))
                        .foregroundStyle(app.accent).padding(.bottom, 4)
                    Text(app.t("还没有资料", "No materials yet")).font(.title2.weight(.semibold))
                    Text(app.t("从飞书导入或上传本地文件，即可在这里离线预览。", "Import from Feishu or upload files to preview them offline."))
                        .foregroundStyle(.secondary).multilineTextAlignment(.center)
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if rows.isEmpty {
                ContentUnavailableView {
                    Label(app.t("没有符合条件的资料", "No matching materials"), systemImage: "line.3.horizontal.decrease.circle")
                } actions: {
                    Button(app.t("清除筛选", "Clear filters")) { library.filter = MaterialFilter() }
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    if grid {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 186), spacing: 14)], spacing: 14) {
                            ForEach(rows) { record in
                                Button { preview = record } label: {
                                    MaterialCard(record: record, en: en, processing: status(record)).id(record.fileURL)
                                }.help(record.name)
                                .contextMenu { actions(record) }
                                .overlay(alignment: .topTrailing) {
                                    Menu { actions(record) } label: { Image(systemName: "ellipsis.circle") }
                                        .menuStyle(.borderlessButton).menuIndicator(.hidden).frame(width: 18)
                                        .padding(5).background(MemoryPalette.paper, in: Circle()).padding(8)
                                        .accessibilityLabel(app.t("资料操作", "File actions"))
                                }
                            }
                        }
                    } else {
                        LazyVStack(spacing: 0) {
                            columns(nil).font(.callout).foregroundStyle(MemoryPalette.muted).padding(.trailing, 26).padding(.bottom, 10)
                            ForEach(rows) { record in
                                Divider()
                                HStack {
                                    Button { preview = record } label: {
                                        columns(record).frame(height: 58).contentShape(Rectangle())
                                    }.help(record.name)
                                    Menu { actions(record) } label: { Image(systemName: "ellipsis.circle") }
                                        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                                        .accessibilityLabel(app.t("资料操作", "File actions"))
                                }.contextMenu { actions(record) }
                            }
                        }.padding(.horizontal, 4)
                    }
                }
                .buttonStyle(.plain).disabled(library.progress != nil)
                .id(library.filter)
            }
        }
        .task {
            if let session = library.resume { library.resume = nil; importing = session }
        }
        .task(id: checking) {
            guard let checking else { return }
            defer { self.checking = nil }
            do {
                approval = try await library.prepareApproval(checking, app: app)
            } catch is CancellationError {
                return
            } catch {
                library.report(.analyzing, [app.t("无法读取所选资料，请检查文件是否完好或已变更，重新选择后再试。",
                                                   "Could not read the selection. Check for damaged or changed files and select again.")])
            }
        }
        .disabled(removing || checking != nil)
        .overlay {
            if removing {
                ProgressView(app.t("正在撤下资料…", "Removing material…"))
                    .padding(18).background(.regularMaterial, in: .rect(cornerRadius: 12))
            } else if checking != nil {
                ProgressView(app.t("正在本机检查资料…", "Checking files locally…"))
                    .padding(18).background(.regularMaterial, in: .rect(cornerRadius: 12))
            }
        }
        .sheet(item: $removal) { record in
            MaterialRemovalSheet(record: record) {
                removing = true
                Task {
                    defer { removing = false }
                    do { _ = try await runtime.revoke(record, app: app, library: memories) }
                    catch { library.report(.removing, [app.t("撤下尚未完成。请检查磁盘空间并重启以恢复。", "Removal incomplete. Check disk space and restart to recover.")]) }
                }
            }.environmentObject(app)
        }
        .sheet(item: $approval) { request in
            MaterialApprovalSheet(request: request) {
                Task {
                    do {
                        try await runtime.study(request, app: app, library: memories)
                        library.notice = app.t("本轮整理已结束。未读部分可再次确认提炼。", "Pass finished. Confirm another pass to continue reading.")
                    } catch is CancellationError {
                        library.notice = app.t("本轮已取消，请重新确认。", "Pass canceled. Confirm again to retry.")
                    } catch {
                        library.report(.analyzing, [app.t("整理未完成。请检查资料是否可读、模型登录和完整访问权限，稍后重新确认。",
                                                  "Analysis incomplete. Check the file, sign-in and Full Access before confirming again.")])
                    }
                }
            }.environmentObject(app)
        }
        .sheet(item: $preview) { item in
            ChatFilePreview(file: TranscriptFile(path: item.fileURL.lastPathComponent, location: ""),
                            root: item.fileURL.deletingLastPathComponent(), en: en, materialName: item.name,
                            dismiss: { preview = nil })
                .id(item.fileURL).sheetBounds(width: 980, height: 720)
        }
        .sheet(isPresented: $errorsVisible) {
            VStack(alignment: .leading, spacing: 16) {
                Text(library.failedOperation.failureTitle(en)).font(.title2)
                ScrollView { Text(verbatim: library.failures.joined(separator: "\n")).textSelection(.enabled) }
                Button(app.t("关闭", "Close")) { errorsVisible = false }.keyboardShortcut(.cancelAction)
            }.padding(24).sheetBounds(width: 520, height: 300)
        }
        .sheet(item: $importing, onDismiss: {
            if library.pending != nil { app.navigate(.page(.connectors)) }
        }) { session in
            FeishuMaterialImport(session: session, authorize: { id in
                if let item = ConnectorHub.shared.items.first(where: { $0.id == id && $0.provider == "feishu" }) {
                    library.pending = (item, session)
                } else {
                    library.report(.importing, [app.t("飞书账号已变化，请重新选择。", "Feishu accounts changed. Select again.")])
                }
                importing = nil
            }, save: { payload in try await library.save(payload, english: en) }).environmentObject(app)
        }
    }

    @ViewBuilder private func fileCount(_ rows: [MaterialRecord]) -> some View {
        if let progress = library.progress {
            HStack {
                ProgressView().controlSize(.small)
                Text(verbatim: progress).lineLimit(1).truncationMode(.middle)
            }
        } else if library.filter != MaterialFilter() {
            HStack {
                Text("\(rows.count) / \(library.records.count)").font(.memoryNumber(13))
                Button(app.t("清除筛选", "Clear filters")) { library.filter = MaterialFilter() }
                    .buttonStyle(.link)
            }
        } else {
            HStack(spacing: 6) {
                Text(String(rows.count)).font(.memoryNumber(17, weight: .medium))
                Text(app.t("份本机副本", "local copies")).foregroundStyle(MemoryPalette.muted)
            }
        }
    }

    private func importActions(_ rows: [MaterialRecord]) -> some View {
        let eligible = rows.filter { status($0) != .preview }
        return HStack(spacing: 10) {
            Button { request(eligible) } label: {
                let label = eligible.count == 1 ? "Review 1 file…" : "Review \(eligible.count) files…"
                Label(app.isDemo ? app.t("检查可读正文", "Check readable text") : (en ? label : "确认整理 \(eligible.count) 份…"),
                      systemImage: app.isDemo ? "doc.text.magnifyingglass" : "sparkles")
                    .monospacedDigit()
            }
            .buttonStyle(MemoryActionStyle())
            .disabled(runtime.running != nil || eligible.isEmpty)
            .accessibilityIdentifier("materials.analyze")
            .help(app.isDemo ? app.t("测试库仅在本机检查，不会发送资料。", "This demo checks text offline.")
                  : app.t("先核对当前列表中可提炼的版本，确认后才发送。", "Review eligible versions in this list before sending."))
            if !app.isDemo {
                Menu {
                    Button(app.t("飞书文档", "Feishu documents")) { start("document") }
                    Button(app.t("飞书会议纪要", "Feishu meeting notes")) { start("meeting") }
                } label: {
                    HStack(spacing: 6) {
                        ConnectorLogo(id: "feishu", size: 18)
                        Text(app.t("飞书导入", "Import from Feishu"))
                        Image(systemName: "chevron.down").font(.caption)
                    }
                }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                    .accessibilityIdentifier("materials.feishu")
                Button(action: chooseFiles) {
                    Label(app.t("本地上传", "Upload files"), systemImage: "square.and.arrow.up")
                }.buttonStyle(MemoryActionStyle(kind: .primary)).accessibilityIdentifier("materials.upload")
            }
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    @ViewBuilder private func actions(_ record: MaterialRecord) -> some View {
        if status(record) != .preview {
            Button(app.isDemo ? app.t("检查可读正文", "Check readable text") : app.t("确认提炼或重整…", "Analyze or recheck…")) { request([record]) }
                .disabled(runtime.running != nil).accessibilityIdentifier("materials.study")
        }
        Button(app.t("撤下资料…", "Remove material…"), role: .destructive) { removal = record }
            .accessibilityIdentifier("materials.remove")
    }

    private func request(_ files: [MaterialRecord]) {
        guard !files.isEmpty, checking == nil else { return }
        checking = files
    }

    private func start(_ kind: String) {
        library.notice = ""
        library.report(.importing, [])
        importing = FeishuMaterialSession(kind: kind)
    }

    private func columns(_ record: MaterialRecord?) -> some View {
        HStack(spacing: 12) {
            HStack(spacing: 10) {
                if let record {
                    let style = record.fileType.styles
                    Image(systemName: style.icon)
                        .font(.system(size: 17)).frame(width: 32, height: 36)
                        .foregroundStyle(style.color).background(style.color.opacity(0.09), in: .rect(cornerRadius: 8))
                    VStack(alignment: .leading, spacing: 3) {
                        Text(verbatim: record.name).fontWeight(.medium).truncationMode(.middle)
                        MaterialStateLabel(status: status(record), en: en)
                    }
                } else { Text(app.t("名称", "Name")) }
            }.frame(maxWidth: .infinity, alignment: .leading)
            Group {
                if let record {
                    Text(record.sourceLabel(en))
                } else { Text(app.t("来源", "Source")) }
            }.frame(width: 84, alignment: .leading)
            Text(record?.fileURL.pathExtension.uppercased() ?? app.t("格式", "Format"))
                .frame(width: 58, alignment: .leading)
            Group {
                if let record {
                    Text(record.updatedAt, format: .dateTime.year().month(.twoDigits).day().hour().minute())
                        .font(.memoryNumber(11.5)).foregroundStyle(MemoryPalette.muted)
                } else { Text(app.t("导入时间", "Imported")) }
            }.frame(width: 160, alignment: .leading)
            Image(systemName: "chevron.right").foregroundStyle(.tertiary).opacity(record == nil ? 0 : 1)
        }.lineLimit(1)
    }

    private func chooseFiles() {
        let panel = NSOpenPanel()
        panel.title = app.t("本地上传", "Upload files")
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = TranscriptFile.previewExtensions.compactMap { UTType(filenameExtension: $0) }
        panel.message = app.t("文件保存到本机，同路径重传会覆盖已变化的内容。在资料库确认发送后才会提炼记忆。",
                              "Files are copied locally. Re-upload to replace changed content. Confirm a pass in Materials before sending files to the model.")
        ChatPreviewWindows.shared.chooseFiles(panel) { urls in
            Task { await library.upload(urls, english: en) }
        }
    }
}
