import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Only this in-memory handoff survives a trip through ConnectorSetup.
@MainActor final class MaterialLibrary: ObservableObject {
    let store: MaterialStore
    let reader: ReadingHost
    @Published private(set) var projects = [ReadingHost.Project]()
    @Published private(set) var cleanupPending = false
    private var revision = 0
    @Published private(set) var records = [MaterialRecord]()
    @Published private(set) var progress: String?
    @Published var filter = MaterialFilter()
    @Published private(set) var lastImport = Set<UUID>()
    @Published var notice = ""
    @Published var failures = [String]()
    var pending: (account: ConnectorInfo, session: FeishuMaterialSession)?
    var resume: FeishuMaterialSession?

    init(root: URL, runtime: URL = ConnectorRuntime.resources) {
        store = MaterialStore(root: root)
        reader = ReadingHost(root: root, runtime: runtime)
    }

    func finishAuthorization(in app: JarvisStore) {
        guard pending != nil else { return }
        pending = nil
        app.openMaterials()
    }

    func reload(english: Bool) async {
        revision += 1
        let stamp = revision
        do {
            let rows = try await store.list()
            guard stamp == revision else { return }
            records = rows
            if FileManager.default.fileExists(atPath: store.root.appendingPathComponent(".reading").path) {
                let result: ReadingHost.Catalog = try await reader.run(.init(command: "sync"))
                guard stamp == revision else { return }
                projects = result.projects
                cleanupPending = result.failed > 0
            } else {
                projects = []
                cleanupPending = false
            }
        } catch is CancellationError { return }
        catch {
            guard stamp == revision else { return }
            cleanupPending = true
            projects = []
            records = (try? await store.list()) ?? []
        }
    }

