import SwiftUI

struct TourTarget: PreferenceKey {
    static var defaultValue: [Int: Anchor<CGRect>] = [:]
    static func reduce(value: inout [Int: Anchor<CGRect>], nextValue: () -> [Int: Anchor<CGRect>]) {
        value.merge(nextValue()) { _, new in new }
    }
}
extension View {
    func tourTarget(_ step: Int) -> some View {
        // The composer contains the voice button. Preserve the child's more precise anchor.
        transformAnchorPreference(key: TourTarget.self, value: .bounds) { anchors, bounds in
            anchors[step] = bounds
        }
    }
}
enum TourArea: String, CaseIterable, Identifiable {
    case chat, tasks, review, dream, work, memory, settings
    var id: String { rawValue }
    var steps: [Int] {
        switch self {
        case .chat: [0, 1]
        case .tasks: [2]
        case .review: [3]
        case .dream: [4]
        case .work: [5, 8]
        case .memory: [6, 9]
        case .settings: [7]
        }
    }
    var tab: AppTab { AppTab(rawValue: rawValue) ?? .jarvis }
    var mode: DeskMode? { DeskMode(rawValue: rawValue) }
    var icon: String { mode?.icon ?? tab.icon }
    func name(_ en: Bool) -> String { mode?.name(en) ?? tab.name(en) }
    static func area(_ step: Int) -> Self? { allCases.first { $0.steps.contains(step) } }
}

// One short lesson per surface. Only explicit user navigation offers a new lesson.
// Push links, reconnects and opening a detail should never start one.
extension MobileAppStore {
    func visit(_ destination: AppTab, mode: DeskMode? = nil) {
        tab = destination
        if let mode { desk = mode }
        guard let area = TourArea(rawValue: tab == .jarvis ? desk.rawValue : tab.rawValue),
            autoHints, panel == nil, onboarding == nil, !learned.contains(area), tour == nil
        else { return }
        showTour(area.steps[0])
    }
    func showTour(_ step: Int) {
        guard let area = TourArea.area(step) else { finishLesson(); return }
        panel = nil
        tour = step
        tab = area.tab
        if let mode = area.mode { desk = mode }
        saveHints()
    }
    func finishLesson(skipAll: Bool = false) {
        if let tour, let area = TourArea.area(tour) { learned.insert(area) }
        if skipAll { autoHints = false }
        tour = nil
        saveHints()
    }
    func setHints(_ enabled: Bool) {
        autoHints = enabled
        if enabled { learned = [] }
        saveHints()
    }
    func saveHints() {
        guard !demo else { return }
        let prefs = UserDefaults.standard
        prefs.set(autoHints, forKey: "hints.enabled")
        prefs.set(learned.map(\.rawValue), forKey: "hints.completed")
        prefs.set(tour ?? -1, forKey: "tour")
    }
    func loadHints() {
        let prefs = UserDefaults.standard
        // A completed or skipped legacy eight-step tour already covered all areas.
        autoHints = prefs.object(forKey: "hints.enabled") as? Bool ?? ((prefs.object(forKey: "tour") as? Int) != -1)
        learned = Set((prefs.stringArray(forKey: "hints.completed") ?? []).compactMap(TourArea.init))
    }
}

