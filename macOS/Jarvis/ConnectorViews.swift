import AppKit
import EventKit
import SwiftUI
import UniformTypeIdentifiers

extension ConnectorInfo {
    fileprivate func stamp(_ en: Bool, detailed: Bool = false) -> String {
        if feishuImportOnly { return "—" }
        guard let date = lastSync else { return en ? "No successful sync" : "暂无成功记录" }
        let f = DateFormatter()
        f.locale = Locale(identifier: en ? "en_US" : "zh_CN")
        if detailed {
            f.dateFormat = en ? "MMM d, yyyy   HH:mm:ss" : "yyyy 年 M 月 d 日   HH:mm:ss"
        } else if Calendar.current.isDateInToday(date) {
            f.dateFormat = en ? "'Today' HH:mm" : "今天 HH:mm"
        } else if !Calendar.current.isDate(date, equalTo: Date(), toGranularity: .year) {
            f.dateFormat = "yyyy-MM-dd HH:mm"
        } else {
            f.dateFormat = en ? "MMM d, HH:mm" : "M 月 d 日 HH:mm"
        }
        return f.string(from: date)
    }
    fileprivate func cadence(_ en: Bool) -> String {
        if feishuImportOnly { return en ? "Connected" : "已连接" }
        if paused { return en ? "Paused" : "已暂停" }
        if !selected { return en ? "Disabled" : "已停用" }
        if issue { return RecordingSync.isRecordingSource(id) ? (en ? "Sync issue":"同步异常") : (en ? "Check access" : "需检查") }
        if recordingRunning { return en ? "Transcribing" : "转写中" }
        if recordingInterrupted { return en ? "Ready to resume" : "等待续转" }
        if skippedRecordings>0 {return en ? "Connected · \(skippedRecordings) skipped":"已连接 · 跳过 \(skippedRecordings) 份"}
        if !connected {return en ? "Not connected" : "未连接"}
        if intervalMinutes > 0 && needsSyncLocation { return en ? "Choose a location" : "待确认位置" }
        return intervalTitle(en)
    }
    fileprivate var color: Color {
        if paused || !selected { return .secondary }
        if issue { return .orange }
        if recordingRunning || recordingInterrupted { return .blue }
        return timed ? .green : .blue
    }
}

struct ConnectorLogo: View {
    let id: String
    init(id: String, size: CGFloat = 42) {
        self.id = ConnectorAccount.provider(id)
        self.size = size
    }
    var size: CGFloat = 42
    private static let icons: [String: NSImage] = {
        let appPaths = [
            "feishu": "Lark", "notion": "Notion", "github": "GitHub Desktop",
            "whatsapp": "WhatsApp", "zoom": "zoom.us", "tencent-meeting": "TencentMeeting",
            "claude": "Claude", "antigravity": "Antigravity", "orca": "Orca", "wechat": "WeChat",
            "browser": "Safari", "just-press-record": "Just Press Record",
        ]
        var paths = appPaths.mapValues { "/Applications/\($0).app" }
        paths["apple-reminders"]="/System/Applications/Reminders.app"
        paths["apple-notes"]="/System/Applications/Notes.app"
        paths["apple-weather"]="/System/Applications/Weather.app"
        paths["wechat-export"]="/Applications/WeChat.app"
        paths["wecom"]="/Applications/WeCom.app"
        paths["slack"]="/Applications/Slack.app"
        paths["ms-teams"]="/Applications/Microsoft Teams.app"
        paths["calendar"] = "/System/Applications/Calendar.app"
        paths["messages"] = "/System/Applications/Messages.app"
        paths["imap"] = "/System/Applications/Mail.app"
        paths["usage"] = "/System/Applications/Utilities/Activity Monitor.app"
        return paths.compactMapValues {
            FileManager.default.fileExists(atPath: $0) ? NSWorkspace.shared.icon(forFile: $0) : nil
        }
    }()

    @ViewBuilder private var mark: some View {
        if id == "gmail" {
            ZStack {
                RoundedRectangle(cornerRadius: size * 0.23).fill(.white)
                Canvas { ctx, sz in
                    for (color, a, b, c, d) in [
                        (Color.blue, 0.18, 0.78, 0.18, 0.32), (.green, 0.82, 0.78, 0.82, 0.32),
                        (.red, 0.18, 0.32, 0.5, 0.56), (.red, 0.5, 0.56, 0.82, 0.32),
                        (.orange, 0.82, 0.32, 0.82, 0.45),
                    ] {
                        var line = Path()
                        line.move(to: CGPoint(x: sz.width * a, y: sz.height * b))
                        line.addLine(to: CGPoint(x: sz.width * c, y: sz.height * d))
                        ctx.stroke(
                            line, with: .color(color),
                            style: StrokeStyle(lineWidth: sz.width * 0.135, lineCap: .round))
                    }
                }
            }
        } else if id == "jarvis-pulse" {
            WorkAppIcon()
        } else if id == "x" {
            RoundedRectangle(cornerRadius: size * 0.23).fill(Color.black)
                .overlay(Text("𝕏").deskFont(.system(size: size * 0.67, weight: .medium)).foregroundStyle(.white))
        } else {
            let symbol =
                [
                    "jarvis": "slider.horizontal.3", "imap": "at", "eml": "envelope.open.fill",
                    "calendar": "calendar", "just-press-record": "waveform",
                    "wechat": "bubble.left.and.bubble.right.fill", "browser": "safari", "zoom": "video.fill",
                    "messages": "message.fill",
                    "google-workspace":"square.grid.2x2.fill","ms-teams":"person.2.fill",
                    "linear":"chart.bar.fill","slack":"number","wechat-export":"bubble.left.and.bubble.right.fill",
                    "apple-notes":"note.text","apple-reminders":"list.bullet","apple-weather":"cloud.sun.fill",
                    "wecom":"bubble.left.and.bubble.right.fill",
                ][id] ?? "square.stack.3d.up.fill"
            let fallback:Color = switch id {
            case "wechat","wechat-export": .green
            case "linear": Color(red:0.18,green:0.20,blue:0.39)
            case "slack": Color(red:0.43,green:0.14,blue:0.43)
            case "wecom": Color(red:0.12,green:0.49,blue:0.99)
            case "ms-teams","eml": .indigo
            case "apple-notes": .orange
            default: id.hasPrefix("local-") ? .indigo : .blue
            }
            RoundedRectangle(cornerRadius: size * 0.23).fill(fallback.gradient)
            .overlay(Image(deskIcon: symbol).font(.system(size: size * 0.43)).foregroundStyle(.white))
        }
    }
    var body: some View {
        Group {
            if id == "codex" {
                WorkBadge(agent: .codex, size: size)
            } else if id == "codex-remote" {
                ZStack(alignment: .bottomTrailing) {
                    WorkBadge(agent: .codex, size: size)
                    Image(deskIcon: "server.rack")
                        .font(.system(size: size * 0.28, weight: .bold))
                        .foregroundStyle(.white)
                        .padding(size * 0.08)
                        .background(Color.blue, in: Circle())
                }
            } else if let icon = Self.icons[id] {
                Image(nsImage: icon).resizable().interpolation(.high).scaledToFit().scaleEffect(1.2)
            } else {
                mark.shadow(color: .black.opacity(0.09), radius: 2, y: 1)
            }
        }.frame(width: size, height: size).accessibilityHidden(true)
    }
}

enum ConnectorGroup: CaseIterable, Hashable {
    case active, connected, available, imports

    func title(_ english: Bool) -> String {
        switch self {
        case .active: english ? "In use" : "正在使用"
        case .connected: english ? "Connected" : "已连接"
        case .available: english ? "Available" : "可使用"
        case .imports: english ? "Import" : "导入连接器"
        }
    }
}

extension ConnectorInfo {
    // Mirrors the sidebar badge and the data readers, including paused sources.
    var group: ConnectorGroup {
        enabled ? .active : connected ? .connected : .available
    }

    // Connected includes in-use sources. Search still groups each result once.
    func appears(in tab: ConnectorGroup) -> Bool {
        tab == .connected ? connected : group == tab
    }

    func matches(_ query: String) -> Bool {
        return query.isEmpty
            || [id, zh, en, enScope, zhScope].joined(separator: " ").localizedCaseInsensitiveContains(query)
            || (id == "jarvis-pulse" && "Jarvis Pulse".localizedCaseInsensitiveContains(query))
    }

