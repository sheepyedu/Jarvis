import ApplicationServices
import EventKit
import SwiftUI

enum FirstPanel: String, Identifiable {
    case permissions, sources, confirm
    var id: String { rawValue }
}

struct FirstDreamButton: View {
    @EnvironmentObject var app: JarvisStore
    var compact: Bool
    var body: some View {
        Button {
            app.returnToFirstDream()
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "moon.stars.fill")
                Text(app.t("首次 Dream", "First Dream")).font(.callout.weight(.semibold))
                if !compact {
                    Spacer()
                    Image(systemName: "chevron.right").font(.caption)
                }
            }.foregroundStyle(app.accent).padding(.horizontal, 12).padding(.vertical, 9)
                .printSurface(Aizuri.well, radius: 7)
        }.buttonStyle(.plain).accessibilityIdentifier("dream.first.open")
    }
}

@MainActor
enum FirstDreamReadiness {
    static func needsSync(_ source: ConnectorInfo) -> Bool {
        if source.id==RecordingSync.id {return !source.connected}
        return source.issue || source.lastSync == nil
    }

    static func canContinue(_ sources: [ConnectorInfo], hub: ConnectorHub, checked: Bool, signedIn: Bool) -> Bool {
        checked && signedIn && hub.lastRefresh != nil && !hub.refreshing && hub.busyID == nil
            && !sources.isEmpty && !sources.contains { needsSync($0) }
    }

    static func refresh(
        permissions: SystemPermissionStatus, hub: ConnectorHub, loadAccount: @MainActor () async -> Void
    ) async {
        // Refresh local receipts only. Rechecking permissions never initiates
        // a sync or grants a previously unselected source access to Dream.
        await permissions.refresh()
        guard !Task.isCancelled else { return }
        await loadAccount()
        guard !Task.isCancelled else { return }
        await hub.refreshAndWait()
    }
}

