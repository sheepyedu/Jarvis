import SwiftUI
import AppKit
import Combine

/// The reader owns the scrolling viewport. Compose, search, confirmation,
/// file permissions and all actions which change app state stay native.
struct ReaderHistory: View {
    @EnvironmentObject private var app: JarvisStore
    @EnvironmentObject private var memory: MemoryStore
    @Environment(\.scenePhase) private var phase
    @Environment(\.controlActiveState) private var active
    @Environment(\.colorScheme) private var scheme
    @Environment(\.findJump) private var jump
    @Environment(\.findHighlight) private var match
    @AppStorage(ChatTypography.key) private var size = ChatTypography.defaultSize
    @AppStorage(DeskTypeface.chineseKey) private var chinese = DeskFontFamily.system
    @AppStorage(DeskTypeface.englishKey) private var english = DeskFontFamily.system
    @ObservedObject private var inbox = ReplyInbox.shared
    @State private var history = TranscriptWindow()
    @State private var loaded: String?
    @State private var edge = false
    @State private var bottom = 0
    @State private var destination: URL?
    @State private var preview: Preview?
    @State private var attachment: SentAttachmentPreview?
    @State private var team: Team?
    @State private var inspectingAgent: AgentLaunch?
    @State private var agentNotes = [UUID: String]()
    @ObservedObject var hub: AgentHub
    @Binding var failed: Bool

    private struct Preview: Identifiable {
        let id = UUID()
        let source: String
        let diagram: Bool
    }
    private struct Team: Identifiable {
        let id: String
        let journal: WorkJournal
        let turn: UUID?
    }
    private var chat: UUID? { app.chatID }
    private var front: Bool { app.section == .jarvis && app.mode == .chat && !app.firstRunning }
    private var visible: Bool { front && phase == .active && active != .inactive && edge }
    private var voice: Bool { app.voice.active && app.voice.activeChatID == chat }
    private var waiting: Bool { app.pending != nil && app.pending == chat && !voice }
    private var live: ChatFrame? { voice ? app.voice.liveChat : (waiting ? app.liveChat : nil) }
    private var session: String { chat?.uuidString ?? "voice" }

    private func key(_ row: TranscriptFind.Row?) -> String {
        switch row {
        case .message(let id): id.uuidString
        case .live: "live"
        case nil: ""
        }
    }

    private func updateAgentNotes() {
        var notes = [UUID: String]()
        if front, let chat {
            for run in hub.activeRuns(for: chat) {
                notes[run.id] = hub.live.preview(for: run.id)
            }
        }
        if notes != agentNotes { agentNotes = notes }
    }

    private func page(_ entries: [Entry], offset: Int) -> ReaderPage {
        let en = app.english
        let receipts = chat.map { hub.runs(for: $0) } ?? []
        let runs = Dictionary(uniqueKeysWithValues: receipts.map { ($0.id, $0) })
        var rows = entries[offset...].map { entry in
            var row = ReaderRow(entry)
            if !entry.user, let ids = entry.agentReceipts {
                var seen = Set<UUID>()
                row.agents = ids.compactMap { id in
                    guard seen.insert(id).inserted, let run = runs[id] else { return nil }
                    return ReaderAgent(run, en: en)
                }
            }
            return row
        }
        var turns = Set<String>()
        for index in rows.indices where !turns.insert(rows[index].turn).inserted {
            rows[index].turn = rows[index].id
        }
        if voice && !app.voice.liveUserTranscript.isEmpty {
            rows.append(ReaderRow(id: "speech", text: app.voice.liveUserTranscript, user: true))
        }
        if let live {
            if !rows.contains(where: { $0.turn == live.activity.id.uuidString }) {
                var row = ReaderRow(id: "live", text: live.text)
                row.turn = live.activity.id.uuidString
                row.activity = live.activity
                row.team = voice ? nil : app.liveTeam
                row.voice = voice
                row.full = entries.last?.scope == HomeAccess.full.rawValue
                rows.append(row)
            }
        } else if voice, !app.voice.liveAssistantText.isEmpty {
            rows.append(ReaderRow(id: "live", text: app.voice.liveAssistantText))
        } else if waiting {
            var row = ReaderRow(id: "live", text: app.runningTool.map { $0.label(en) + "…" } ?? app.t("正在思考…", "Thinking…"))
            row.waiting = true
            rows.append(row)
        }
        if let chat {
            let active = app.activeDisplayAgentRuns(for: chat)
            let summarizing = app.isWaitingForAgentSynthesis(chat: chat)
            if !active.isEmpty || summarizing {
                // This row is independent of the live Markdown parser. Agent
                // updates cannot invalidate streamed text or its selection.
                var row = ReaderRow(id: "agents", text: "")
                row.live = false
                row.agents = active.map { ReaderAgent($0, en: en, preview: agentNotes[$0.id]) }
                row.summarizing = summarizing
                rows.append(row)
            }
        }
        let family = "\(english.rawValue)-latin, \(chinese.rawValue)-cjk, -apple-system, sans-serif"
        let style = ReaderSettings(en: en, dark: scheme == .dark,
            points: ChatTypography.sizes.contains(size) ? size : ChatTypography.defaultSize,
            family: family, root: app.transcriptFolder, projects: [app.transcriptFolder].compactMap { $0 })
        return ReaderPage(session: session, settings: style, rows: rows, offset: offset,
            highlight: key(match), jump: match == nil ? nil : jump?.id, fraction: jump?.y ?? 0.5, bottom: bottom)
    }