    @ViewBuilder fileprivate func listTitle(_ english: Bool) -> some View {
        if id == "jarvis-pulse" {
            // Narrow cards already identify Apple Watch in their subtitle.
            ViewThatFits(in: .horizontal) {
                Text(title(english)).fixedSize()
                Text("MemoraX Work")
            }.accessibilityLabel(title(english))
        } else {
            Text(title(english))
        }
    }
}

struct ConnectorsView: View {
    @EnvironmentObject private var app: JarvisStore
    @ObservedObject private var hub: ConnectorHub
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var selected: ConnectorInfo?
    @State private var pausedTour = false
    private var codexGroup: ConnectorGroup { hub.items.first { $0.id == "codex" }?.group ?? .available }
    @State private var query = ""
    @State private var group: ConnectorGroup = .active
    init(importing: Bool = false, hub: ConnectorHub? = nil) {
        _hub = ObservedObject(wrappedValue: hub ?? .shared)
        _group = State(initialValue: importing ? .imports : .active)
    }

    private var term: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func open(_ item: ConnectorInfo) {
        if hub.busyID == nil { hub.notice = nil }
        if app.tour.step == .codex && item.id == "codex" { app.tour.move(.connect) }
        selected = item
    }

    @State private var narrowToolbar = false
    private var toolbar: some View {
        let layout =
            narrowToolbar
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10)) : AnyLayout(HStackLayout(spacing: 12))
        return layout {
            DeskPageTabs(app.t("连接状态", "Connection state"), selection: $group, ConnectorGroup.allCases.map { option in
                let title = option.title(app.english)
                if option == .imports { return .init(option, title) }
                let count = hub.items.filter { $0.appears(in: option) }.count + (option == .active ? 1 : 0)
                return .init(option, "\(title)  \(count)")
            })
            .tourTarget(.available)
            .deskMeasure("连接器分页", .control)
            .layoutPriority(1)
            .onChange(of: group) { _, group in
                query = ""
                if group == .available && app.tour.step == .available { app.tour.move(.codex) }
                if group != codexGroup && app.tour.step == .codex { app.tour.move(.available) }
            }
            HStack(spacing: 10) {
                if !narrowToolbar { Spacer(minLength: 0) }
                MemorySearch(text: $query, hint: app.t("搜索所有连接器", "Search all"))
                    .frame(minWidth: 126, idealWidth: 190, maxWidth: narrowToolbar ? .infinity : 208)
                    .deskMeasure("连接器搜索框", .control)
                Button {
                    open(.syncSettings)
                } label: {
                    ViewThatFits(in: .horizontal) {
                        Label(app.t("同步与权限", "Sync & permissions"), deskIcon: "slider.horizontal.3").fixedSize()
                        Image(deskIcon: "slider.horizontal.3").frame(width: 16)
                    }
                }
                .buttonStyle(QuietPill(compact: true))
                .help(app.t("后台同步、完全磁盘访问和接入指南", "Background sync, Full Disk Access and setup guide"))
                .accessibilityLabel(app.t("同步与权限", "Sync & permissions"))
                .accessibilityIdentifier("connectors.settings")
                .deskMeasure("同步与权限", .control)
                Button {
                    hub.refresh()
                } label: {
                    Group {
                        if hub.refreshing {
                            ProgressView().controlSize(.small)
                        } else {
                            Image(deskIcon: "arrow.clockwise")
                        }
                    }
                    .deskMeasure("刷新图标", .glyph)
                }.deskBarControl().disabled(hub.refreshing)
                    .accessibilityLabel(app.t("刷新本机连接状态", "Refresh local status"))
                    .help(app.t("刷新本机连接状态，不触发同步", "Refresh local status without syncing"))
            }.deskActionGroup()
        }
    }

    private var emptyState: some View {
        let hasBindings = hub.items.contains(where: \.connected)
        let next: ConnectorGroup =
            hub.items.contains(where: \.enabled) ? .active : hasBindings ? .connected : .available
        let examples = hub.items.filter { $0.group == next }.prefix(3)
        return VStack(spacing: 10) {
            if !term.isEmpty {
                Image(deskIcon: "magnifyingglass").font(.system(size: 34)).foregroundStyle(.secondary)
                Text(app.t("未找到连接器", "No connectors found")).deskFont(.title3.weight(.semibold))
                Button(app.t("清空搜索", "Clear search")) { query = "" }.buttonStyle(QuietPill())
            } else {
                HStack(spacing: 10) {
                    ForEach(examples) { item in
                        let side = examples.count == 3 && item.id != examples.dropFirst().first?.id
                        ConnectorLogo(id: item.id, size: side ? 38 : 52)
                            .opacity(side ? 0.78 : 1)
                    }
                }.padding(.bottom, 12)
                Group {
                    if group == .available {
                        Text(app.t("所有来源均已连接", "All sources connected"))
                    } else if !hasBindings {
                        Text(app.t("尚未连接来源", "No connections yet"))
                    } else {
                        Text(app.t("尚未启用连接器", "No connectors in use"))
                    }
                }.deskFont(.system(size: 19, weight: .semibold))
                if group == .active && hasBindings {
                    Text(
                        app.t(
                            "选择已连接的来源。已暂停的来源需要先恢复同步。",
                            "Enable a connected source. Resume paused sources first.")
                    )
                    .foregroundStyle(.secondary)
                }
                Button {
                    group = next
                } label: {
                    HStack(spacing: 8) {
                        Text(next.title(app.english))
                        Image(deskIcon: "arrow.right").font(.caption.weight(.semibold))
                    }
                }.buttonStyle(QuietPill()).padding(.top, 10)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var results: some View {
        let showActivity=term.isEmpty ? group == .active:JarvisActivityConnector.matches(term)
        let hits = hub.items.filter { term.isEmpty ? $0.appears(in: group) : $0.matches(term) }
        return Group {
            if hub.lastRefresh == nil && !showActivity {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if hits.isEmpty && !showActivity {
                emptyState
            } else {
                ScrollViewReader { reader in
                DeskScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        if showActivity {JarvisActivityCard().deskMeasure("本机活动卡片", .region)}
                        ForEach(ConnectorGroup.allCases, id: \.self) { section in
                            let rows = hits.filter { (term.isEmpty ? group : $0.group) == section }
                            if !rows.isEmpty {
                                if section == .available {
                                    if !term.isEmpty {
                                        Text(section.title(app.english)).deskFont(.headline).foregroundStyle(.secondary)
                                    }
                                    LazyVGrid(
                                        columns: [GridItem(.adaptive(minimum: 222, maximum: 330), spacing: 14)],
                                        spacing: 14
                                    ) {
                                        ForEach(rows) { item in
                                            ConnectorTile(item:item) { open(item) }
                                                .deskMeasure("连接器卡片", .region)
                                                .tourTarget(.codex, when:item.id == "codex").id(item.id)
                                        }
                                    }.padding(.horizontal, 2).padding(.vertical, 5)
                                } else {
                                    ConnectorList(
                                        rows: rows,
                                        title: term.isEmpty
                                            ? app.t("连接器", "Connector") : section.title(app.english), open: open)
                                }
                            }
                        }
                    }
                }
                .deskPageScrollGutters()
                .id(group).transition(.opacity)
                .task(id:group) {
                    if group == codexGroup && app.tour.step == .codex {
                        await Task.yield()
                        if !Task.isCancelled { reader.scrollTo("codex",anchor:.center) }
                    }
                }
                .onReceive(app.tour.$step) { next in
                    if next == .codex && group == codexGroup {
                        reader.scrollTo("codex",anchor:.center)
                    }
                }
                }
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            toolbar.deskMeasure("连接器工具栏", .region)
            if group == .imports && term.isEmpty {
                ConnectorImport(open: open)
            } else {
                results
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .animation(reduceMotion ? nil : .smooth(duration: 0.24), value: group)
        .modifier(TourLayer(app, space:.connectors, ready: !pausedTour && selected == nil && term.isEmpty && group != .imports &&
            app.tour.needsConnectorTour(hub.items, refreshed:hub.lastRefresh != nil, scanning:hub.refreshing), navigate: { target in
            if target.panel, let item = hub.items.first(where: { $0.id == "codex" }) { selected = item }
        }))
        .onReceive(app.tour.$step) { next in
            if next == .codex { group = codexGroup; query = "" }
        }
        .onChange(of: hub.busyID) { previous, current in
            guard previous == "codex", current == nil, hub.noticeID == previous else { return }
            if let notice = hub.notice, selected == nil { app.flash(notice) }
            if codexGroup != .available && group == .available && term.isEmpty { group = .connected }
        }
        .onChange(of:term) { _,term in
            if !term.isEmpty && app.tour.step == .codex { app.tour.move(.available) }
        }
        .deskSheet(item: $selected, onDismiss: {
            if app.tour.step?.panel == true {
                // Closing early is a pause. Do not re-open the sheet underneath the user.
                pausedTour = true
                app.tour.leave(.connectors)
            }
        }) { row in
            if let source=ExtraSource.info(row.id) {
                ExtraSourcePanel(source:source).environmentObject(app)
            } else if row.local != nil {
                LocalConnectorPanel(original: row).environmentObject(app)
            } else {
                ConnectorPanel(id: row.id)
                    .modifier(TourLayer(app, space: row.id == "codex" ? .connectors:nil, inPanel:true, finishPanel:{selected=nil}))
                    .environmentObject(app)
            }
        }
        .onGeometryChange(for: Bool.self) { proxy in
            proxy.size.width < 880
        } action: {
            narrowToolbar = $0
        }
        .task {
            hub.refresh()
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(60)) } catch { return }
                hub.refresh()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            hub.refresh()
        }
    }
}

private struct ConnectorList: View {
    @EnvironmentObject private var app: JarvisStore
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let rows: [ConnectorInfo]
    let title: String
    let open: (ConnectorInfo) -> Void
    var body: some View {
        let face = RoundedRectangle(cornerRadius: 18, style: .continuous)
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                Text(title).frame(maxWidth: .infinity, alignment: .leading)
                Text(app.t("状态", "Status")).statusColumn()
                Text(app.t("最近同步", "Last sync")).timestampColumn()
                Text(app.t("用于 MemoraX Work", "Use in MemoraX Work"))
                    .lineLimit(1).minimumScaleFactor(0.9).usageColumn()
                Spacer().frame(width: 24)
            }
            .deskFont(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
            .padding(.horizontal, 18).frame(height: 37)
            .background(.primary.opacity(0.027))
            ForEach(rows) { row in
                Rectangle().fill(.primary.opacity(0.075)).frame(height: 0.5)
                    .padding(.leading, row.id == rows.first?.id ? 0 : 64)
                ConnectorLine(item: row) { open(row) }
                    .deskMeasure("连接器列表行", .region)
                    .tourTarget(.codex, when:row.id == "codex").id(row.id)
            }
        }
        .clipShape(face)
        .deskCard(18, lightFill: Color.white, lightBorder: Color.primary.opacity(0.085))
        .animation(reduceMotion ? nil : .smooth(duration: 0.22), value: rows.map(\.id))
    }
}

extension View {
    fileprivate func usageColumn() -> some View {
        frame(width: 134)
    }
    fileprivate func statusColumn() -> some View {
        containerRelativeFrame(.horizontal, alignment: .leading) { width, _ in max(123, width * 0.18) }
    }
    fileprivate func timestampColumn() -> some View {
        containerRelativeFrame(.horizontal, alignment: .leading) { width, _ in max(156, width * 0.22) }
    }
}

private struct ConnectorLine: View {
    @EnvironmentObject private var app: JarvisStore
    @ObservedObject private var hub = ConnectorHub.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovered = false
    let item: ConnectorInfo
    let open: () -> Void

    @ObservedObject private var recording = RecordingSync.shared
    @State private var choosingTiming=false
    private var statusIcon: String {
        if item.feishuImportOnly { return "checkmark.circle" }
        if item.paused { return "pause.circle" }
        if item.issue { return "exclamationmark.triangle" }
        if !item.selected { return "minus.circle" }
        if item.id == "x" { return "archivebox" }
        return item.timed ? "clock.arrow.circlepath" : "arrow.down.circle"
    }

    private var status: some View {
        HStack(spacing: 7) {
            if hub.busyID == item.id || (item.id == RecordingSync.id && recording.busy) {
                ProgressView().controlSize(.mini)
                Text(item.id == RecordingSync.id ? app.t("转写中", "Transcribing") : app.t("处理中…", "Working…"))
            } else {
                Image(deskIcon: statusIcon).frame(width: 15).accessibilityHidden(true)
                    .foregroundStyle(item.issue && !item.paused ? Color.orange : Color.secondary)
                Text(item.cadence(app.english))
            }
        }
        .deskFont(.system(size: 12.5)).foregroundStyle(.secondary).statusColumn()
    }

    private func select(_ enabled: Bool) {
        hub.setSelected(item.id, enabled)
        let name = item.title(app.english)
        if item.paused && enabled {
            app.flash(app.t("\(name) 将在恢复同步后启用", "\(name) will be in use after sync resumes"))
        } else {
            app.flash(
                enabled
                    ? app.t("已启用 \(name)", "\(name) is now in use")
                    : app.t("已停用 \(name)，可在「已连接」中恢复", "\(name) disabled. Re-enable it under Connected."))
        }
    }

    var body: some View {
        HStack(spacing: 0) {
            Button(action: open) {
                HStack(spacing: 0) {
                    HStack(spacing: 13) {
                        ConnectorLogo(id: item.id, size: 33)
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing:6) {
                                item.listTitle(app.english).deskFont(.system(size: 14, weight: .medium))
                                if item.thirdParty {ThirdPartyMark()}
                            }
                            Text(item.scope(app.english)).deskFont(.system(size: 12)).foregroundStyle(.secondary)
                        }.lineLimit(1)
                    }
                    .padding(.trailing, 10).frame(maxWidth: .infinity, alignment: .leading)

                }
                .padding(.leading, 18).frame(height: 62)
                .contentShape(Rectangle())
            }
            .deskButtonCursors(.plain)
            .accessibilityHint(app.t("查看详情和指南", "View details and guides"))
            Button {
                if item.connected && !item.feishuImportOnly {choosingTiming=true} else {open()}
            } label: {
                status.overlay(alignment:.trailing) {
                    if item.connected && !item.feishuImportOnly {
                        Image(deskIcon:"chevron.down").font(.system(size:9,weight:.medium))
                            .foregroundStyle(.tertiary).padding(.trailing,3)
                    }
                }.frame(height:60).contentShape(Rectangle())
            }.deskButtonCursors(.plain).accessibilityLabel(item.title(app.english)+" · "+item.cadence(app.english))
             .help(item.feishuImportOnly ? app.t("设置连接", "Set up") : app.t("设置同步方式和间隔","Choose sync mode and interval"))
             .deskPopover(isPresented:$choosingTiming) {
                VStack(alignment:.leading,spacing:14) {
                    HStack {
                        ConnectorLogo(id:item.id,size:26)
                        Text(item.title(app.english)).deskFont(.headline)
                        if item.thirdParty {ThirdPartyMark()}
                        Spacer()
                        Toggle(app.t("启用","Enabled"),isOn:Binding(get:{item.selected},set:select))
                            .toggleStyle(.switch).controlSize(.small)
                    }
                    Divider()
                    TimingControl(hub:hub,item:item)
                }.padding(18).frame(width:item.id=="x" ? 615:540).environmentObject(app)
             }
            Button(action:open) {
                Text(item.stamp(app.english)).deskFont(.system(size: 12.5)).monospacedDigit()
                    .foregroundStyle(.secondary).lineLimit(1).timestampColumn().frame(height:60)
                    .contentShape(Rectangle()).help(item.stamp(app.english, detailed: true))
            }.deskButtonCursors(.plain)
            if item.feishuImportOnly {
                Button(app.t("设置连接", "Set up"), action: open).deskButtonCursors(.link).usageColumn()
            } else {
                Toggle(isOn: Binding(get: { item.selected }, set: select)) {
                    Text(app.t("在 MemoraX Work 中使用\(item.zh)", "Use \(item.en) in MemoraX Work"))
                }
                .labelsHidden().toggleStyle(.switch).controlSize(.small)
                .tint(app.tone == .system ? Color(red: 0.17, green: 0.61, blue: 0.51) : app.accent)
                .deskHandCursor()
                .usageColumn()
                .help(
                    app.t(
                        "关闭后暂停自动同步与检索，保留缓存和授权。",
                        "Turning off pauses refresh and retrieval, keeping cache and permissions."))
            }
            Button(action: open) {
                Image(deskIcon: "chevron.right").font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(hovered ? .secondary : .tertiary)
                    .frame(width: 24, height: 48).contentShape(Rectangle())
            }.buttonStyle(DeskActionStyle(subdued: true)).accessibilityHidden(true)
        }
        .padding(.trailing, 18)
        .background(.primary.opacity(hovered ? 0.043 : 0))
        .onHover { hovered = $0 }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: hovered)
        .deskContextMenu {
            DeskMenuAction(app.t("查看详情", "View details"), deskIcon: "info.circle", action: open)
            if !item.feishuImportOnly {
                DeskMenuAction(
                    item.selected ? app.t("停止用于 MemoraX Work", "Exclude from MemoraX Work") : app.t("用于 MemoraX Work", "Use in MemoraX Work"),
                    deskIcon: item.selected ? "minus.circle" : "plus.circle"
                ) {
                    select(!item.selected)
                }
            }
        }
    }
}