struct FirstDreamPanel: View {
    @EnvironmentObject var app: JarvisStore
    @EnvironmentObject var library: MemoryStore
    @ObservedObject var hub = ConnectorHub.shared
    @ObservedObject private var permissions = SystemPermissionStatus.shared
    @Environment(\.scenePhase) var phase
    let stage: FirstPanel
    var applicationURL = Bundle.main.bundleURL
    @State private var refreshID = UUID()
    @State private var checkedID: UUID?
    private var checking: Bool { checkedID != refreshID }
    private func t(_ a: String, _ b: String) -> String { app.t(a, b) }
    private var selected: [ConnectorInfo] { hub.items.filter { $0.dreamEnabled && $0.local == nil } }
    private var missing: [ConnectorInfo] { selected.filter { FirstDreamReadiness.needsSync($0) } }
    private var ready: Bool {
        FirstDreamReadiness.canContinue(selected, hub: hub, checked: !checking && !permissions.checking,
                                        signedIn: app.account?.signedIn == true)
            && app.homeAccess == .full && app.pending == nil
            && !app.storageProblem && !library.error && !DreamRuntime.shared.paused
    }
    private func refresh() async {
        guard stage != .permissions else { return }
        let request = refreshID
        await FirstDreamReadiness.refresh(permissions: permissions, hub: hub) {
            #if !JARVIS_MEMORY_TEST && !JARVIS_PREVIEW && !JARVIS_ASSISTANT_FIXTURE
            await app.loadAccount()
            #endif
        }
        if !Task.isCancelled && request == refreshID { checkedID = request }
    }
    private func connections() {
        app.firstPanel = nil
        app.navigate(.page(.connectors))
    }
    @ViewBuilder private var sources: some View {
        Text(t("核对资料范围", "Review your sources")).font(.title2.bold())
        Text(
            t(
                "已选 \(selected.count) 个来源，\(selected.count-missing.count) 个已就绪。还会核对 Jarvis 自身活动和已有记忆。请在连接器中调整「用于 Jarvis」。",
                "\(selected.count-missing.count) of \(selected.count) sources ready. Includes Jarvis activity and existing memories. Adjust Use in Jarvis in Connectors."
            )
        ).foregroundStyle(Aizuri.secondary)
        ScrollView {
            LazyVStack(spacing: 0) {
                ForEach(selected) { source in
                    HStack {
                        ConnectorLogo(id: source.id, size: 24)
                        Text(source.title(app.english))
                        Spacer()
                        if FirstDreamReadiness.needsSync(source) {
                            Label(t("先完成同步", "Sync first"), systemImage: "exclamationmark.triangle")
                                .foregroundStyle(Aizuri.warning)
                                .help(hub.failureHint(for: source, english: app.english)
                                    ?? t("在连接器中点「立即同步」。", "Use Sync now in Connectors."))
                        } else if source.id==RecordingSync.id {
                            Label(t("已连接 · 转写可与整理同时进行","Connected · transcription runs alongside Dreaming"),systemImage:"waveform").foregroundStyle(Aizuri.secondary)
                        } else if let d = source.lastSync {
                            Text(d, style: .date).foregroundStyle(Aizuri.secondary)
                            Text(d, style: .time).foregroundStyle(Aizuri.secondary)
                            Image(systemName: "checkmark.circle.fill").foregroundStyle(Aizuri.jade)
                        }
                    }.padding(10)
                    Divider()
                }
            }
        }.frame(height: min(265, CGFloat(selected.count) * 46))
        if selected.isEmpty { Text(t("先接入并同步希望整理的来源。", "Connect and sync the sources you want to include.")) }
        if !missing.isEmpty && !checking && !hub.refreshing {
            Text(t("授权后，请在标为橙色的连接器中点「立即同步」，再回来刷新检查。",
                   "After granting access, use Sync now for each source marked in orange, then return and recheck."))
                .font(.callout).foregroundStyle(Aizuri.secondary).fixedSize(horizontal: false, vertical: true)
        }
        if checking || hub.refreshing {
            ProgressView().controlSize(.small)
        } else if app.account?.signedIn != true {
            Button(t("检查 Codex 登录或模型配置", "Check Codex sign-in or model setup")) {
                app.firstPanel = nil
                app.showSettings = true
            }
        } else if app.homeAccess != .full {
            Button(t("回首页设置完全访问", "Set full access on Home")) {
                app.firstPanel = nil
                app.section = .jarvis
                app.mode = .chat
            }
        } else if DreamRuntime.shared.paused {
            Button(t("解除整理暂停", "Resume Dreaming")) {
                DreamRuntime.shared.setPaused(false, app: app)
                app.firstPanel = nil
            }
        } else if app.pending != nil {
            Text(t("请等待当前回答结束。", "Wait for the current reply."))
        }
        HStack {
            Button(t("权限", "Permissions")) { app.firstPanel = .permissions }
            Button(t("继续连接", "Connect more")) { connections() }
            Spacer()
            Button(t("确认资料范围", "Confirm sources")) {
                guard ready else { return }
                _ = app.confirmFirstScope(DreamingEngine.shared.loadSources())
            }.disabled(!ready).buttonStyle(.borderedProminent)
        }
    }
    @ViewBuilder private var confirmation: some View {
        Text(t("开始首次 Dream？", "Start your first Dream?")).font(.title2.bold())
        Text(
            t(
                "Jarvis 会为已授权的全部可用历史建立时间线，标出近 30 天。模型分批写入记忆，暂停后仍保留已写内容。第二轮查重、合并并补正。资料片段会提交给当前配置的模型服务，可能消耗账户用量。",
                "Jarvis indexes all available authorized history and highlights the last 30 days. The model saves batches even if you pause, then reviews, merges and refines memories. Excerpts go to your configured model provider and may count toward your usage."
            )
        ).fixedSize(horizontal: false, vertical: true)
        Label(
            t(
                FirstDreamHelp.estimate(false),
                FirstDreamHelp.estimate(true)), systemImage: "clock"
        ).foregroundStyle(Aizuri.secondary).fixedSize(horizontal:false,vertical:true)
        Label(t("Jarvis 会停留在首页。仍可使用其他应用。", "Jarvis stays on Home. You can use other apps."), systemImage: "macwindow")
        Text(
            (ConnectorAI.enabled ? "API" : "Codex") + "  ·  "
                + selected.map { $0.title(app.english) }.joined(separator: " · ")
        ).font(.callout).foregroundStyle(Aizuri.secondary)
        if checking || hub.refreshing {
            ProgressView().controlSize(.small)
        } else if !ready {
            Text(t("登录、权限或来源状态有变化。请返回核对后再开始。",
                   "Your account, access or source status changed. Review your sources before starting."))
                .foregroundStyle(Aizuri.warning).fixedSize(horizontal: false, vertical: true)
        }
        HStack {
            Button(t("返回核对", "Review sources")) { app.firstPanel = .sources }
            Spacer()
            Button(t("开始首次 Dream", "Start First Dream")) {
                guard ready, app.chooseFirstDream(DreamSetup.defaultDays) else { return }
                DreamRuntime.shared.tick(app: app, memories: library, manual: true)
            }.disabled(!ready).buttonStyle(.borderedProminent)
        }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Prism().frame(width: 29, height: 29)
                Text(
                    stage == .permissions
                        ? "Jarvis"
                        : (stage == .sources
                            ? t("首次 Dream · 1 / 2", "First Dream · 1 / 2")
                            : t("首次 Dream · 2 / 2", "First Dream · 2 / 2"))
                ).font(.headline)
                Spacer()
                if stage != .permissions {
                    Button(t("刷新检查", "Recheck"), systemImage: "arrow.clockwise") { refreshID = UUID() }
                        .buttonStyle(.borderless)
                        .disabled(checking || hub.refreshing || hub.busyID != nil)
                        .accessibilityIdentifier("dream.first.recheck")
                }
                Button(t("稍后", "Later")) {
                    _ = app.chooseFirstDream(nil)
                    app.firstPanel = nil
                }.buttonStyle(.borderless).keyboardShortcut(.cancelAction)
            }
            switch stage {
            case .permissions:
                PermissionChecklist(applicationURL: applicationURL)
                HStack {
                    Spacer()
                    Button(t("前往连接器", "Go to Connectors")) { connections() }.buttonStyle(.borderedProminent)
                }
            case .sources: sources
            case .confirm: confirmation
            }
        }.frame(width: 510, alignment: .leading).padding(26).sheetTint(app.accent)
            .task(id: refreshID) { await refresh() }
            .onChange(of: stage) { _, _ in refreshID = UUID() }
            .onChange(of: permissions.complete, initial: true) { _, complete in
                if complete && stage == .permissions && app.initialPermissionOffer && app.firstPanel == .permissions {
                    connections()
                }
            }
            .onDisappear { if stage == .permissions { app.initialPermissionOffer = false } }
            .onChange(of: phase) { _, value in if stage != .permissions && value == .active { refreshID = UUID() } }
    }
}

