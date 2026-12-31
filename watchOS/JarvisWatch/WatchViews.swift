import SwiftUI
import WatchKit

// Leave lists and text on the native black surface. The system supplies
// toolbar material and adapts interactive controls to accessibility settings.
private extension View {
    @ViewBuilder
    func pulseAction(prominent: Bool = false) -> some View {
        if #available(watchOS 26.0, *) {
            if prominent { buttonStyle(.glassProminent) }
            else { buttonStyle(.glass) }
        } else {
            if prominent { buttonStyle(.borderedProminent) }
            else { buttonStyle(.bordered) }
        }
    }

    @ViewBuilder
    func recordSurface(_ color: Color, reduced: Bool) -> some View {
        if #available(watchOS 26.0, *), !reduced {
            glassEffect(.regular.tint(color).interactive(), in: Circle())
        } else {
            background(color.gradient, in: Circle())
        }
    }
}

public struct WatchRootView: View {
    @EnvironmentObject private var model: WatchAppModel
    @Environment(\.scenePhase) private var scenePhase

    public init() {}

    public var body: some View {
        Group {
            if model.showsGuide {
                PulseGuide()
            } else {
                TabView(selection: $model.selectedTab) {
                    WatchRecorderView().tag(0)
                    WatchTodosView().tag(1)
                    WatchClipsAndSettingsView().tag(2)
                }
                .tabViewStyle(.page)
            }
        }
        .onChange(of: model.selectedTab) { _, tab in
            if tab == 1 { model.refreshAll() }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { model.refreshAll() }
        }
    }
}

private struct PulseGuide: View {
    @EnvironmentObject private var model: WatchAppModel
    @State private var step = 0
    init() {
        #if DEBUG && targetEnvironment(simulator)
        let args = ProcessInfo.processInfo.arguments
        if args.contains("guide2") { _step = State(initialValue: 1) }
        if args.contains("guide3") { _step = State(initialValue: 2) }
        #endif
    }

    var body: some View {
        let cards = [
            ("waveform", model.t("轻点录音", "Tap to record"),
             model.t("点波形开始，点方块停止。\n请先征得录音同意。", "Ask first. Tap the wave to start, square to stop.")),
            ("checklist", model.t("左滑查看待办", "Swipe for tasks"),
             model.t("点圆圈完成，点标题查看。\n再左滑进入设置。", "Tap to finish a task. Swipe for settings.")),
            ("icloud", model.t("同步到 Mac", "Sync with Mac"),
             model.t("两端登录同一 iCloud。\nMac 上启用 Pulse。", "Use the same iCloud. Enable Pulse on Mac."))
        ]
        let card = cards[step]
        let compact = WKInterfaceDevice.current().screenBounds.height < 210
        ScrollView {
            VStack(spacing: compact ? 4 : 7) {
                HStack {
                    Button { model.finishGuide() } label: {
                        Text(model.t("跳过", "Skip"))
                            .frame(minWidth: 36, minHeight: 27)
                            .contentShape(Rectangle())
                    }.buttonStyle(.plain).foregroundStyle(.cyan)
                    Spacer()
                    Text("\(step + 1) / \(cards.count)").foregroundStyle(.secondary)
                }
                .font(.caption2)
                .padding(.horizontal, 6)
                .overlay {
                    Image(systemName: card.0)
                        .font(.system(size: compact ? 18 : 21, weight: .semibold))
                        .foregroundStyle(.cyan)
                        .accessibilityHidden(true)
                }
                Text(card.1).font(.headline).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                Text(card.2).font(.caption2).foregroundStyle(.secondary)
                    .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                Button {
                    if step == 2 { model.finishGuide() } else { step += 1 }
                } label: {
                    Text(step == 2 ? model.t("开始使用", "Get started") : model.t("下一步", "Next"))
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.black)
                        .frame(maxWidth: .infinity)
                }
                .pulseAction(prominent: true)
                .tint(.cyan)
                .controlSize(.small)
            }
            .frame(maxWidth: .infinity)
        }
        .contentMargins(.top, 0, for: .scrollContent)
    }
}