struct TourLibrary: View {
    @Environment(MobileAppStore.self) private var app
    var body: some View {
        VStack {
            SheetHeader(app.t("新手指引", "First-use tips"))
            ScrollPage {
                VStack(alignment: .leading, spacing: 6) {
                    Toggle(app.t("首次进入时提示", "Show tips on first visit"),
                           isOn: Binding(get: { app.autoHints }, set: { app.setHints($0) }))
                    Text(app.t("重新开启会重置学习进度。也可以单独重看下面任一页。", "Turning tips back on resets progress. Replay any topic below."))
                        .font(.footnote).foregroundStyle(.secondary)
                }.tile()
                VStack(spacing: 4) {
                    ForEach(TourArea.allCases) { area in
                        Button {
                            app.showTour(area.steps[0])
                        } label: {
                            HStack(spacing: 12) {
                                BriefingGlyph(symbol: area.icon, color: app.accent)
                                Text(area.name(app.english))
                                Spacer()
                                if app.learned.contains(area) {
                                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.teal)
                                        .accessibilityLabel(app.t("已看过", "Viewed"))
                                }
                                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                            }.frame(minHeight: 48).contentShape(Rectangle())
                        }.buttonStyle(.plain).accessibilityIdentifier("tour.replay." + area.id)
                        if area != .settings { Divider().padding(.leading, 43) }
                    }
                }.tile()
            }
        }
    }
}