struct ConnectorTile: View {
    @EnvironmentObject private var app: JarvisStore
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovered = false
    let item: ConnectorInfo
    let open: () -> Void
    var body: some View {
        let face = RoundedRectangle(cornerRadius: 20, style: .continuous)
        Button(action: open) {
            VStack(alignment: .leading, spacing: 11) {
                HStack {
                    ConnectorLogo(id: item.id, size: 38)
                    if item.thirdParty {ThirdPartyMark()}
                    Spacer()
                    Image(deskIcon: "plus").font(.system(size: 13, weight: .medium))
                        .foregroundStyle(app.accent).frame(width: 26, height: 26).background(
                            app.accent.opacity(0.095), in: Circle())
                }
                VStack(alignment: .leading, spacing: 4) {
                    item.listTitle(app.english).deskFont(.system(size: 16, weight: .semibold)).lineLimit(1)
                        .minimumScaleFactor(0.80)
                    Text(item.scope(app.english)).deskFont(.system(size: 12.5)).foregroundStyle(.secondary).lineLimit(1)
                        .minimumScaleFactor(0.86)
                }
                HStack(spacing: 5) {
                    Image(deskIcon: "book")
                    Text(app.t("连接指南", "Connection guide")).lineLimit(1)
                    Spacer()
                    Image(deskIcon: "chevron.right").font(.system(size: 10, weight: .semibold))
                }.deskFont(.system(size: 12)).foregroundStyle(hovered ? app.accent : .secondary)
            }.padding(16).frame(maxWidth: .infinity, alignment: .leading)
                .deskCard(20, lightFill: .regularMaterial, lightBorder: Color.primary.opacity(0.07))
                .background {
                    if scheme == .light { face.fill(Color.white.opacity(0.65)) }
                }
                .overlay {
                    if hovered { face.strokeBorder(app.accent.opacity(0.45)).allowsHitTesting(false) }
                }
                .shadow(color: Color.black.opacity(hovered ? 0.06 : 0.022), radius: 6, y: 3)
                .contentShape(face)
        }.deskButtonCursors(.plain)
            .onHover { hovered = $0 }
            .animation(reduceMotion ? nil : .snappy(duration: 0.2), value: hovered)
            .help(app.t("查看连接设置和指南", "View settings and guides"))
            .deskContextMenu {
                DeskMenuAction(app.t("查看详情", "View details"), deskIcon: "info.circle", action: open)
            }
    }
}