struct WatchRecorderView: View {
    @EnvironmentObject private var model: WatchAppModel
    @Environment(\.isLuminanceReduced) private var isAOD
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var snap: SpeechGateSnapshot { model.recorderSnapshot }

    private var status: String {
        if model.isStarting { return model.t("正在启动…", "Starting…") }
        if model.isStopping { return model.t("正在保存…", "Saving…") }
        guard model.isRecording else { return model.t("轻点录音", "Tap to record") }
        switch snap.activity {
        case .capturingSpeech: return model.t("正在录音", "Recording")
        case .filteringNoise: return model.t("过滤噪音中", "Filtering noise")
        case .monitoringSilence: return model.t("等待人声", "Listening")
        case .interruptedRecovering: return model.t("中断，正在恢复", "Resuming…")
        case .idle: return model.t("准备中…", "Preparing…")
        }
    }

    var body: some View {
        let recording = model.isRecording
        let tint = recording ? Color.red : Color.cyan
        let compact = WKInterfaceDevice.current().screenBounds.height < 210
        let diameter: CGFloat = compact ? 56 : 68
        VStack(spacing: compact ? 4 : 7) {
            if recording {
                HStack(spacing: 5) {
                    Circle().fill(snap.activity == .interruptedRecovering ? .orange : .red).frame(width: 7, height: 7)
                    Text(status)
                    Text(time(snap.monitoredSeconds)).monospacedDigit()
                }.font(.caption.weight(.semibold))
            } else {
                Text("MemoraX Work").font(.system(.headline, design: .rounded, weight: .semibold))
                    .lineLimit(1).minimumScaleFactor(0.75)
            }
            Button { model.toggleRecording() } label: {
                ZStack {
                    Circle().stroke(tint.opacity(0.32), lineWidth: 2)
                        .scaleEffect(recording && !isAOD && !reduceMotion ? 1 + CGFloat(snap.levelNormalized) * 0.10 : 1)
                        .animation(.easeOut(duration: 0.16), value: snap.levelNormalized)
                    Image(systemName: recording ? "stop.fill" : "waveform")
                        .font(.system(size: compact ? 23 : 26, weight: .bold))
                        .foregroundStyle(recording ? .white : .black)
                        .frame(width: diameter - 9, height: diameter - 9)
                        .recordSurface(tint, reduced: isAOD)
                }.frame(width: diameter, height: diameter).contentShape(Circle())
            }
            .buttonStyle(.plain)
            .disabled(model.isScreenLocked || model.isStarting || model.isStopping)
            .accessibilityLabel(recording ? model.t("停止录音", "Stop recording") : model.t("开始录音", "Start recording"))
            if recording {
                if model.isScreenLocked {
                    Label(model.t("长按解锁", "Hold to unlock"), systemImage: "lock.fill")
                        .foregroundStyle(.orange).font(.caption.weight(.semibold))
                        .padding(.horizontal, 13).frame(minHeight: 31).background(.orange.opacity(0.16), in: Capsule())
                        .onLongPressGesture(minimumDuration: 1) { unlock() }
                        .accessibilityAddTraits(.isButton)
                        .accessibilityAction { unlock() }
                } else {
                    Button {
                        WKInterfaceDevice.current().play(.click)
                        model.isScreenLocked = true
                    } label: {
                        Label(model.t("防误触", "Touch lock"), systemImage: "lock.open").font(.caption)
                    }
                    .pulseAction()
                    .controlSize(.small)
                    .buttonBorderShape(.capsule)
                    .padding(.horizontal, 16)
                }
            } else {
                Text(status).font(.caption.weight(.semibold))
                Button { model.selectedTab = 2 } label: {
                    Label(footer, systemImage: model.isCloudConnected ? "icloud" : "internaldrive")
                        .font(.caption2).foregroundStyle(.secondary)
                }.buttonStyle(.plain)
            }
        }
        .lineLimit(1).minimumScaleFactor(0.72)
        .alert(model.t("录音提示", "Recording"), isPresented: Binding(get: {
            model.errorMessage != nil
        }, set: { if !$0 { model.errorMessage = nil } })) {
            Button(model.t("知道了", "OK"), role: .cancel) { model.errorMessage = nil }
        } message: { Text(model.errorMessage ?? "") }
    }