    func withdraw(_ record: MaterialRecord, english: Bool) async {
        guard progress == nil else { return }
        progress = english ? "Removing…" : "正在撤下…"
        defer { progress = nil }
        notice = ""
        failures = []
        do {
            try await store.withdraw(record)
            lastImport.remove(record.id)
            await reload(english: english)
            if !cleanupPending {
                notice = english ? "Removed locally. Repair requires a new confirmation." : "本机副本和关联精读已撤下。重整需另行确认。"
            }
        } catch {
            await reload(english: english)
            failures = [english ? "Check the current copy and retry removal." : "请核对当前版本后重试撤下。"]
        }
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
        failures = errors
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
                ConnectorSetup(item: item, materialKind: session?.kind, materialsAuthorized: {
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
        case "json", "jsonl": self = .json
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

    func matches(_ record: MaterialRecord) -> Bool { matches(record, term: "") }

    func matches(_ record: MaterialRecord, term: String) -> Bool {
        switch source {
        case .all: break
        case .feishu: guard record.kind == "document" || record.kind == "meeting" else { return false }
        case .local: guard record.kind == "local" else { return false }
        }
        guard type == nil || type == record.fileType else { return false }
        return term.isEmpty || record.name.localizedCaseInsensitiveContains(term)
            || record.fileURL.pathExtension.localizedCaseInsensitiveContains(term)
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
            .padding(3).background(MemoryStyle.soft, in: .rect(cornerRadius: 9))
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
            }.font(.system(size: 13, weight: selected ? .medium : .regular)).padding(.horizontal, 10).frame(height: 28)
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
            .foregroundStyle(selected ? MemoryStyle.ink : MemoryStyle.muted)
            .background(selected ? MemoryStyle.paper : Color.clear, in: .rect(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(MemoryStyle.line.opacity(selected ? 1 : 0)))
            .opacity(configuration.isPressed ? 0.65 : 1)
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
            Rectangle().fill(style.color.opacity(0.085)).frame(height: 98)
                .overlay {
                    if let thumbnail {
                        Image(decorative: thumbnail, scale: 1).resizable().scaledToFill()
                    } else {
                        Image(systemName: style.icon).font(.system(size: 32, weight: .regular)).foregroundStyle(style.color)
                    }
                }
                .clipShape(.rect(cornerRadius: 8))
            Text(verbatim: record.name).fontWeight(.semibold).lineLimit(1).truncationMode(.middle)
            HStack(spacing: 4) {
                Text(record.sourceLabel(en))
                Spacer(minLength: 0)
                Text(record.fileURL.pathExtension.uppercased()).fontWeight(.medium)
            }.foregroundStyle(.secondary).lineLimit(1)
            Text(processing.label(en)).font(.system(size: 12)).foregroundStyle(processing.tint)
            Text(record.updatedAt, format: .dateTime.year().month(.twoDigits).day().hour().minute())
                .foregroundStyle(.secondary)
        }
        .font(.callout).padding(12)
        .modifier(MemoryPanel(selected: hovered, color: MemoryStyle.blue))
        .contentShape(Rectangle()).onHover { hovered = $0 }
        .task(id: record.fileURL) {
            thumbnail = nil
            let file = TranscriptFile(path: record.fileURL.lastPathComponent, location: "")
            guard file.image || file.video else { return }
            let image = await ThumbnailJobs.shared.load(file, in: record.fileURL.deletingLastPathComponent(), cache: false)
            if !Task.isCancelled { thumbnail = image }
        }
    }
}

extension MaterialRecord {
    var canStudy: Bool {
        size > 0 && size <= 25 * 1024 * 1024 &&
        ["txt", "md", "markdown", "csv", "tsv", "docx", "xlsx", "pdf", "html", "htm", "eml", "json", "jsonl"]
            .contains(fileURL.pathExtension.lowercased())
    }
}

enum MaterialProcessing {
    case preview, available, attached
    var tint: Color { self == .attached ? MemoryStyle.green : MemoryStyle.muted }
    func label(_ en: Bool) -> String {
        switch self {
        case .preview: en ? "Preview only" : "仅预览"
        case .available: en ? "Local · Available for reading" : "仅本机 · 可加入精读"
        case .attached: en ? "In reading projects" : "已加入精读项目"
        }
    }
}

struct MaterialsView: View {
    @State private var reading = false
    @State private var withdrawing: MaterialRecord?

    private func status(_ record: MaterialRecord) -> MaterialProcessing {
        if library.projects.contains(where: { $0.members.contains(record.id) }) { return .attached }
        return record.canStudy ? .available : .preview
    }

    private func removeButton(_ record: MaterialRecord) -> some View {
        Button(role: .destructive) { withdrawing = record } label: {
            Label(app.t("撤下资料…", "Remove material…"), systemImage: "trash")
        }
    }

    @EnvironmentObject private var app: JarvisStore
    @ObservedObject var library: MaterialLibrary
    @Binding var query: String
    @State private var importing: FeishuMaterialSession?
    @State private var preview: MaterialRecord?
    @State private var errorsVisible = false
    @AppStorage("jarvis.materials.grid") private var grid = false
    private var en: Bool { app.english }

    var body: some View {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let rows = library.records.filter { library.filter.matches($0, term: term) }
        VStack(spacing: 14) {
            HStack(spacing: 12) {
                if let progress = library.progress {
                    ProgressView().controlSize(.small)
                    Text(verbatim: progress).lineLimit(1).truncationMode(.middle)
                } else if library.filter != MaterialFilter() || !term.isEmpty {
                    Text("\(rows.count) / \(library.records.count)")
                        .font(MemoryStyle.number()).foregroundStyle(MemoryStyle.muted)
                    Button { clearFilters() } label: {
                        Image(systemName: "xmark.circle.fill").frame(width: 22, height: 28)
                    }.buttonStyle(.plain).foregroundStyle(MemoryStyle.muted)
                        .help(app.t("清除条件", "Clear filters"))
                        .accessibilityLabel(app.t("清除条件", "Clear filters"))
                } else {
                    Text(en ? "\(library.records.count) local copies" : "本机共 \(library.records.count) 份")
                        .foregroundStyle(.secondary).monospacedDigit()
                }
                Spacer()
                Button { reading = true } label: {
                    Label(app.t("资料精读", "Deep reading"), systemImage: "book.pages")
                }.buttonStyle(MemoryAction()).fixedSize().accessibilityIdentifier("materials.read")
                Menu {
                    Button(app.t("飞书文档", "Feishu documents")) { start("document") }
                    Button(app.t("飞书会议纪要", "Feishu meeting notes")) { start("meeting") }
                } label: {
                    HStack(spacing: 6) {
                        ConnectorLogo(id: "feishu", size: 18)
                        Text(app.t("飞书导入", "Import from Feishu")).lineLimit(1)
                        Image(systemName:"chevron.down").font(.caption)
                    }
                }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                    .accessibilityIdentifier("materials.feishu")
                Button(action: chooseFiles) {
                    Label(app.t("本地上传", "Upload files"), systemImage: "square.and.arrow.up")
                }.buttonStyle(MemoryAction(primary: true)).fixedSize().accessibilityIdentifier("materials.upload")
            }.disabled(library.progress != nil)
            MaterialToolbar(filter: $library.filter, grid: $grid, en: en)
            if !library.notice.isEmpty || !library.failures.isEmpty {
                let hidden = library.records.filter { library.lastImport.contains($0.id) && !library.filter.matches($0, term: term) }
                HStack {
                    Text(library.notice).foregroundStyle(.secondary)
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
                    Button { library.notice = ""; library.failures = [] } label: {
                        Image(systemName: "xmark").accessibilityLabel(app.t("关闭", "Close"))
                    }.buttonStyle(.plain)
                }.font(.callout).padding(10).background(MemoryStyle.soft, in: .rect(cornerRadius: 9))
            }
            if library.cleanupPending {
                HStack {
                    Text(app.t("资料或精读项目未能全部清理，请检查磁盘和访问权限。", "Some local cleanup failed. Check storage and access."))
                        .foregroundStyle(.orange)
                    Button(app.t("重试清理", "Retry cleanup")) { Task { await library.reload(english: en) } }
                }
            } else if library.projects.contains(where: { $0.repairs > 0 }) {
                Text(app.t("有精读项目待重整。仅在资料精读中确认后才会发送。", "Repair pending. Confirm in Deep reading to send."))
                    .font(.callout).foregroundStyle(MemoryStyle.amber)
            }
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
                    Button(app.t("清除筛选", "Clear filters")) { clearFilters() }
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    if grid {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 186), spacing: 14)], spacing: 14) {
                            ForEach(rows) { record in
                                Button { preview = record } label: {
                                    MaterialCard(record: record, en: en, processing: status(record)).id(record.fileURL)
                                }.help(record.name).contextMenu { removeButton(record) }
                            }
                        }
                    } else {
                        LazyVStack(spacing: 0) {
                            columns(nil).font(.system(size: 12, weight: .medium)).foregroundStyle(MemoryStyle.muted)
                                .padding(.vertical, 9).padding(.trailing, 32).padding(.horizontal, 10)
                                .background(MemoryStyle.soft, in: .rect(cornerRadius: 8))
                            ForEach(rows) { record in
                                HStack(spacing: 8) {
                                    Button { preview = record } label: {
                                        columns(record).frame(minHeight: 62).contentShape(Rectangle())
                                    }.help(record.name).contextMenu { removeButton(record) }
                                    removeButton(record).labelStyle(.iconOnly).foregroundStyle(.secondary).frame(width: 24)
                                        .help(app.t("撤下资料…", "Remove material…"))
                                        .accessibilityIdentifier("materials.remove")
                                }
                                .padding(.horizontal, 10)
                                .modifier(MemoryHover())
                                Divider().opacity(0.55)
                            }
                        }.padding(.horizontal, 4)
                    }
                }
                .buttonStyle(.plain).disabled(library.progress != nil)
                .id(library.filter)
                .id(term)
            }
        }
        .task {
            if let session = library.resume { library.resume = nil; importing = session }
        }
        .sheet(isPresented: $reading) { ResearchLibrary(library: library).environmentObject(app) }
        .alert(app.t("撤下本机资料？", "Remove local material?"),
               isPresented: Binding(get: { withdrawing != nil }, set: { if !$0 { withdrawing = nil } }),
               presenting: withdrawing) { item in
            Button(app.t("撤下", "Remove"), role: .destructive) {
                Task { await library.withdraw(item, english: en) }
            }
            Button(app.t("取消", "Cancel"), role: .cancel) {}
        } message: { item in
            let names = library.projects.filter { $0.members.contains(item.id) }.map(\.name).joined(separator: "、")
            Text(verbatim: item.name + "\n" + names + "\n" + app.t(
                "删除本机副本及所有项目中受影响的笔记，原文件不变。关联资料需另行确认才会重整。",
                "Deletes the local copy and affected project notes. The original stays intact. Repair requires separate consent."))
        }
        .sheet(item: $preview) { item in
            ChatFilePreview(file: TranscriptFile(path: item.fileURL.lastPathComponent, location: ""),
                            root: item.fileURL.deletingLastPathComponent(), en: en, materialName: item.name,
                            dismiss: { preview = nil })
                .id(item.fileURL).sheetBounds(width: 980, height: 720)
        }
        .sheet(isPresented: $errorsVisible) {
            VStack(alignment: .leading, spacing: 16) {
                Text(app.t("资料操作未完成", "Material errors")).font(.title2)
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
                    library.failures = [app.t("飞书账号已变化，请重新选择。", "Feishu accounts changed. Select again.")]
                }
                importing = nil
            }, save: { payload in try await library.save(payload, english: en) }).environmentObject(app)
        }
    }

    private func clearFilters() {
        query = ""
        library.filter = MaterialFilter()
    }

    private func start(_ kind: String) {
        library.notice = ""
        library.failures = []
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
                        Text(verbatim: record.name).font(.system(size: 14, weight: .medium)).truncationMode(.middle)
                        let state = status(record)
                        Text(state.label(en)).font(.system(size: 12)).foregroundStyle(state.tint)
                    }
                } else { Text(app.t("名称", "Name")) }
            }.frame(maxWidth: .infinity, alignment: .leading)
            Group {
                if let record {
                    Text(record.sourceLabel(en))
                } else { Text(app.t("来源", "Source")) }
            }.frame(width: 96, alignment: .leading)
            Text(record?.fileURL.pathExtension.uppercased() ?? app.t("格式", "Format"))
                .font(MemoryStyle.number()).frame(width: 56, alignment: .leading)
            Group {
                if let record {
                    Text(record.updatedAt, format: .dateTime.year().month(.twoDigits).day().hour().minute())
                } else { Text(app.t("导入时间", "Imported")) }
            }.font(.system(size: 12)).monospacedDigit().frame(width: 142, alignment: .leading)
            Image(systemName: "chevron.right").foregroundStyle(.tertiary).opacity(record == nil ? 0 : 1)
        }.lineLimit(1)
    }

    private func chooseFiles() {
        let panel = NSOpenPanel()
        panel.title = app.t("本地上传", "Upload files")
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = TranscriptFile.previewExtensions.compactMap { UTType(filenameExtension: $0) }
        panel.message = app.t("文件仅保存到本机。同路径更新会撤下旧版及关联笔记，需重新加入项目。只有确认精读后才会发给模型。",
                              "Files stay local. Replacing a copy withdraws related notes. Add it again to read the new revision. Only confirmed readings send text to the model.")
        ChatPreviewWindows.shared.chooseFiles(panel) { urls in
            Task { await library.upload(urls, english: en) }
        }
    }
}