struct ConnectorPanel: View {
    @EnvironmentObject private var app: JarvisStore
    @ObservedObject private var hub = ConnectorHub.shared
    @Environment(\.deskDismiss) private var dismiss
    @State private var agent = false
    init(id: String, agent: Bool = false) {
        self.instanceID = id
        _agent = State(initialValue: agent)
    }
    @State private var raw = false
    @State private var copied = false
    @State private var confirm = false
    @State private var showNotice = false
    @State private var register = false
    @State private var configuring = false
    @ObservedObject private var recording = RecordingSync.shared
    @State private var guideAnchor: TourStep?
    @State private var searchingWeChat = false
    @State private var confirmRemoval = false
    let instanceID: String
    private var id: String { ConnectorAccount.provider(instanceID) }
    @State private var calendarGranted = EKEventStore.authorizationStatus(for: .event) == .fullAccess
    private var item: ConnectorInfo {
        if id == "jarvis" { return .syncSettings }
        return hub.items.first { $0.id == instanceID }
            ?? ConnectorAccount(instanceID)?.info
            ?? (id == "wechat" ? .wechat : ConnectorInfo.catalog.first { $0.id == id } ?? .syncSettings)
    }
    private var guide: String {
        let name = (app.english ? "en-" : "zh-Hans-") + (agent ? "agent.md" : "human.md")
        if id == "wechat" {
            return item.wechatPackage?.guide(name) ?? app.t("请重新导入微信连接器包。", "Import the WeChat package again.")
        }
        let key = "Guides/\(id)/\(name)"
        var candidates: [URL?] = [Bundle.main.resourceURL?.appendingPathComponent(key)]
        #if JARVIS_MEMORY_TEST || JARVIS_PREVIEW || DEBUG
        candidates.append(app.projectRoot.appendingPathComponent("macOS/Resources/" + key))
        #endif
        for path in candidates.compactMap({ $0 }) {
            if let text = try? String(contentsOf: path, encoding: .utf8) {
                let value = ConnectorAccount.guide(text, source: instanceID)
                guard let binary = Bundle.main.executableURL, binary.lastPathComponent == ReleaseFeed.executableName else { return value }
                // One pasted command must work even if the app was renamed or installed system-wide.
                let quoted = "'" + binary.path.replacingOccurrences(of: "'", with: "'\\''") + "'"
                let command = "\"$HOME/Applications/\(ReleaseFeed.appName)/\(ReleaseFeed.executablePath)\""
                return value.replacingOccurrences(of: command, with: quoted)
                    .replacingOccurrences(of: "~/Applications/" + ReleaseFeed.appName, with: Bundle.main.bundlePath)
            }
        }
        return app.t("当前安装缺少此文档。", "The guide is missing from this installation.")
    }