struct FirstUseTourOverlay: View {
    @Environment(MobileAppStore.self) private var app
    @Environment(\.accessibilityReduceMotion) private var reduce
    let step: Int
    let targets: [Int: Anchor<CGRect>]
    private var area: TourArea { TourArea.area(step) ?? .chat }
    private var index: Int { area.steps.firstIndex(of: step) ?? 0 }
    private var last: Bool { area.steps.last == step }
    private var words: (String, String, String) {
        let t = app.t
        switch step {
        case 0:
            return (
                "bubble.left.and.text.bubble.right", t("和 Jarvis 聊聊", "Chat with Jarvis"),
                t(
                    "试着问「今天有哪些事要跟进？」也可以点输入框下方的推荐问题。",
                    "Ask “What needs my attention today?” or tap a suggestion below the message field.")
            )
        case 1:
            return (
                "waveform", t("随时开口", "Start talking"),
                t(
                    "对话空闲且输入框为空时，点波形开始语音。说话或点手掌就能打断回答。",
                    "When the chat is idle and the field is empty, tap the waveform. Speak or tap the hand to interrupt.")
            )
        case 2:
            return (
                "checkmark.circle", t("记下一件事", "Add a to-do"),
                t(
                    "输入事项后按回车。点小旗标记重点，点事项设置截止时间。",
                    "Type and press Return. Flag a priority or tap a task for its due date.")
            )
        case 3:
            return (
                "sun.horizon", t("回看一天的进展", "Review your day"),
                t("切换日期，查看活动分布、已完成待办和周报。", "Pick a date for activity, completed to-dos and reports.")
            )
        case 4:
            return (
                "moon.stars", t("整理记忆", "Start Dreaming"),
                t(
                    "让电脑整理已授权的活动，再逐一决定是否采纳建议。",
                    "Ask your Mac to organize recent activity. You decide which suggestions to accept.")
            )
        case 5:
            return (
                "terminal", t("把工作交给 Mac", "Start Work"),
                t(
                    "选择智能体、文件夹和权限。遇到提问或审批，可以直接在手机回复。",
                    "Choose an agent, folder and permissions. Answer questions and approvals here.")
            )
        case 6:
            return (
                "square.stack.3d.up", t("管理五类记忆", "Manage memory"),
                t(
                    "输入关键词，或点分类查看卡片。再点一次底部「记忆」可清空搜索并返回总览。",
                    "Browse by category or search. Tap the selected Memory tab again to clear search and return to the overview.")
            )
        case 8:
            return ("hand.raised", t("优先处理待确认", "Review requests first"),
                    t("点「待确认」筛选需要回复的任务。打开任务，先看上下文，再决定是否允许。",
                      "Filter by Needs input. Open a task and review the details before granting access."))
        case 9:
            return ("plus", t("记下新信息", "Add a memory"),
                    t("点加号新建记忆，也可以打开卡片修改内容。",
                      "Use + to add a memory, or open an existing card to edit it."))
        default:
            return (
                "gearshape", t("管理连接", "Manage connections"),
                t(
                    "在这里切换电脑、配置中继和通知。操作指南与指引回放也在设置中。",
                    "Switch Mac, configure relay and notifications, or replay the tour from Settings.")
            )
        }
    }
    var body: some View {
        GeometryReader { geo in
            let target = step == 1 ? (targets[1] ?? targets[0]) : targets[step]
            let rect = target.map { geo[$0] } ?? .zero
            let bounds = rect.insetBy(dx: -4, dy: -4)
            let radius = min(24, bounds.height / 2)
            ZStack {
                // Consume outside taps so a tap intended to dismiss cannot run the highlighted action.
                Color.clear.contentShape(Rectangle()).onTapGesture { app.finishLesson() }.accessibilityHidden(true)
                Rectangle().fill(.black.opacity(0.27)).ignoresSafeArea()
                    .overlay {
                        RoundedRectangle(cornerRadius: radius).frame(width: bounds.width, height: bounds.height).opacity(rect.isEmpty ? 0 : 1)
                            .position(x: bounds.midX, y: bounds.midY).blendMode(.destinationOut)
                    }
                    .compositingGroup().allowsHitTesting(false)
                RoundedRectangle(cornerRadius: radius).stroke(app.accent, lineWidth: 2).opacity(rect.isEmpty ? 0 : 1)
                    .frame(width: bounds.width, height: bounds.height)
                    .position(x: bounds.midX, y: bounds.midY).allowsHitTesting(false)
                let above = bounds.midY > geo.size.height / 2
                VStack(spacing: 0) {
                    if above { Spacer(minLength: 0) }
                    ViewThatFits(in: .vertical) {
                        card.fixedSize(horizontal: false, vertical: true)
                        ScrollView { card }
                    }
                    if !above { Spacer(minLength: 0) }
                }.frame(maxWidth: 360)
                    .padding(.horizontal, 17)
                    .padding(.top, above ? 0 : max(0, min(bounds.maxY + 18, geo.size.height - 260)))
                    .padding(
                        .bottom, above ? max(0, min(geo.size.height - bounds.minY + 18, geo.size.height - 260)) : 0)
            }.animation(reduce ? nil : .glide, value: step)
        }
    }
    private var card: some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack(spacing: 6) {
                Text(area.name(app.english)).font(.caption.weight(.semibold))
                if area.steps.count > 1 {
                    ForEach(area.steps.indices, id: \.self) { i in
                        Capsule().fill(i <= index ? app.accent : Color.secondary.opacity(0.20))
                            .frame(width: i == index ? 18 : 7, height: 4)
                    }
                }
                Spacer()
                if area.steps.count > 1 { Text("\(index + 1) / \(area.steps.count)").monospacedDigit() }
            }.font(.caption).foregroundStyle(.secondary)
            HStack {
                BriefingGlyph(symbol: words.0, color: .indigo)
                Text(words.1).font(.headline)
            }
            Text(words.2).font(.subheadline).lineSpacing(4).fixedSize(horizontal: false, vertical: true)
            HStack {
                if app.autoHints {
                    Button(app.t("关闭所有提示", "Turn off tips")) { app.finishLesson(skipAll: true) }
                        .hitArea().foregroundStyle(.secondary).accessibilityIdentifier("tour.skip")
                }
                Spacer()
                if index > 0 { GlyphButton("chevron.left", app.t("上一步", "Back")) { app.showTour(area.steps[index - 1]) } }
                Button {
                    if last { app.finishLesson() } else { app.showTour(area.steps[index + 1]) }
                } label: {
                    Label(last ? app.t("知道了", "Got it") : app.t("下一步", "Next"),
                          systemImage: last ? "checkmark" : "arrow.forward")
                }.actionStyle(last ? .approve : .standard).accessibilityIdentifier("tour.next")
            }.font(.subheadline)
        }.padding(18).background(Color.card, in: .rect(cornerRadius: 24)).glass(24)
            .accessibilityAddTraits(.isModal).accessibilityAction(.escape) { app.finishLesson() }
    }
}