    private var footer: String {
        if snap.monitoredSeconds > 0 {
            return snap.clipsFinalized > 0
                ? model.t("已保存 \(snap.clipsFinalized) 段 · \(time(snap.keptSeconds))", "\(snap.clipsFinalized) saved · \(time(snap.keptSeconds))")
                : model.t("未检测到足够人声", "No clear speech saved")
        }
        return model.isCloudConnected ? model.t("人声过滤 · iCloud", "Speech filter · iCloud") : model.t("人声过滤 · 本地保存", "Speech filter · Local")
    }

    private func time(_ seconds: Double) -> String {
        let n = Int(seconds)
        return n >= 3600 ? String(format: "%d:%02d:%02d", n/3600, n/60%60, n%60) : String(format: "%02d:%02d", n/60, n%60)
    }

    private func unlock() {
        WKInterfaceDevice.current().play(.click)
        model.isScreenLocked = false
    }
}

struct WatchTodosView: View {
    @EnvironmentObject private var model: WatchAppModel
    @State private var scope = 0
    private var state: WatchTodoSyncEngine.State { model.todoState }
    private var items: [WatchTodoItem] {
        switch scope {
        case 1: return state.openItems
        case 2: return state.mergedItems.filter { $0.isCompleted }
        default: return state.todayOrOverdueItems
        }
    }

    var body: some View {
        NavigationStack {
            List {
                if state.snapshot == nil {
                    SyncHelp()
                } else {
                    Button { scope = (scope + 1) % 3 } label: {
                        HStack {
                            Text([model.t("今天与逾期", "Due today"), model.t("未完成", "Open"), model.t("最近完成", "Recent done")][scope])
                            Spacer()
                            Text("\(items.count)").monospacedDigit()
                            Image(systemName: "chevron.up.chevron.down")
                        }
                        .font(.caption.weight(.semibold)).foregroundStyle(.cyan)
                    }.accessibilityHint(model.t("切换待办范围", "Change task filter"))
                    if model.isRefreshing && !model.isCloudConnected && state.pendingActions.isEmpty {
                        Text(model.t("正在更新 · 显示缓存", "Updating · Cached data"))
                            .font(.caption2).foregroundStyle(.secondary)
                    } else if !model.isCloudConnected || !state.pendingActions.isEmpty {
                        Text(state.pendingActions.isEmpty
                            ? model.t("离线 · 显示上次同步", "Offline · Last sync")
                            : model.t("\(state.pendingActions.count) 项待 Mac 确认", "\(state.pendingActions.count) awaiting Mac"))
                            .font(.caption2).foregroundStyle(.orange)
                    }
                    if let recent = state.mergedItems.first(where: { $0.id == model.lastToggledID && $0.isCompleted }) {
                        Button { model.toggleTodo(recent) } label: {
                            Label(model.t("撤销完成", "Undo completion"), systemImage: "arrow.uturn.backward")
                                .font(.caption).foregroundStyle(.teal)
                        }
                    }
                    if items.isEmpty {
                        if scope == 0 && !state.openItems.isEmpty {
                            Button(model.t("查看其余 \(state.openItems.count) 项", "Show all \(state.openItems.count) tasks")) { scope = 1 }
                        } else {
                            Text(scope == 2 ? model.t("暂无完成记录", "No recent completions") : model.t("暂无待办", "No open tasks")).font(.caption)
                        }
                    } else {
                        ForEach(items) { item in WatchTodoRow(item: item) }
                    }
                }
                if let synced = state.lastSyncedAt {
                    HStack {
                        Text(model.t("上次同步", "Last sync"))
                        Spacer()
                        Text(synced, style: .time)
                    }.font(.caption2).foregroundStyle(.secondary)
                }
            }
            .navigationTitle(model.t("待办", "Tasks"))
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { model.refreshAll() } label: {
                        Label(model.t("刷新", "Refresh"), systemImage: "arrow.clockwise")
                    }
                    .disabled(model.isRefreshing)
                }
            }
        }
    }
}