    private var operation: [String]? {
        if id != "jarvis" && item.paused { return nil }
        switch id {
        case "wechat": return ["wechat", "sync"]
        case "gmail", "imap", "notion": return item.connected ? ["sync", id] : nil
        case "jarvis": return ConnectorInfo.helperInstalled ? ["jarvis", "migrate"] : nil
        case "feishu", "github": return item.connected && !item.feishuImportOnly ? [id, "sync"] : nil
        case "browser", "messages", "whatsapp", "usage":
            guard item.connected || id == "usage" else { return nil }
            return ConnectorInfo.helperInstalled ? ["jarvis", id, "sync"] : nil
        case "orca", "antigravity", "claude": return [id, "sync"]
        case "codex", "calendar": return [id, "sync"]
        case "codex-remote": return ["codex-remote", "sync-all"]
        case "zoom":
            if item.zoomDays==nil,let location=item.recordingLocation {return item.localZoomArguments(location.url.path)}
            guard let days = item.zoomDays else { return nil }
            return ["zoom", "sync", "--days", String(days)] + (item.zoomChat ? ["--chat"] : [])
        case "tencent-meeting":
            guard let location=item.recordingLocation else{return nil}
            return [id, "sync","--folder",location.url.path] + (item.tencentCalendar ? ["--calendar"] : [])
                + (item.tencentActivity ? ["--usage"] : [])
        default: return nil
        }
    }
    private var detail: String {
        let brief: String
        switch id {
        case "jarvis":
            return app.t(
                "先验证当前定时同步的来源。全部成功后合并后台任务，保留旧应用和配置备份。请先为 MemoraX Work 完成系统授权。",
                "Check all scheduled sources before replacing legacy jobs. Keep previous apps and a backup. Grant required permissions first."
            )
        case "wechat":
            return app.t(
                "使用已配置的本机只读服务，增量更新微信核心快照。MemoraX Work 只保存成功时间、统计和状态。不会发消息。是否允许 AI 整理由单独的开关控制。",
                "Refresh core snapshots using your configured local reader. MemoraX Work saves only time, counts and status. No messages are sent. A separate switch controls Dreaming access."
            )
        case "claude", "antigravity", "orca":
            brief = app.t(
                "只更新本机 \(item.zh) 的会话索引。",
                "Update only the local \(item.en) session index.")
        case "codex":
            return app.t(
                "只在本机更新当前用户的 Codex 会话索引，不复制对话正文。此操作无需打开辅助功能或完全磁盘访问，也无需重启。整理时仅按授权读取可用的历史记录。",
                "Update the local Codex index for this Mac user without copying conversations. No Accessibility, Full Disk Access or restart is required. Dreaming reads available history only when authorized.")
        case "codex-remote":
            brief = app.t(
                "通过 SSH 增量拉取已启用服务器上的 Codex 纯文本对话并保留文件引用。服务器离线时保留已有缓存。",
                "Incrementally sync plain-text Codex transcripts and file references from enabled SSH servers. Offline hosts keep existing cache.")
        case "calendar":
            brief = app.t(
                "按已选日历同步前后 30 天，首次未限定时会覆盖全部可见日历。",
                "Refresh ±30 days for selected calendars. The first sync includes all visible calendars unless restricted."
            )
        case "usage": brief = app.t("按已有排除项更新最近七天的前台区间。", "Refresh the last seven days using current exclusions.")
        case "zoom":
            if item.zoomDays==nil {
                return app.t("读取本地 Zoom 录制目录。关联的日历和前台活动随各自的连接器开关同步。","Read the local Zoom folder, using linked calendar and activity data only while those connectors are enabled.")
            }
            let days = item.zoomDays ?? 0
            brief =
                item.zoomChat
                ? app.t(
                    "按原范围读取 Zoom 云端的会议和团队聊天（\(days) 天）。",
                    "Refresh Zoom cloud meetings and team chat for the existing \(days)-day window.")
                : app.t(
                    "按原范围读取 Zoom 云端会议（\(days) 天），不读取聊天。",
                    "Refresh cloud meetings only for the existing \(days)-day window.")
        case "tencent-meeting":
            brief = app.t(
                "读取绑定的录制目录。关联的日历和前台活动随各自的连接器开关同步。",
                "Read the bound recording folder, using linked calendar and activity data only while those connectors are enabled.")
        case "github", "feishu", "gmail", "imap", "notion":
            brief = app.t(
                "这会连接服务商并读取已绑定范围，可能续期授权。",
                "This contacts the provider within the existing scope and may refresh credentials.")
        default: brief = app.t("按当前已绑定的范围读取本机记录。", "Read local data using the current binding.")
        }
        return brief + " "
            + app.t(
                "成功后会更新本机缓存，范围外的旧记录可能被移除。", "The updated cache may drop older records outside the selected window.")
    }
    private var scopeLabel: String {
        switch id {
        case "just-press-record", "jarvis-pulse":
            return item.skippedRecordings > 0
                ? app.t("上次同步", "Last sync")
                : app.t("最近成功同步", "Last successful sync")
        case "x": return app.t("上次导入", "Last import")
        case "zoom": return app.t("最近同步 · 本地或云端", "Latest local or cloud sync")
        default: return app.t("最近成功同步", "Last successful sync")
        }
    }
    private var header: some View {
        HStack(spacing: 13) {
            ConnectorLogo(id: id, size: 46)
            VStack(alignment: .leading, spacing: 4) {
                Text(item.title(app.english)).deskFont(.system(size: 21, weight: .semibold))
                if item.thirdParty {ThirdPartyMark()}
                Text(item.scope(app.english)).foregroundStyle(.secondary)
            }
            Spacer()
            if id == "orca" {
                Toggle(app.t("连接 Orca", "Connect Orca"), isOn: Binding(
                    get: { item.selected && item.timing.orcaLink == true },
                    set: { hub.setSelected(instanceID, $0) }
                )).toggleStyle(.switch).tint(app.accent)
            } else if id != "jarvis" && !item.feishuImportOnly && (item.connected || id == "wechat") {
                Toggle(
                    app.t("用于 MemoraX Work", "Use in MemoraX Work"),
                    isOn: Binding(get: { item.selected }, set: { hub.setSelected(instanceID, $0) })
                )
                .toggleStyle(.switch).tint(app.accent)
            }
        }
    }

    @ViewBuilder private var footerLeading: some View {
        Button {
            let guide = app.english
                ? Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/QuickStart-en.html")
                : ConnectorRuntime.resources.appendingPathComponent("QuickStart.html")
            NSWorkspace.shared.open(
                FileManager.default.fileExists(atPath: guide.path)
                    ? guide : ConnectorInfo.helper.deletingLastPathComponent())
        } label: {
            Label(app.t("接入指南", "Setup guide"), deskIcon: "folder")
        }
        if id == "wechat" {
            Button(app.t("移除连接器", "Remove connector")) {
                confirmRemoval = true
            }.disabled(hub.busyID != nil)
        }
        Spacer(minLength: 0).frame(height: 24).overlay {
            if let notice = panelNotice {
                Button { showNotice.toggle() } label: {
                    Text(notice).deskFont(.caption).lineLimit(1)
                        .padding(.horizontal, 10).padding(.vertical, 4)
                        .background(.quaternary.opacity(0.5), in: Capsule())
                }
                .deskButtonCursors(.plain).foregroundStyle(.secondary).help(notice)
                .deskPopover(isPresented: $showNotice) {
                    Text(notice).deskSelectableText().frame(maxWidth: 320, alignment: .leading).padding(12)
                }
            }
        }
        Button(id == "codex" && (!item.connected || hub.busyID == instanceID) ? app.t("关闭", "Close") : app.t("完成", "Done")) {
            if id == "codex", app.tour.step == .connected { app.tour.end(skipped:false) }
            dismiss()
        }.buttonStyle(QuietPill(compact: true))
            .tourTarget(.connected,when:id == "codex")
            .keyboardShortcut(id == "codex" ? nil : .cancelAction)
    }