    var body: some View {
        let entries = app.activeChat?.entries ?? []
        let start = history.start(entries, in: chat, text: \.text)
        let offset = min(start, matchIndex(entries) ?? start)
        let route = chat.map(ReplyDestination.home)
        let unread = visible && loaded == session ? route.flatMap(inbox.latest) : nil
        return ReaderSurface(page: page(entries, offset: offset), active: front) { event in
            switch event.action {
            case "failed": failed = true
            case "ready":
                loaded = event.value
                if history.session != chat || history.first == nil { history.show(offset, in: chat) }
            case "edge": edge = event.value == "1"
            case "earlier": history.show(offset - TranscriptWindow.batch, in: chat)
            default: handle(event, entries: entries)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay {
            if loaded != session { TranscriptLoading(english: app.english).allowsHitTesting(false).id(session) }
        }
        .onChange(of: jump?.id) { _, _ in
            if let index = matchIndex(entries), index < start { history.show(index, in: chat) }
        }
        .onChange(of: chat) { _, _ in
            edge = false
            destination = nil
            attachment = nil
            preview = nil
            team = nil
            inspectingAgent = nil
            updateAgentNotes()
        }
        .onChange(of: front, initial: true) { _, _ in updateAgentNotes() }
        .onReceive(hub.live.objectWillChange.throttle(for: .milliseconds(160), scheduler: RunLoop.main, latest: true)) { _ in
            updateAgentNotes()
        }
        .task(id: unread) {
            guard let unread, let route else { return }
            do { try await Task.sleep(for: .milliseconds(180)) } catch { return }
            guard visible, app.chatID.map(ReplyDestination.home) == route,
                  NSApp.isActive, NSApp.keyWindow?.isMiniaturized == false else { return }
            inbox.seen(route, through: unread)
        }
        .onReceive(NotificationCenter.default.publisher(for: .revealJarvisReply)) { note in
            if let route, note.object as? ReplyDestination == route { bottom += 1 }
        }
        .sentAttachmentPreview($attachment, english: app.english)
        .deskSheet(item: $preview) { value in
            WorkPreviewSheet(html: value.source, english: app.english, diagram: value.diagram)
        }
        .deskSheet(item: $inspectingAgent) { run in
            AgentRunDetailPanel(run: run, hub: hub, en: app.english)
        }
        .deskSheet(item: $team) { value in
            let running = value.turn != nil && live?.activity.id == value.turn && !voice
            let journal = running ? app.liveTeam : value.turn.flatMap { turn in
                entries.last(where: { $0.activity?.id == turn })?.team
            }
            WorkRunPanel(journal: journal ?? value.journal, initial: value.id, en: app.english,
                         driver: running ? app.guideDriver : nil)
        }
        .deskAlert(app.t("在浏览器打开链接？", "Open an external link?"),
                   isPresented: Binding(get: { destination != nil }, set: { if !$0 { destination = nil } }),
                   presenting: destination) { url in
            DeskAlertButton(app.t("取消", "Cancel"), role: .cancel) {}
            DeskAlertButton(app.t("复制链接", "Copy link")) { copy(url.absoluteString) }
            DeskAlertButton(app.t("打开", "Open")) {
                if WorkMarkdown.permitted(url) { NSWorkspace.shared.open(url) }
            }
        } message: { url in Text(verbatim: url.absoluteString) }
    }

    private func matchIndex(_ entries: [Entry]) -> Int? {
        guard case .message(let id) = match, let index = entries.firstIndex(where: { $0.id == id }) else { return nil }
        return max(0,index - 2)
    }

    private func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        app.flash(app.t("已复制", "Copied"), kind: .success)
    }

    private func handle(_ event: ReaderEvent, entries: [Entry]) {
        guard front else { return }
        let value = event.value
        let entry = UUID(uuidString: event.id).flatMap { id in entries.first { $0.id == id } }
        if event.action == "agent" || event.action == "stopAgent" {
            guard let chat, let id = UUID(uuidString: value),
                  let run = hub.launches.first(where: { $0.id == id }), run.matches(app.home, chat: chat)
            else { return }
            if event.id == "agents" {
                guard app.activeDisplayAgentRuns(for: chat).contains(where: { $0.id == id }) else { return }
            } else {
                guard let entry, !entry.user, entry.agentReceipts?.contains(id) == true else { return }
            }
            if event.action == "agent" { inspectingAgent = run }
            else if run.status == .running { hub.cancel(id: id) }
            return
        }
        let streaming = event.id == "live" && (voice || waiting)
        guard entry != nil || streaming else { return }
        switch event.action {
        case "copy": copy(value)
        case "message": if let entry { copy(entry.text) }
        case "task": if let entry { app.tasks(entry.text, origin: entry) }
        case "memory":
            guard let entry else { return }
            if memory.add(title: String(entry.text.prefix(46)), body: entry.text) {
                app.flash(app.t("已存入知识记忆", "Saved to Knowledge"), kind: .success, destination: .page(.topic(.knowledge)))
            } else { app.flash(app.t("无法保存", "Could not save"), kind: .warning) }
        case "edit":
            guard let entry, entry.failure != nil else { return }
            app.editAgain(entry.text)
        case "account": app.chatInput.panel = .usage
        case "quote":
            app.quoteCode(value, language: event.language)
        case "attachment":
            guard let entry, entry.user, let index = Int(value), entry.attachments?.indices.contains(index) == true else { return }
            attachment = SentAttachmentPreview(entry, index: index, app: app)
        case "preview", "diagram":
            guard !streaming, value.utf8.count <= WorkMarkdown.maximumBytes else { return }
            preview = Preview(source: value, diagram: event.action == "diagram")
        case "team":
            if let journal = streaming ? app.liveTeam : entry?.team {
                team = Team(id: value, journal: journal, turn: streaming ? live?.activity.id : nil)
            }
        case "link":
            if let url = URL(string: value), WorkMarkdown.permitted(url) { destination = url }
        case "file", "image", "generated", "save", "reveal", "path":
            guard let root = app.transcriptFolder else { return }
            let scope = streaming ? entries.last?.scope : entry?.scope
            let projects = scope == HomeAccess.full.rawValue ? [root] : []
            if event.action == "generated" {
                let activity = streaming ? live?.activity : entry?.activity
                if let path = activity?.steps.first(where: { $0.id == value })?.generatedImage,
                   let (file, folder) = GeneratedImageRow.reference(path, root: root, projects: projects) {
                    ChatPreviewWindows.shared.show(file, in: folder, en: app.english)
                }
            } else if let file = TranscriptFile.parse(value) {
                fileAction(event.action, file: file, root: file.base(root, projects: projects))
            }
        default: break
        }
    }

    private func fileAction(_ action: String, file: TranscriptFile, root: URL) {
        if action == "file" || action == "image" {
            ChatPreviewWindows.shared.show(file, in: root, en: app.english)
            return
        }
        guard let url = file.resolve(in: root) else {
            app.flash(app.t("无法访问文件", "File unavailable"), kind: .warning)
            return
        }
        switch action {
        case "reveal": NSWorkspace.shared.activateFileViewerSelecting([url])
        case "path": copy(url.path)
        case "save":
            guard file.regular(in: root) != nil else { return }
            let panel = NSSavePanel()
            panel.nameFieldStringValue = url.lastPathComponent
            panel.canCreateDirectories = true
            ChatPreviewWindows.shared.choose(panel) { destination in
                Task { @MainActor in
                    do { try await Task.detached { try file.export(in: root, to: destination) }.value }
                    catch { app.flash(app.t("无法保存", "Could not save"), kind: .warning) }
                }
            }
        default: break
        }
    }
}