private struct WatchTodoRow: View {
    @EnvironmentObject private var model: WatchAppModel
    let item: WatchTodoItem

    var body: some View {
        HStack(spacing: 4) {
            Button { model.toggleTodo(item) } label: {
                Image(systemName: item.isCompleted ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 20))
                    .foregroundStyle(item.isCompleted ? Color.teal : (item.priority ? .orange : .secondary))
                    .frame(width: 32, height: 38).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(item.isCompleted ? model.t("重新打开", "Reopen") : model.t("标记完成", "Mark done"))
            NavigationLink {
                WatchTodoDetailView(id: item.id)
            } label: {
                VStack(alignment: .leading, spacing: 3) {
                    Text(item.title).font(.footnote.weight(.medium)).lineLimit(nil).fixedSize(horizontal: false, vertical: true).strikethrough(item.isCompleted)
                    if let due = item.dueAt {
                        Text(due.formatted(.dateTime.month().day().hour().minute()))
                            .font(.caption2).foregroundStyle(item.isOverdue() ? Color.red : .secondary)
                    }
                }
            }.buttonStyle(.plain)
        }
    }
}

private struct WatchTodoDetailView: View {
    @EnvironmentObject private var model: WatchAppModel
    @Environment(\.dismiss) private var dismiss
    let id: UUID
    var body: some View {
        ScrollView {
            if let item = model.todoState.mergedItems.first(where: { $0.id == id }) {
                VStack(alignment: .leading, spacing: 8) {
                    Text(item.title).font(.headline)
                    if let due = item.dueAt {
                        Label(due.formatted(.dateTime.month().day().hour().minute()), systemImage: "calendar").font(.caption)
                    }
                    if let source = item.sourceLabel, !source.isEmpty {
                        Label(source, systemImage: "tray").font(.caption2).foregroundStyle(.secondary)
                    }
                    Button(item.isCompleted ? model.t("标记未完成", "Reopen") : model.t("标记完成", "Mark done")) {
                        model.toggleTodo(item)
                        dismiss()
                    }.pulseAction(prominent: true).tint(.teal)
                }
            } else {
                Text(model.t("待办已更新，请返回列表。", "Task changed. Return to the list."))
            }
        }.navigationTitle(model.t("详情", "Details"))
    }
}

private struct SyncButton: View {
    @EnvironmentObject private var model: WatchAppModel
    var body: some View {
        Button { model.refreshAll() } label: {
            HStack {
                Label(model.isRefreshing ? model.t("刷新中", "Refreshing") : model.t("刷新", "Refresh"), systemImage: "arrow.clockwise")
                Spacer()
                if let synced = model.todoState.lastSyncedAt { Text(synced, style: .time).foregroundStyle(.secondary) }
            }.font(.caption)
        }.disabled(model.isRefreshing)
    }
}

private struct SyncHelp: View {
    @EnvironmentObject private var model: WatchAppModel
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(model.isCloudConnected ? model.t("等待 Mac 同步", "Waiting for Mac") : model.t("当前仅本地保存", "Local storage"),
                  systemImage: model.isCloudConnected ? "icloud" : "icloud.slash")
                .font(.caption.weight(.semibold)).foregroundStyle(.cyan)
            Text(model.isCloudConnected
                 ? model.t("在 Mac 的「连接器 → MemoraX Work · Apple Watch 同步」中点「立即同步待办」。", "On Mac, go to Connectors → MemoraX Work · Apple Watch Sync and sync tasks.")
                 : model.t("两端用同一账号开启 iCloud 云盘。连接后会自动重试。", "Enable iCloud Drive on both devices with the same account. Sync retries automatically."))
                .font(.caption2).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}