    @ViewBuilder private var operationButton: some View {
        if hub.busyID == instanceID {
            ProgressView().controlSize(.small)
            Text(app.t("处理中…", "Working…")).foregroundStyle(.secondary)
        } else if id == "jarvis" {
            if ConnectorInfo.helperInstalled {
                if hub.members.contains(where: \.legacySchedule) {
                    Button(app.t("迁移旧任务", "Migrate jobs")) { confirm = true }.buttonStyle(QuietPill(compact: true))
                }
                Button(app.t("完全磁盘访问", "Full Disk Access")) {
                    if let url = URL(
                        string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")
                    {
                        NSWorkspace.shared.open(url)
                    }
                }.buttonStyle(QuietPill(compact: true))
            } else {
                Button(app.t("打开安装位置", "Open install folder")) {
                    NSWorkspace.shared.open(ConnectorInfo.helper.deletingLastPathComponent())
                }.buttonStyle(QuietPill(compact: true))
            }
        } else if id == "calendar" && !calendarGranted {
            Button(app.t("日历授权", "Allow Calendar")) {
                Task { @MainActor in
                    let state = EKEventStore.authorizationStatus(for: .event)
                    if state == .denied || state == .restricted {
                        if let url = URL(
                            string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars")
                        {
                            NSWorkspace.shared.open(url)
                        }
                    } else {
                        let store = EKEventStore()
                        _ = try? await store.requestFullAccessToEvents()
                    }
                    calendarGranted = EKEventStore.authorizationStatus(for: .event) == .fullAccess
                }
            }.buttonStyle(QuietPill(compact: true))
        } else if id == "wechat" {
            if item.selected {
                Button(app.t("检查归档", "Check archive")) { chooseFile() }.buttonStyle(QuietPill(compact: true))
            }
            if operation != nil && item.selected {
                Button(item.connected ? app.t("立即同步", "Sync now") : app.t("连接微信", "Connect WeChat")) {
                    confirm = true
                }
                .buttonStyle(QuietPill(compact: true))
                if item.wechatPackage != nil {
                    Button(app.t("搜索聊天", "Search chats")) { searchingWeChat = true }.buttonStyle(DeskMonochromeStyle())
                }
            }
        } else if id == "eml" && item.selected {
            Button(app.t("导入 EML", "Import EML")) { chooseFile() }
                .buttonStyle(QuietPill(compact: true))
        } else if id == "imap" && !item.connected {
            Button(app.t("连接邮箱", "Connect mailbox")) { register = true }.buttonStyle(QuietPill(compact: true))
        } else if operation != nil && item.selected {
            if id=="tencent-meeting" || (id=="zoom" && item.zoomDays==nil) {
                Button(item.connected ? app.t("立即同步","Sync now"):app.t("连接并同步","Connect and sync")) {
                    confirm = true
                }.buttonStyle(DeskMonochromeStyle())
            } else if id == "codex" {
                Button(item.connected ? app.t("立即同步","Sync now") : app.t("连接并同步","Connect and sync")) {
                    confirm = true
                }.buttonStyle(DeskMonochromeStyle()).tourTarget(.connect, .refresh)
            } else {
                Button(app.t("立即同步","Sync now")) { confirm = true }.buttonStyle(QuietPill(compact: true))
            }
        }
    }

    @ViewBuilder private var folderPreview: some View {
        let isRec = RecordingSync.isRecordingSource(id)
        let recWorker = RecordingSync.worker(for: id)
        if item.selected,!item.paused,(id != "zoom" || item.zoomDays==nil),
           let location=item.recordingLocation {
            RecordingFolderPreview(location:location,
                skips:isRec ? (recWorker.status["incomplete_files"] as? [String] ?? []):[],
                refresh:isRec ? ConnectorBridge.timestamp(recWorker.status["time"]):item.lastSync)
        }
    }

    private var panelNotice: String? {
        guard hub.noticeID == instanceID, !(id == "wechat" && item.selected && item.issue) else { return nil }
        return hub.notice
    }

    @ViewBuilder private var connectionStatus: some View {
        if id == "jarvis" {
            if !ConnectorInfo.helperInstalled {
                Text(app.t("请重新安装完整的 MemoraX Work.app。", "Reinstall the full MemoraX Work app."))
                    .deskFont(.callout).foregroundStyle(.orange)
            }
        } else if id == "wechat" && item.wechatPackage == nil {
            Text(app.t("请在「连接器」中点「导入」，选择微信专用连接器包。导入后默认关闭。",
                       "Choose Import in Connectors and select the WeChat package. It stays off by default."))
                .deskFont(.callout).foregroundStyle(.secondary)
        } else if id == "wechat" && !item.selected {
            Text(
                app.t(
                    "先打开「用于 MemoraX Work」，再点「搜索聊天」选择归档或已有快照。导入不会读取聊天。",
                    "Turn on Use in MemoraX Work and open Search chats to choose an archive or snapshot. Import does not read chats."
                )
            )
            .deskFont(.callout).foregroundStyle(.secondary)
        } else if item.feishuImportOnly {
            Label(app.t("已连接。可从「记忆 → 资料」导入文档和会议纪要。如需同步聊天，请在「设置连接」中选择会话。",
                        "Connected. Import documents and meeting notes from Memory → Materials. To sync chats, choose conversations in Set up."),
                  deskIcon: "checkmark.circle")
                .deskFont(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        } else if item.connected {
            VStack(alignment: .leading, spacing: 9) {
                HStack(spacing: 6) {
                    Circle().fill(item.color).frame(width: 7, height: 7)
                    Text(item.cadence(app.english)).fontWeight(.medium)
                    Spacer()
                    Text(scopeLabel).foregroundStyle(.secondary)
                    Text(item.stamp(app.english, detailed: true)).monospacedDigit()
                }.deskFont(.system(size: 12))
                if let summary = item.codexSummary(app.english) {
                    Text(summary).deskFont(.callout).fixedSize(horizontal: false, vertical: true)
                }
                if id == "wechat" && item.selected {
                    Toggle(
                        app.t("加入整理与首页检索", "Include in Dreaming and Home search"),
                        isOn: Binding(
                            get: { item.wechatDreaming },
                            set: { value in
                                do { try hub.setWeChatDreaming(value) } catch {
                                    hub.notice = app.t("请检查已授权的微信快照。", "Check the authorized WeChat snapshot.")
                                }
                            })
                    )
                    .toggleStyle(.switch).tint(app.accent)
                    .disabled(!item.wechatDreaming && item.issue)
                    .accessibilityIdentifier("wechat.dreaming")
                    if item.wechatDreaming, let latest = item.wechatLatest {
                        LabeledContent(
                            app.t("快照最新文字", "Latest text"),
                            value: latest.formatted(date: .abbreviated, time: .shortened)
                        )
                        .deskFont(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    }
                    Text(
                        app.t(
                            "开启后，已登录的 Codex 可读取快照中的单聊和群聊文字。仅统计单聊频率。关闭不删除已生成的记忆。",
                            "Codex may read direct and group text in the snapshot. Only direct chats count toward contact frequency. Turning off keeps existing memories."
                        )
                    )
                    .deskFont(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                folderPreview
                if RecordingSync.isRecordingSource(id) {RecordingSummary(sourceID: id)} else if id == "wechat", let counts = item.wechatCounts {
                    HStack(spacing: 15) {
                        Label(
                            app.t("\(counts.chats.formatted()) 个会话", "\(counts.chats.formatted()) chats"),
                            deskIcon: "bubble.left.and.bubble.right")
                        Label(
                            app.t(
                                "\(counts.messages.formatted()) 条消息", "\(counts.messages.formatted()) messages"),
                            deskIcon: "text.bubble")
                        Spacer()
                        Label(app.t("本机快照 · 只读", "Local snapshot · Read only"), deskIcon: "lock")
                    }.deskFont(.caption).foregroundStyle(.secondary).monospacedDigit()
                }
                Divider()
                TimingControl(hub:hub,item:item)
            }.padding(14)
            .deskCard(16, lightFill: .quaternary.opacity(0.44), lightBorder: Color.clear)
        }
    }

    @ViewBuilder private var warnings: some View {
        if id == "codex", let panelNotice, !item.connected || hub.lastReadFailure != nil {
            Text(panelNotice).deskFont(.callout).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
        }
        if RecordingSync.isRecordingSource(id) && RecordingSync.worker(for: id).failed && !item.connected {
            Text(
                id == RecordingSync.pulseID
                    ? app.t("请确认 Apple Watch 已通过 iCloud 同步 MemoraX Work，或手动选择录音目录。", "Check that MemoraX Work has synced via iCloud Drive, or choose the recordings folder.")
                    : app.t("请确认 iCloud 已下载录音，或手动选择 Just Press Record 目录。", "Check iCloud downloads or choose your Just Press Record folder.")
            ).deskFont(.caption).foregroundStyle(.orange)
        }
        if let reason = item.backgroundFailure {
            Label(
                reason == "authorization"
                    ? app.t("后台授权失败。请在「设置连接」检查授权并重试。", "Background authorization failed. Check access in Set up.")
                    : app.t("上次后台刷新未完成", "Last background refresh failed") + " · " + reason,
                deskIcon: "exclamationmark.triangle"
            ).deskFont(.callout).foregroundStyle(.orange)
        }
        if id == "wechat" && item.selected && item.issue {
            let error = WeChatQuery.Failure(rawValue: item.wechatError ?? "") ?? .sync_failed
            Text(error.hint(app.english)).deskFont(.callout).foregroundStyle(.orange)
        } else if panelNotice == nil, let hint = hub.failureHint(for: item, english: app.english) {
            Text(hint).deskFont(.callout).foregroundStyle(.orange).frame(maxWidth: .infinity, alignment: .leading)
        }
        if let url = hub.errorSettingsURL(for: instanceID) {
            Link(app.t("打开系统设置", "Open System Settings"), destination: url)
                .deskFont(.callout).frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var guideToolbar: some View {
        HStack {
            DeskPageTabs(app.t("阅读模式", "Audience"), selection: $agent, [
                .init(false, app.t("用户指南", "User guide")),
                .init(true, "Agent")
            ])
            Spacer()
            ToolGlyph(raw ? "doc.richtext" : "chevron.left.forwardslash.chevron.right",
                      raw ? app.t("预览", "Preview") : app.t("查看 Markdown 源文件", "Show Markdown source"),
                      selected: raw) { raw.toggle() }
            Button {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(guide, forType: .string)
                copied = true
                Task {
                    try? await Task.sleep(for: .seconds(1.4))
                    copied = false
                }
            } label: {
                Label(
                    copied ? app.t("已复制", "Copied") : app.t("复制 Markdown", "Copy Markdown"),
                    deskIcon: copied ? "checkmark" : "doc.on.doc")
            }.buttonStyle(QuietPill(compact: true))
        }
        .padding(.top, guideAnchor == .manual || guideAnchor == .interval ? 180 : 0)
    }

    private var content: some View {
        DeskScrollView {
            VStack(alignment: .leading, spacing: 18) {
                connectionStatus
                warnings
                if id == "codex-remote" {
                    RemoteCodexConnectorCard(servers: item.remoteCodexServers)
                }
                if id == RecordingSync.pulseID {
                    WatchSyncSettingsCard(inConnectorPanel: true)
                }
                if !item.connected && id != "jarvis" && id != "wechat" && id != "eml" {
                    folderPreview
                    TimingControl(hub:hub,item:item)
                }
                guideToolbar
                if item.thirdParty { SourceWarning() }
                ConnectorGuide(text: guide, raw: raw, source: agent ? nil : id)
                    .id("\(id)-\(raw)-\(agent)-\(app.english)")
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 4)
                    .padding(.bottom, guideAnchor == .connect || guideAnchor == .refresh || guideAnchor == .connected ? 200 : 0)
            }
            .padding(.horizontal, DeskSurfaceStyle.contentInset).padding(.vertical, 18)
        }
        .scrollBounceBehavior(.basedOnSize)
    }

    @ViewBuilder private var footer: some View {
        if RecordingSync.isRecordingSource(id) {
            RecordingControls(hub: hub, item: item) { footerLeading }
        } else {
            HStack {
                footerLeading
                if [
                    "jarvis", "messages", "whatsapp", "calendar", "browser", "github", "feishu", "notion", "zoom",
                    "gmail", "tencent-meeting", "x", "imap",
                ].contains(id) && (id != "calendar" || calendarGranted) && (id != "imap" || item.connected) {
                    Button(id == "jarvis" ? app.t("后台同步", "Background sync") :
                            id == "feishu" && !item.connected ? app.t("连接飞书", "Connect Feishu") : app.t("设置连接", "Set up")) {
                        configuring = true
                    }
                    .buttonStyle(.deskPrimary).disabled(hub.busyID == instanceID)
                }
                operationButton.disabled(hub.busyID != nil)
            }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            header
                .tourTarget(.connect,.refresh,when:id == "codex" && (!item.selected || item.paused || hub.busyID == instanceID))
                .padding([.horizontal, .top], DeskSurfaceStyle.contentInset).padding(.bottom, 16)
            Divider()
            content
            Divider()
            footer
                .deskSheetFooter()
                .padding(.top, DeskSurfaceStyle.footerInset)
        }.sheetBounds(width: 720, height: 660)
            .tint(app.accent)
            .onExitCommand { dismiss() }
            .onReceive(app.tour.$step) { step in
                if id == "codex" { guideAnchor = step }
            }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                if id == "calendar" { calendarGranted = EKEventStore.authorizationStatus(for: .event) == .fullAccess }
            }
            .onChange(of: agent) { _, _ in copied = false }
            .deskAlert(
                id == "jarvis"
                    ? app.t("迁移已有后台任务？", "Migrate existing jobs?")
                    : app.t("同步 \(item.zh)？", "Sync \(item.en)?"), isPresented: $confirm
            ) {
                DeskAlertButton(app.t("取消", "Cancel"), role: .cancel) {}
                DeskAlertButton(id == "jarvis" ? app.t("迁移", "Migrate") : app.t("同步", "Sync")) {
                    if let operation {
                        hub.perform(.refresh(operation), id: instanceID, project: app.projectRoot, english: app.english)
                    }
                }
            } message: {
                Text(detail)
            }
            .deskAlert(app.t("移除微信连接器？", "Remove WeChat connector?"), isPresented: $confirmRemoval) {
                DeskAlertButton(app.t("取消", "Cancel"), role: .cancel) {}
                DeskAlertButton(app.t("移除", "Remove"), role: .destructive) {
                    do {
                        try hub.removeWeChat()
                        dismiss()
                    } catch { hub.notice = app.t("移除失败，请核对本机包目录权限。", "Removal failed. Check package folder access.") }
                }
            } message: {
                Text(
                    app.t(
                        "仅移除 MemoraX Work 保存的连接器包。保留源文件、已有快照和独立授权。",
                        "Remove only the saved connector package. Keep exports, snapshots and independent permissions."
                    ))
            }
            .deskSheet(isPresented: $searchingWeChat) {
                WeChatSearch().environmentObject(app)
            }
            .deskSheet(isPresented: $configuring) { ConnectorSetup(item: item).environmentObject(app) }
            .deskSheet(isPresented: $register) {
                ConnectorIMAP { action in hub.perform(action, id: instanceID, project: app.projectRoot, english: app.english)
                }.environmentObject(app)
            }
    }

    private func chooseFile() {
        let chooser = NSOpenPanel()
        chooser.allowsMultipleSelection = false
        if id == "eml" { chooser.directoryURL = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first }
        chooser.canChooseDirectories = false
        chooser.allowedContentTypes = (id == "eml" ? ["eml"] : ["txt", "zip", "json", "jsonl"]).compactMap {
            UTType(filenameExtension: $0)
        }
        chooser.message =
            id == "eml"
            ? app.t("将所选邮件的内容保存到本机快照。", "Save the selected message in the local snapshot.")
            : app.t("仅在本机校验所选文件，不保存正文。", "Validate locally without saving the transcript.")
        chooser.prompt = id == "eml" ? app.t("导入", "Import") : app.t("检查", "Check")
        guard chooser.runModal() == .OK, let url = chooser.url else { return }
        hub.perform(
            id == "eml" ? .eml(url) : .checkArchive(url), id: id, project: app.projectRoot, english: app.english)
    }
}

private struct GuideCommand: View {
    let line: String
    @State private var copied = false
    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Text(verbatim: line).font(.system(size: 12, design: .monospaced)).lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
            Button {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(line, forType: .string)
                copied = true
                Task {
                    try? await Task.sleep(for: .seconds(1.5))
                    copied = false
                }
            } label: {
                Image(deskIcon: copied ? "checkmark" : "doc.on.doc")
            }.deskBarControl().accessibilityLabel(JarvisLanguage.text("复制命令", "Copy command"))
        }.padding(12).background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 11))
    }
}

struct ConnectorGuide: View {
    let text: String
    let raw: Bool
    var source: String? = nil
    @EnvironmentObject private var app: JarvisStore
    @State private var preview: ConnectorIllustration?
    private func rich(_ value: String) -> Text {
        if let parsed = try? AttributedString(
            markdown: value, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))
        {
            return Text(parsed)
        }
        return Text(verbatim: value)
    }
    @ViewBuilder private func block(_ s: String) -> some View {
        if s.hasPrefix("## ") || s.hasPrefix("### ") {
            Text(verbatim: String(s.drop(while: { $0 == "#" })).trimmingCharacters(in: .whitespaces)).deskFont(
                .system(size: 15, weight: .semibold)
            ).padding(.top, 6)
        } else if s.hasPrefix("```") {
            let lines = s.components(separatedBy: "\n").dropFirst().dropLast()
            ForEach(Array(lines.enumerated()), id: \.offset) { _, line in GuideCommand(line: line) }
        } else if s.hasPrefix("- ") {
            VStack(alignment: .leading, spacing: 5) {
                ForEach(Array(s.components(separatedBy: "\n").enumerated()), id: \.offset) { _, line in
                    rich(line.hasPrefix("- ") ? String(line.dropFirst(2)) : line).deskFont(.callout).foregroundStyle(
                        .secondary)
                }
            }.padding(12).frame(maxWidth: .infinity, alignment: .leading).background(
                .quaternary.opacity(0.38), in: RoundedRectangle(cornerRadius: 12))
        } else if let number = ConnectorWalkthrough.stepNumber(s) {
            HStack(alignment: .top, spacing: 10) {
                Text(String(number)).deskFont(.system(size: 12, weight: .semibold, design: .rounded)).foregroundStyle(
                    Color.accentColor
                )
                .frame(width: 21, height: 21).background(Color.accentColor.opacity(0.11), in: Circle())
                rich(String(s.dropFirst(String(number).count + 2))).lineSpacing(4).fixedSize(horizontal: false, vertical: true)
            }
        } else {
            rich(s).lineSpacing(4).fixedSize(horizontal: false, vertical: true)
        }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            if raw {
                Text(verbatim: text).font(.system(size: 12, design: .monospaced)).fixedSize(
                    horizontal: false, vertical: true)
            } else {
                ForEach(ConnectorWalkthrough.parts(text, source: source)) { part in
                    if !part.value.isEmpty {block(part.value)}
                    if let source {
                        if part.entry { ConnectorGuideLinks(source: source, english: app.english) }
                        if let figure = part.figure {
                            GuideFigureCard(figure: figure, english: app.english) { preview = figure }
                        }
                    }
                }
            }
        }.deskFont(.system(size: 13.5)).textSelection(.enabled)
        .deskSheet(item: $preview) { figure in
            GuideImageSheet(figure: figure, english: app.english)
        }
    }
}