struct FirstDreamStatus: View {
    @EnvironmentObject var app: JarvisStore
    @ObservedObject var runtime = DreamRuntime.shared
    @State private var info: DreamingEngine.FirstProgress?
    var body: some View {
        FirstDreamCaption(info: info, english: app.english, paused: runtime.paused) {
            runtime.setPaused(!runtime.paused, app: app)
            if runtime.paused {
                app.firstRunning = false
                app.mode = .dream
            }
        }
        .task {
            while !Task.isCancelled {
                info = try? runtime.engine.firstProgress(app.home)
                if runtime.history.cursor != nil || (runtime.running == nil && runtime.engine.job == nil) {
                    app.firstRunning = false
                    if runtime.history.cursor == nil { app.mode = .dream }
                    break
                }
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }
}

struct FirstDreamHelp:View {
    let english:Bool
    static func estimate(_ en:Bool)->String {
        en ? "Jarvis will notify you when First Dreaming finishes. For 150,000 records, the estimate is about 20 minutes and 1% of the weekly GPT Pro 100 allowance. Actual time and usage vary." :
            "首次 Dreaming 完成后，Jarvis 会通知你。预计用时 20 分钟左右，消耗约 1% 的 GPT Pro 100 周额度（以 15 万条数据计算）。实际耗时和用量会有差异。"
    }
    var body:some View {
        VStack(alignment:.leading,spacing:12) {
            Label(english ? "About First Dreaming":"首次 Dreaming 是什么？",systemImage:"moon.stars.fill").font(.headline)
            Text(english ? "Jarvis indexes your authorized history, highlights the last 30 days, and follows people, projects and events to save memories in batches. It then checks evidence, reviews duplicates and fills gaps.":"Jarvis 会为已授权的历史建立时间线，标出近 30 天，沿人物、项目和事件分批写入记忆。第二轮会回查原文、合并重复项并补正遗漏。")
            Text(english ? "Indexed records are searchable. Retrieved records count unique source excerpts across both rounds and retries. Saved batches survive a pause. Final counts reflect merges.":"已索引是可搜索的记录总量。累计查阅按记录去重，涵盖两轮和重试。已写入的记忆在暂停后仍保留，合并后数量可能减少。")
                .foregroundStyle(Aizuri.secondary)
            Divider()
            Label(Self.estimate(english),systemImage:"bell").font(.callout)
        }.fixedSize(horizontal:false,vertical:true).padding(18).frame(width:350)
    }
}

struct FirstDreamCaption: View {
    @State private var showDetails=false
    var info: DreamingEngine.FirstProgress?
    let english: Bool
    let paused: Bool
    var toggle: () -> Void
    var body: some View {
        HStack(spacing: 12) {
            if paused {
                Image(systemName:"pause.circle.fill").foregroundStyle(Aizuri.slate)
            } else if let info, info.total > 0, info.discovery == nil {
                Circle().stroke(Aizuri.outline.opacity(0.55), lineWidth: 2)
                    .overlay(
                        Circle().trim(from: 0, to: CGFloat(min(info.processed, info.total)) / CGFloat(info.total))
                            .stroke(Aizuri.accent, style: StrokeStyle(lineWidth: 2, lineCap: .round)).rotationEffect(
                                .degrees(-90))
                    )
                    .frame(width: 14, height: 14)
                    .accessibilityLabel(english ? "Records reviewed" : "已核对资料")
                    .accessibilityValue("\(info.processed) / \(info.total)")
            } else {
                ProgressView().controlSize(.small)
            }
            if let progress = info?.discovery {
                VStack(alignment: .leading, spacing: 4) {
                    Text(paused ? (english ? "Paused" : "已暂停") : progress.detail(english))
                        .font(.callout.weight(.semibold))
                    if progress.indexed > 0 {
                        Text(progress.counts(english)).font(.caption).foregroundStyle(Aizuri.secondary).monospacedDigit()
                    }
                }.fixedSize(horizontal: false, vertical: true)
            } else {
                Text(paused ? (english ? "Paused" : "已暂停") : (english ? "Initializing Jarvis" : "Jarvis 正在初始化"))
                    .font(.callout.weight(.medium))
                if let info, info.total > 0 {
                    Text(
                        info.processed >= info.total
                            ? (info.detail(english) ?? (english ? "Saving memories" : "正在保存记忆"))
                            : "\(info.processed) / \(info.total)"
                    ).monospacedDigit().foregroundStyle(Aizuri.secondary)
                }
            }
            Divider().frame(height: 14)
            Button {showDetails.toggle()} label:{
                Image(systemName:"info.circle").font(.system(size:15)).frame(width:22,height:24).contentShape(Rectangle())
            }.buttonStyle(.plain).foregroundStyle(Aizuri.secondary)
                .accessibilityLabel(english ? "About First Dreaming":"首次 Dreaming 详情")
                .help(english ? "About First Dreaming":"首次 Dreaming 详情")
                .popover(isPresented:$showDetails,arrowEdge:.top){FirstDreamHelp(english:english)}
            Button(paused ? (english ? "Resume" : "继续") : (english ? "Pause" : "暂停"), action: toggle)
                .buttonStyle(.plain).foregroundStyle(Aizuri.slate).fixedSize()
        }
        .padding(.horizontal, 20).padding(.vertical, 11)
        .foregroundStyle(Aizuri.ink).printSurface(Aizuri.field, edge: Aizuri.outline)
    }
}

// A point-in-time read check, never a claim about the system-wide TCC switch.
// Open the protected directory without enumerating it or reading any messages.
enum DiskProbe: Equatable {
    case readable, denied, unknown
    static func check() -> Self {
        guard Bundle.main.bundleURL.pathExtension == "app" else { return .unknown }
        return check(home: FileManager.default.homeDirectoryForCurrentUser)
    }
    static func check(home: URL) -> Self {
        // Mail may never have been configured. Check only whether the OS permits
        // opening an existing protected location. Never read bytes or list a folder.
        let locations = [("Library/Mail", true),
                         ("Library/Application Support/Knowledge/knowledgeC.db", false),
                         ("Library/Messages/chat.db", false)]
        for (name, directory) in locations {
            let path = home.appendingPathComponent(name).path
            let flags = O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK | (directory ? O_DIRECTORY : 0)
            let fd = Darwin.open(path, flags)
            if fd >= 0 {
                var metadata = stat()
                let verified = fstat(fd, &metadata) == 0 &&
                    (metadata.st_mode & S_IFMT) == (directory ? S_IFDIR : S_IFREG)
                Darwin.close(fd)
                return verified ? .readable : .unknown
            }
            switch errno {
            case EPERM, EACCES: return .denied
            case ENOENT: continue
            default: return .unknown
            }
        }
        return .unknown
    }
    func label(_ english: Bool) -> String {
        switch self {
        case .readable: return english ? "Protected location readable" : "受保护位置可读"
        case .denied: return english ? "Protected location inaccessible" : "受保护位置不可读"
        case .unknown: return english ? "Verify in Settings" : "请在系统设置中核对"
        }
    }
}

struct FirstDreamRepairCard:View {
    @EnvironmentObject private var app:JarvisStore
    @EnvironmentObject private var library:MemoryStore
    @ObservedObject var runtime:DreamRuntime
    @State private var confirm=false
    @State private var scope=Set<String>()
    @State private var info:DreamingEngine.FirstProgress?
    private var original:DreamEntry? {
        guard let entry=runtime.history.entries.last(where:{$0.stage == .initial}),
              let coverage=entry.discovery, runtime.history.cursor != nil,
              FirstDreamStaging.sparse(indexed:coverage.indexed,sources:entry.sources.count,
                                        changes:entry.inserted.count+entry.updated.count+entry.addedTodos) else{return nil}
        return entry
    }
    var body:some View {
        if let entry=original,let coverage=entry.discovery {
            HStack(spacing:14) {
                Image(systemName:"text.badge.plus").font(.title2).foregroundStyle(Aizuri.warning)
                VStack(alignment:.leading,spacing:5) {
                    if runtime.supplementing {
                        Text(info?.detail(app.english) ?? app.t("正在补充整理","Supplementing memories")).fontWeight(.semibold)
                        if let detail=info?.discovery {Text(detail.counts(app.english)).monospacedDigit().foregroundStyle(Aizuri.secondary)}
                    } else {
                        Text(app.t("首次整理结果较少","First Dreaming produced few memories")).fontWeight(.semibold)
                        Text(app.t("已索引 \(coverage.indexed) 条记录，新增 \(entry.inserted.count) 条记忆。可从原时间范围补查遗漏，保留已有记忆和后续进度。",
                                   "\(coverage.indexed) indexed, \(entry.inserted.count) memories created. Check for gaps without resetting your library or later progress."))
                            .foregroundStyle(Aizuri.secondary).fixedSize(horizontal:false,vertical:true)
                    }
                }
                Spacer()
                if runtime.supplementing {
                    Button(app.t("暂停","Pause")) { runtime.setPaused(true,app:app) }
                } else {
                    Button(app.t("补充整理","Check for gaps")){
                        scope=runtime.engine.loadSources().intersection(Set(app.firstDream?.confirmedIDs ?? []))
                        confirm=true
                    }.disabled(runtime.running != nil || runtime.paused)
                }
            }.padding(15).printSurface(Aizuri.field, radius: 8, edge: Aizuri.warning.opacity(0.60))
            .task(id:runtime.supplementing) {
                while runtime.supplementing && !Task.isCancelled {
                    info=try? runtime.engine.firstProgress(app.home,supplement:true)
                    try? await Task.sleep(for:.seconds(1))
                }
            }
            .alert(app.t("开始补充整理？","Check for missing memories?"),isPresented:$confirm) {
                Button(app.t("取消","Cancel"),role:.cancel){}
                Button(app.t("开始补查","Start")) {runtime.supplement(entry,scope:scope,app:app,library:library)}
            } message:{
                Text(app.t("使用首次整理范围中仍启用的来源和现有记忆，可能向当前模型发送私密资料片段并消耗额度。不可用的来源将跳过。","This uses still-enabled original sources and current memories. Private excerpts may be sent to the selected model and count toward usage. Unavailable sources will be skipped.")+"\n"+scope.sorted().joined(separator:" · "))
            }
        }
    }
}