struct WatchClipsAndSettingsView: View {
    @EnvironmentObject private var model: WatchAppModel

    var body: some View {
        NavigationStack {
            List {
                NavigationLink { clips } label: {
                    Label(model.t("最近录音", "Recent clips"), systemImage: "waveform")
                }
                NavigationLink { sync } label: {
                    Label(model.t("同步状态", "Sync status"), systemImage: model.isCloudConnected ? "icloud" : "icloud.slash")
                }
                NavigationLink { filters } label: {
                    Label(model.t("人声过滤", "Speech filter"), systemImage: "slider.horizontal.3")
                }
            }
            .font(.footnote)
            .navigationTitle(model.t("设置", "Settings"))
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { model.showsGuide = true } label: {
                        Label(model.t("重看使用引导", "Replay guide"), systemImage: "questionmark")
                    }
                }
            }
        }
    }

    private var clips: some View {
        List {
            if model.recentClips.isEmpty {
                Text(model.t("录音时会过滤静音和短促噪声。检测到持续人声后才会保存片段。",
                             "Silence and brief noises are filtered. Clips are saved after sustained speech."))
                    .font(.caption).foregroundStyle(.secondary)
            }
            ForEach(model.recentClips) { clip in
                VStack(alignment: .leading, spacing: 3) {
                    Text(clip.startedAt.formatted(.dateTime.month().day().hour().minute())).font(.caption)
                    let status = clip.isUploadedToCloud ? model.t("已上传", "Uploaded")
                        : (clip.isUploadingToCloud ? model.t("上传中", "Uploading") : model.t("待上传", "Pending"))
                    Text(model.t("\(Int(clip.durationSec)) 秒 · \(status)", "\(Int(clip.durationSec))s · \(status)"))
                        .font(.caption2).foregroundStyle(.secondary)
                }
            }
        }.navigationTitle(model.t("最近录音", "Recent clips"))
    }

    private var sync: some View {
        List {
            if model.isCloudConnected && model.todoState.snapshot != nil {
                Label(model.t("iCloud 云盘可用", "iCloud available"), systemImage: "icloud").font(.caption)
            } else { SyncHelp() }
            SyncButton()
            Text(model.activeContainerID).font(.caption2).foregroundStyle(.secondary)
            let snap = model.recorderSnapshot
            if snap.interruptionCount + snap.routeChangeCount > 0 {
                Text(model.t("中断 \(snap.interruptionCount) · 路由变化 \(snap.routeChangeCount)", "Interruptions \(snap.interruptionCount) · Routes \(snap.routeChangeCount)")).font(.caption2)
            }
        }.navigationTitle(model.t("同步状态", "Sync"))
    }

    private var filters: some View {
        List {
            Picker(model.t("录音环境", "Environment"), selection: $model.config.sensitivity) {
                ForEach(WatchSpeechSensitivity.allCases, id: \.self) { level in
                    Text(model.isEnglish ? level.enLabel : level.zhLabel).tag(level)
                }
            }
            Picker(model.t("停顿后分段", "Split after pause"), selection: $model.config.clipCloseSilenceSeconds) {
                ForEach([15, 25, 40, 60], id: \.self) { n in Text("\(n)s").tag(Double(n)) }
            }
            Picker(model.t("单段上限", "Max clip"), selection: $model.config.maxClipDurationSeconds) {
                ForEach([5, 10, 15], id: \.self) { n in Text(model.t("\(n) 分钟", "\(n) min")).tag(Double(n*60)) }
            }
        }.navigationTitle(model.t("人声过滤", "Speech filter"))
    }
}