struct ConnectorIMAP: View {
    @EnvironmentObject private var app: JarvisStore
    @Environment(\.deskDismiss) private var dismiss
    @State private var form = IMAPAccountForm()
    @State private var review: IMAPAccountForm.Review?
    @State private var confirming = false
    @State private var alternative: ConnectorInfo?
    let submit: (ConnectorAction) -> Void

    private func t(_ zh: String, _ en: String) -> String { app.t(zh,en) }
    private func explanation(_ provider:IMAPAccountForm.Provider) -> String {
        switch provider {
        case .qq:
            return t("打开 QQ 邮箱网页，在「设置」的账户或安全设置中开启 IMAP 服务，完成验证后生成授权码。",
                     "In QQ Mail settings, enable IMAP under Account or Security, verify your identity and generate an authorization code.")
        case .netease163, .netease126, .yeah:
            return t("登录网易邮箱网页，点「设置 → POP3/SMTP/IMAP」，开启 IMAP，再点「新增授权密码」。",
                     "Open NetEase Mail settings, choose POP3/SMTP/IMAP, enable IMAP, then generate a client authorization code.")
        case .iCloud:
            return t("打开 Apple 账户，在「登录和安全 → App 专用密码」为 MemoraX Work 生成密码。默认用 @ 前的名称登录。",
                     "In Apple Account → Sign-In and Security → App-Specific Passwords, create one for MemoraX Work. The default login uses the part before @.")
        case .gmail:
            return t("请用 Gmail 连接器登录。在设置里选好桌面应用的 OAuth 配置文件，点「使用 Google 登录」，再到浏览器授权。",
                     "Open the Gmail connector, choose your desktop OAuth configuration and select Sign in with Google to authorize in the browser.")
        case .outlook:
            return t("Outlook.com 需要 Microsoft OAuth2 授权。这里支持 IMAP 密码登录。要先查看一封邮件，可以把它存成 EML，再从「本地邮件」导入。",
                     "Outlook.com requires Microsoft OAuth2. This form supports IMAP password sign-in. To read an individual message, save it as EML and import it through Mail Files.")
        }
    }
    @ViewBuilder private func providerHelp(_ provider: IMAPAccountForm.Provider) -> some View {
        VStack(alignment:.leading,spacing:7) {
            Text(explanation(provider)).fixedSize(horizontal:false,vertical:true)
            Link(provider.requiresBrowser ? t("查看官方说明","Provider instructions")
                 : (provider == .iCloud ? t("打开 Apple 账户","Open Apple Account") : t("打开网页版邮箱","Open webmail")),
                 destination:provider.settings)
        }.deskFont(.callout).padding(12).frame(maxWidth:.infinity,alignment:.leading)
            .background(app.accent.opacity(0.07),in:.rect(cornerRadius:12))
    }
    private func confirmation(_ value: IMAPAccountForm.Review) -> String {
        let identity = value.address == value.login ? value.address : value.address + "\n" + t("登录名 ","Sign-in name ") + value.login
        let custom = value.custom ? t("这是手动填写的服务器，请先核对服务商提供的域名。\n\n",
                                    "You entered this server manually. Check the hostname against the provider's settings.\n\n") : ""
        return custom + identity + "\n" + value.host + " · TLS 993\n\n" +
            t("确认后，MemoraX Work 会把登录名和专用密码发送到上面的服务器，读取收件箱最近 3 封邮件并缓存到这台 Mac，凭据存入钥匙串。服务商授予的权限可能更广。",
              "MemoraX Work will send the login and app password to this server, cache the latest three inbox messages on this Mac and store credentials in Keychain. Your provider may grant broader access.")
    }
    var body: some View {
        VStack(alignment:.leading,spacing:13) {
            Text(t("其他邮箱 · IMAP","Other Mail · IMAP")).deskFont(.title2.weight(.semibold))
            Text(t("先填完整邮箱地址。常用邮箱会自动填入收件服务器，其他邮箱可按服务商的说明填写。",
                   "Enter your address first. MemoraX Work suggests a server for common providers. You can also enter your provider’s IMAP hostname."))
                .deskFont(.callout).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            TextField(t("邮箱地址或 IMAP 用户名","Email address or IMAP username"),
                      text:Binding(get:{form.user},set:{form.changeUser($0)}))
                .accessibilityIdentifier("imap.user")
            if form.provider?.requiresBrowser != true {
                HStack {
                    Text(t("收件服务器","Incoming server")).deskFont(.callout.weight(.medium))
                    Text("TLS 993").deskFont(.caption).foregroundStyle(.secondary)
                    Spacer()
                    if let suggested=form.suggestedHost, form.host.lowercased() != suggested {
                        Button(t("恢复建议","Use suggestion")) { form.changeHost(suggested) }
                            .deskButtonCursors(.link).deskFont(.callout)
                    }
                }
                TextField("imap.example.org",text:Binding(get:{form.host},set:{form.changeHost($0)}))
                    .accessibilityIdentifier("imap.host")
            }
            if let route=form.browserRoute {
                providerHelp(route)
            } else {
                if let provider=form.provider { providerHelp(provider) }
                if form.useAppleName {
                    Toggle(t("使用完整邮箱地址登录","Use the full address to sign in"),
                           isOn:Binding(get:{form.fullAddress},set:{form.changeFullAddress($0)}))
                        .deskFont(.callout)
                }
                if !form.host.isEmpty && !IMAPAccountForm.validHost(form.host) {
                    Text(t("请填写服务器域名，如 imap.example.org。端口已设为 993。",
                           "Enter a hostname such as imap.example.org. The port is already set to 993."))
                        .deskFont(.caption).foregroundStyle(.orange)
                } else if form.custom && form.suggestedHost != nil {
                    Text(t("服务器与该邮箱的建议地址不同，请先向服务商核对。",
                           "This server differs from the suggestion. Check it with your provider first."))
                        .deskFont(.caption).foregroundStyle(.orange)
                } else if !form.user.isEmpty && !form.addressValid {
                    Text(t("请核对邮箱地址或服务商指定的登录名。","Check the address or provider sign-in name."))
                        .deskFont(.caption).foregroundStyle(.orange)
                }
                SecureField(t("客户端授权码或 App 专用密码","Authorization code or app password"),
                            text:Binding(get:{form.password},set:{form.changePassword($0)}))
                    .disabled(!form.canEnterPassword).accessibilityIdentifier("imap.password")
                if !form.password.isEmpty && form.review == nil {
                    Text(t("请重新核对授权码。此客户端支持可打印的 ASCII 字符。",
                           "Check the authorization code. This client supports printable ASCII characters."))
                        .deskFont(.caption).foregroundStyle(.orange)
                }
                Text(t("连接前可再次核对账号和服务器。首次读取收件箱最近 3 封邮件，凭据存入钥匙串。",
                       "Review the account and server before connecting. MemoraX Work reads the latest three inbox messages and saves credentials in Keychain."))
                    .deskFont(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            }
            HStack {
                Spacer()
                Button(t("取消","Cancel")) { form.clearSecret(); dismiss() }.buttonStyle(QuietPill(compact: true))
                if let route=form.browserRoute {
                    Button(route == .gmail ? t("打开 Gmail 设置","Open Gmail setup") : t("打开本地邮件","Open Mail Files")) {
                        form.clearSecret()
                        alternative=ConnectorInfo.catalog.first { $0.id == (route == .gmail ? "gmail" : "eml") }
                    }.buttonStyle(QuietPill(compact: true)).accessibilityIdentifier("imap.alternative")
                } else {
                    Button(t("连接并读取","Connect and read")) {
                        guard let value=form.review else {return}
                        review=value
                        confirming=true
                    }.buttonStyle(QuietPill(compact: true)).disabled(form.review == nil).accessibilityIdentifier("imap.connect")
                }
            }.deskSheetFooter(outerInset: DeskSurfaceStyle.contentInset)
        }.textFieldStyle(.desk).controlSize(.large).padding(DeskSurfaceStyle.contentInset).frame(width:420)
            .deskAlert(t("确认邮箱和收件服务器","Confirm account and server"),isPresented:$confirming,presenting:review) { value in
                DeskAlertButton(t("返回核对","Go back"),role:.cancel) { review=nil }
                DeskAlertButton(t("确认连接","Confirm connection")) {
                    guard let action=form.confirmed(value) else {return}
                    review=nil
                    dismiss()
                    submit(action)
                }
            } message:{ value in Text(verbatim:confirmation(value)) }
            .deskSheet(item:$alternative) { item in
                if item.id == "gmail" { ConnectorSetup(item:item) }
                else { ConnectorPanel(id:item.id) }
            }
            .onDisappear { form.clearSecret() }
    }
}
