import SwiftUI

/// Each surface resumes independently until completed or explicitly skipped.
enum TourSpace: String, CaseIterable {
    case connectors, jarvis, memory, work
    var steps: [TourStep] {
        switch self {
        case .connectors: [.available, .codex, .connect, .manual, .interval, .refresh, .connected]
        case .jarvis: [.chat, .todos, .addTodo, .scheduled, .request, .archive, .daily, .weekly, .dream, .settings]
        case .memory: [.memoryChat, .memoryEdit]
        case .work: [.workChat, .scope, .team, .board, .terminal, .desktop]
        }
    }
    func name(_ en: Bool) -> String {
        switch self {
        case .connectors: en ? "Connectors" : "连接器"
        case .jarvis: "Jarvis"
        case .memory: en ? "Memory" : "记忆"
        case .work: "Work"
        }
    }
}

enum TourStep: String, CaseIterable {
    case available, codex, connect, manual, interval, refresh, connected
    case chat, todos, addTodo, scheduled, request, archive, daily, weekly, dream, settings
    case memoryChat, memoryEdit, workChat, scope, team, board, terminal, desktop

    var space: TourSpace { TourSpace.allCases.first { $0.steps.contains(self) }! }
    var panel: Bool { space == .connectors && self != .available && self != .codex }
    var mode: DeskMode? {
        switch self {
        case .chat, .todos: .chat
        case .addTodo, .scheduled, .request, .archive: .tasks
        case .daily, .weekly: .review
        case .dream, .settings: .dream
        default: nil
        }
    }
    var fallback: TourStep? {
        switch self {
        case .scope, .board, .team, .terminal, .desktop: .workChat
        case .memoryEdit: .memoryChat
        case .connect, .refresh: .manual
        default: nil
        }
    }

    // Native segmented pickers are one accessibility container. Keep the ring
    // and the pointer on the relevant segment when the surrounding view resizes.
    func focusRect(_ bounds: CGRect) -> CGRect {
        let index: Int, count: Int
        switch self {
        case .available:
            let groups = ConnectorGroup.allCases
            guard let available = groups.firstIndex(of: .available) else { return bounds }
            (index,count) = (available,groups.count)
        case .scheduled: (index,count) = (3,4)
        case .manual: (index,count) = (0,2)
        case .interval: (index,count) = (1,2)
        case .workChat: (index,count) = (0,3)
        case .terminal: (index,count) = (1,3)
        case .desktop: (index,count) = (2,3)
        default: return bounds
        }
        let width=bounds.width / CGFloat(count)
        return CGRect(x:bounds.minX + CGFloat(index)*width,y:bounds.minY,width:width,height:bounds.height)
    }

    func copy(_ en: Bool) -> (String, String, String) {
        switch self {
        case .available:
            ("square.grid.2x2", en ? "Choose a source" : "从「可使用」开始",
             en ? "Available lists sources you can add. Follow along or just choose Next. The tour never connects an account for you." : "在这里找想要连接的应用。可以跟着操作，也可以只点下一步。指引不会替你连接。")
        case .codex:
            ("cursorarrow.click", en ? "Try Codex" : "以 Codex 为例",
             en ? "Select Codex to see which local conversations can sync. Next opens the same setup panel." : "点开 Codex，查看可同步的本机会话和接入说明。点下一步也能打开这个面板。")
        case .connect:
            ("link", en ? "Connect and sync" : "连接并同步",
             en ? "Check the source, then use this button and confirm to import the local Codex index. You can explore without connecting." : "核对来源后，点击这个按钮并确认，Jarvis 才会同步本机 Codex 会话索引。现在也可以先看设置。")
        case .manual:
            ("hand.tap", en ? "Sync on demand" : "按需同步",
             en ? "Choose On demand to control when new records are read. Use Sync now whenever you need a refresh." : "选「按需同步」后，由你决定何时更新。需要新记录时，点「立即同步」。")
        case .interval:
            ("clock.arrow.circlepath", en ? "Set a sync interval" : "定时自动更新",
             en ? "Choose Scheduled, then select an interval on the right. Your choice takes effect after connecting." : "选「定时同步」，再从右侧选择间隔。连接完成后，Jarvis 会按这个频率检查新记录。")
        case .refresh:
            ("arrow.clockwise", en ? "Refresh at any time" : "需要时立即更新",
             en ? "After connecting, use Sync now to fetch the latest records without changing your schedule." : "连接后，点「立即同步」就能获取新记录，不会改变定时同步的设置。")
        case .connected:
            ("checkmark.circle", en ? "Check the connection" : "怎样确认已连接",
             en ? "Look for a time next to Last successful sync and the Use in Jarvis switch at the top right. Click Done to close this panel." : "首次同步成功后，右上角会出现「用于 Jarvis」开关，标题下方会显示「最近成功同步」时间。点底部「完成」退出。")
        case .chat:
            ("bubble.left.and.text.bubble.right", en ? "Chat with Jarvis" : "和 Jarvis 聊聊",
             en ? "Click the input and ask “What needs my attention today?” Press Return to send. Jarvis uses the sources you allow." : "点输入框，试着问「我今天有哪些事需要跟进？」按回车发送，Jarvis 会结合已授权的资料回答。")
        case .todos:
            ("checkmark.circle", en ? "Find your to-dos" : "把事情放进待办",
             en ? "Open To-do to check deadlines and scheduled tasks. Next takes you there without sending anything." : "在「待办」里集中查看要做的事、截止日期和定时任务。下一步会带你过去。")
        case .addTodo:
            ("plus", en ? "Add a to-do" : "新建一条待办",
             en ? "Use + to enter a task, set a deadline and mark it important. You can edit it later." : "点右上角的加号，填写事项、截止时间和重要程度。之后还能在列表里修改。")
        case .scheduled:
            ("calendar.badge.clock", en ? "Scheduled tasks" : "管理定时任务",
             en ? "Open Scheduled to adjust the timing or pause a task. Jarvis notifies you when it finishes." : "打开「定时任务」，可以查看计划、编辑触发时间或暂停执行。任务完成时，Jarvis 会通知你。")
        case .request:
            ("paperplane", en ? "Ask Jarvis to schedule it" : "用一句话定好时间",
             en ? "Try “Every weekday at 9, tell me what’s due today.” Send it, check the proposed schedule and save it." : "试试输入「每个工作日早上 9 点，汇报今天要完成的工作」。按回车发送，核对时间再保存。")
        case .archive:
            ("checkmark.seal", en ? "Review completed work" : "核对自动归档",
             en ? "Review items Jarvis thinks are done. Confirm completion or keep an item open if it still needs work." : "这里列出 Jarvis 认为可能已经完成的事项。核对后可以确认完成，也可以选择「仍需跟进」。")
        case .daily:
            ("sun.horizon", en ? "Review a day" : "查看日报",
             en ? "In Review, choose a date and ask Jarvis for a daily report based on your activity and notes." : "在「复盘」选择日期，查看当天活动和手记。点「交给 Jarvis 复盘」可以生成这一天的日报。")
        case .weekly:
            ("calendar", en ? "Look back at the week" : "回看一周进展",
             en ? "Open Weekly reports to look back at your progress and find follow-ups from earlier weeks." : "点「周报历史」，按周回看已经生成的周报，了解项目进展和还需跟进的事项。")
        case .dream:
            ("moon.stars", en ? "Start Dreaming" : "开始整理记忆",
             en ? "Dreaming turns authorized activity into memories and to-dos. Start here, or open Inbox to review suggestions." : "Jarvis 会把已授权的活动整理成记忆和待办。准备好后点这里开始，在「消息」里可以看到主动建议。")
        case .settings:
            ("slider.horizontal.3", en ? "Choose when to organize" : "设置自动整理时间",
             en ? "Open Schedule & notifications to change the automatic interval, pause Dreaming or manage notifications." : "点「整理与通知」，设置自动整理间隔，查看下次运行时间，也可以暂停整理或调整通知。")
        case .memoryChat:
            ("sparkles", en ? "Ask about memory" : "和 Jarvis 一起检查记忆",
             en ? "Use the conversation above your cards to find related memories. Try “Which projects might be duplicates?”" : "在记忆卡片上方的对话区，试着问「哪些项目可能重复？」Jarvis 可以帮你找出有关联的记录。")
        case .memoryEdit:
            ("square.and.pencil", en ? "Refine your memories" : "让记忆更准确",
             en ? "Describe a correction or ask for a merge. Include a person or project so Jarvis can check the right records." : "说清人物或项目，再补充更正内容。例如「把展览项目的交付日期改到周五」。也可以让 Jarvis 帮你整理重复记录。")
        case .workChat:
            ("bubble.left", en ? "Work in chat" : "在 Work 里对话",
             en ? "Choose Chat to send requests, attach files or follow progress. Each tab keeps its own conversation." : "选择「聊天」，在输入框发送任务、引用文件或查看执行过程。每个标签页保留自己的会话。")
        case .scope:
            ("brain", en ? "Choose a memory scope" : "选择记忆范围",
             en ? "Use the memory menu under the chat input to choose work memories, selected sources or no memory. Private cards stay hidden." : "在聊天输入框下方点「记忆」，选择工作记忆、指定来源或不使用记忆。私密卡不会向 Work 开放。")
        case .board:
            ("rectangle.and.paperclip", en ? "Share a bulletin board" : "用公告板同步进展",
             en ? "Click the board below the chat box to share assignments. Agents in the group can post progress, decisions and blockers so others know what to do next." : "点输入框下方的公告板，写下分工。组内多个智能体可以在这里同步进展、记录结论和待解决的问题，其他成员查看后就能接着做。")
        case .team:
            ("person.2", en ? "Link multiple agents" : "让多个智能体协作",
             en ? "Open Multi-agent below the input and link trusted sessions. Members can exchange messages and coordinate their work." : "在聊天输入框下方打开「多智能体」，选择信任的会话加入协作组。成员可以互发消息、查看进展。")
        case .terminal:
            ("terminal", en ? "Use the terminal" : "切换到终端",
             en ? "Choose Terminal to use the command line and inspect output in the current workspace." : "选「终端」，可以在当前工作目录使用命令行，查看输出。需要继续对话时切回「聊天」。")
        case .desktop:
            ("macwindow", en ? "Connect a desktop client" : "连接 Desktop",
             en ? "Choose Desktop to select a supported client and session. Some apps require a permission prompt or switching to their window." : "选 Desktop，再选择支持的客户端和会话。受第三方软件限制，连接时可能弹出授权窗口，或切换到对应软件。")
        }
    }
}

@MainActor final class TourFlow: ObservableObject {
    @Published private(set) var step: TourStep?
    #if JARVIS_MEMORY_TEST
    var placementProbe: ((TourStep, CGRect, CGRect) -> Void)?
    #endif
    private let defaults: UserDefaults
    init(defaults: UserDefaults) { self.defaults = defaults }
    private func key(_ space: TourSpace) -> String { "jarvis.tour.\(space.rawValue).v1" }
    // Keep the original preference keys. Build 62's "shown" never proved that
    // the user completed the guide, so it resumes at the first step.
    func ended(_ space:TourSpace) -> Bool {
        let value = defaults.string(forKey:key(space))
        return value == "finished" || value == "skipped"
    }
    func pending(_ space:TourSpace) -> TourStep? {
        guard !ended(space), let value = defaults.string(forKey:key(space)) else { return nil }
        return space.steps.first { $0.rawValue == value } ?? space.steps.first
    }
    func needsConnectorTour(_ items:[ConnectorInfo], refreshed:Bool, scanning:Bool) -> Bool {
        refreshed && !scanning && !ended(.connectors) && items.contains { $0.id == "codex" } &&
            (pending(.connectors) != nil || !items.contains { $0.id != "jarvis" && $0.connected })
    }
    @discardableResult
    func begin(_ space: TourSpace) -> TourStep? {
        guard step == nil, !ended(space) else { return nil }
        step = pending(space) ?? space.steps.first
        return step
    }
    func displayed(_ value: TourStep) {
        guard step == value, !ended(value.space) else { return }
        defaults.set(value.rawValue,forKey:key(value.space))
    }
    func move(_ next: TourStep) {
        guard step?.space == next.space else { return }
        // Persist the destination on the click, even if macOS quits the app
        // before the destination window has been mounted.
        defaults.set(next.rawValue,forKey:key(next.space))
        step = next
    }
    func advance(from current: TourStep, in app: JarvisStore, navigate: (TourStep) -> Void) {
        guard current == step else { return }
        let steps = current.space.steps
        guard let i = steps.firstIndex(of:current), i+1 < steps.count else {end(skipped:false);return}
        let newStep = steps[i+1]
        move(newStep)
        if let mode = newStep.mode { app.mode=mode }
        navigate(newStep)
    }
    func end(skipped: Bool) {
        guard let step, skipped || step == step.space.steps.last else { return }
        defaults.set(skipped ? "skipped":"finished", forKey:key(step.space))
        self.step = nil
    }
    func leave(_ space: TourSpace) {
        if step?.space == space { step = nil }
    }
}

// A preference reader forces SwiftUI to walk lazy rows even when no writer is
// active. Instead, only the current target and its fallback report geometry.
// Each window/sheet owns its coordinate space. Only the tip observes changes.
@MainActor private final class TourAnchors: ObservableObject {
    struct Target: Equatable {
        let step: TourStep
        let owner: UUID
        let primary: Bool
        let frame: CGRect
    }
    @Published private var targets: [Target] = []

    func update(_ target: Target) {
        if let index = targets.firstIndex(where: { $0.owner == target.owner }) {
            if targets[index] != target { targets[index] = target }
        } else {
            targets.append(target)
        }
    }
    func remove(_ owner: UUID) {
        if let i = targets.firstIndex(where: { $0.owner == owner }) { targets.remove(at: i) }
    }
    func frame(for step: TourStep, in bounds: CGRect) -> CGRect? {
        // During a crossfade the departing control may still report geometry.
        // Prefer the newest mounted primary and ignore offscreen/empty targets.
        var fallback: CGRect?
        for item in targets.reversed() where item.step == step {
            let frame = step.focusRect(item.frame).intersection(bounds)
            guard frame.width > 8, frame.height > 8 else { continue }
            if item.primary { return frame }
            if fallback == nil { fallback = frame }
        }
        return fallback
    }
}

private struct TourCapture {
    let step: TourStep
    let anchors: TourAnchors
}
private struct TourCaptureKey: EnvironmentKey {
    static let defaultValue: TourCapture? = nil
}

private struct TourMeasuredTarget: View {
    let capture: TourCapture
    let primary: Bool
    @State private var owner = UUID()
    var body: some View {
        let space = ObjectIdentifier(capture.anchors)
        Color.clear.allowsHitTesting(false).accessibilityHidden(true)
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(space)) } action: { frame in
                capture.anchors.update(.init(step: capture.step, owner: owner, primary: primary, frame: frame))
            }
            .onDisappear { capture.anchors.remove(owner) }
    }
}

private struct TourAnchorWriter: View {
    @Environment(\.tourCapture) var capture
    let targets: [TourStep]
    var body: some View {
        if let capture, targets.contains(capture.step) || capture.step.fallback.map(targets.contains) == true {
            TourMeasuredTarget(capture: capture, primary: targets.contains(capture.step))
                .id(capture.step)
        }
    }
}
private extension EnvironmentValues {
    var tourCapture: TourCapture? {
        get { self[TourCaptureKey.self] }
        set { self[TourCaptureKey.self] = newValue }
    }
}

extension View {
    func tourTarget(_ targets: TourStep..., when enabled: Bool = true) -> some View {
        overlay { if enabled { TourAnchorWriter(targets: targets) } }
    }
}


struct TourPlacement {
    var card: CGRect
    var above: Bool
    var pointerX: CGFloat
    static func layout(in size: CGSize, target: CGRect, measured: CGSize, step: TourStep) -> Self {
        let inset: CGFloat = 14
        // Keep the text entry and the row of controls next to it reachable.
        let extra: CGFloat
        switch step {
        case .request, .archive: extra = 45
        case .scope, .board: extra = 78
        case .team: extra = 104
        case .available: extra = size.width < 880 ? 40 : 0
        case .memoryChat: extra = 50
        default: extra = 0
        }
        let gap: CGFloat = 18 + extra
        let fitsBelow = size.height - target.maxY >= measured.height + gap + inset
        let above = !fitsBelow && target.minY > size.height - target.maxY
        let top = above ? target.minY - gap - measured.height : target.maxY + gap
        let left = min(max(inset,target.midX - measured.width/2),size.width - measured.width - inset)
        let card = CGRect(x:left,y:min(max(inset,top),size.height-inset-measured.height),
                          width:measured.width,height:measured.height)
        return Self(card:card,above:above,pointerX:min(max(card.minX+22,target.midX),card.maxX-22))
    }
}

private struct TourTip: View {
    @EnvironmentObject var app: JarvisStore
    @ObservedObject private var hub = ConnectorHub.shared
    @Environment(\.colorScheme) var scheme
    @Environment(\.accessibilityReduceTransparency) var opaque
    @Environment(\.accessibilityReduceMotion) var reduced
    let step: TourStep
    let target: CGRect
    let size: CGSize
    let advance: () -> Void
    @State private var measured: CGSize = .zero
    private var steps: [TourStep] { step.space.steps }
    private var number: Int { (steps.firstIndex(of:step) ?? 0) + 1 }
    private var tint: Color { scheme == .dark ? Color(red:0.61,green:0.69,blue:1) : .indigo }
    private var words: (String,String,String) {
        let en = app.english
        let copy = step.copy(en)
        guard step.panel, let item = hub.items.first(where: { $0.id == "codex" }) else { return copy }
        if step == .connected, item.connected, item.lastSync != nil {
            let problem = item.issue || item.backgroundFailure != nil || item.readFailure != nil
            if problem {
                return (copy.0, en ? "Check the latest sync" : "检查最近一次同步",
                    en ? "The time below the title shows a previous successful sync. Check the warning before retrying. Click Done to close." :
                    "标题下方是上次成功同步的时间。请先查看异常提示，再决定是否重试。点「完成」退出。")
            }
            return (copy.0,en ? "Codex is connected" : "Codex 已连接",
                en ? "Last successful sync shows the time of the last import. Use in Jarvis at the top right controls whether this source is used. Click Done to exit." :
                "「最近成功同步」显示上次同步成功的时间。右上角的「用于 Jarvis」开关决定是否使用这个来源。点「完成」退出。")
        }
        if (step == .connect || step == .refresh) && (!item.selected || item.paused || hub.busyID == "codex") {
            if hub.busyID == "codex" {
                return ("arrow.clockwise",en ? "Sync in progress" : "正在同步",
                    en ? "You can continue the tour while Codex syncs. Check Last successful sync when it finishes." :
                    "同步过程中可以继续看指引。结束后查看「最近成功同步」时间。")
            }
            return ("pause.circle",en ? "Sync is off" : "当前未启用同步",
                en ? "Resume syncing and turn on Use in Jarvis to refresh Codex. You can finish the tour without changing this setting." :
                "恢复同步并打开「用于 Jarvis」后可再次更新。也可以保持当前设置，继续指引。")
        }
        if step == .connect && item.connected {
            return (copy.0, en ? "Already connected" : "已完成连接",
                en ? "Codex has synced before. You can review sync settings without connecting again." :
                "Codex 已有同步记录，无需重复连接。接下来可以查看同步设置。")
        }
        return copy
    }
    private var card: some View {
        let words = self.words
        let shape = RoundedRectangle(cornerRadius:19,style:.continuous)
        return VStack(alignment:.leading,spacing:11) {
            HStack(spacing:8) {
                Text(step.space.name(app.english)).font(.system(size:11,weight:.semibold))
                HStack(spacing:3) {
                    ForEach(steps.indices,id:\.self) { index in
                        Capsule().fill(index < number ? tint : Color.secondary.opacity(0.20))
                            .frame(width:index == number-1 ? 18:7,height:4)
                    }
                }.accessibilityHidden(true)
                Spacer(minLength:0)
                Text("\(number) / \(steps.count)").font(.system(size:11,weight:.medium,design:.rounded)).monospacedDigit()
            }.foregroundStyle(.secondary)
            HStack(spacing:8) {
                Image(systemName:words.0).font(.system(size:14,weight:.semibold)).foregroundStyle(tint)
                    .frame(width:27,height:27).background(tint.opacity(0.12),in:RoundedRectangle(cornerRadius:9))
                Text(words.1).font(.system(size:16,weight:.semibold)).fixedSize(horizontal:false,vertical:true)
            }
            Text(words.2).font(.system(size:13)).lineSpacing(3)
                .fixedSize(horizontal:false,vertical:true).foregroundStyle(.primary.opacity(0.86))
            HStack {
                Button(app.t("跳过指引","Skip tour")) { app.tour.end(skipped:true) }
                    .buttonStyle(.plain).foregroundStyle(.primary.opacity(0.72)).accessibilityIdentifier("tour.skip")
                Spacer()
                Button(action:advance) {
                    HStack(spacing:5) {
                        Text(number == steps.count ? app.t("完成","Done") : app.t("下一步","Next"))
                        Image(systemName:number == steps.count ? "checkmark":"arrow.right").font(.caption.bold())
                    }.font(.system(size:12,weight:.semibold)).foregroundStyle(.white)
                    .padding(.horizontal,15).frame(height:29)
                    .background(Color(red:0.29,green:0.37,blue:0.85),in:Capsule()).contentShape(Capsule())
                }.buttonStyle(.plain).accessibilityIdentifier("tour.next")
            }.padding(.top,2)
        }.padding(17).frame(width:min(320,max(220,size.width-32)))
            .background(.regularMaterial,in:shape)
            .background(shape.fill(Color(nsColor:.windowBackgroundColor).opacity(opaque ? 1:0.83)))
            .overlay(shape.stroke(.primary.opacity(0.13),lineWidth:0.75))
            .shadow(color:.black.opacity(scheme == .dark ? 0.30:0.14),radius:15,y:6)
            .accessibilityElement(children:.contain)
            .accessibilityIdentifier("tour."+step.rawValue)
            .onGeometryChange(for:CGSize.self) { $0.size } action: { measured = $0 }
    }
    var body: some View {
        let place = TourPlacement.layout(in:size,target:target,measured:measured,step:step)
        let ready = measured.height > 0 && !place.card.intersects(target)
        ZStack(alignment:.topLeading) {
            RoundedRectangle(cornerRadius:min(15,target.height/2+4),style:.continuous)
                .stroke(tint,lineWidth:2)
                .shadow(color:tint.opacity(0.5),radius:4)
                .frame(width:target.width+8,height:target.height+8)
                .position(x:target.midX,y:target.midY)
                .allowsHitTesting(false).accessibilityHidden(true)
            let lineEnd = place.above ? target.minY-4 : target.maxY+4
            let lineStart = place.above ? place.card.maxY : place.card.minY
            Capsule().fill(tint.opacity(0.65)).frame(width:1.5,height:min(14,abs(lineEnd-lineStart)))
                .position(x:place.pointerX,y:place.above ? lineEnd-7:lineEnd+7)
                .allowsHitTesting(false).accessibilityHidden(true)
            card.position(x:place.card.midX,y:place.card.midY)
        }.frame(width:size.width,height:size.height,alignment:.topLeading)
            .opacity(ready ? 1:0).allowsHitTesting(ready)
            .animation(reduced ? nil : .easeOut(duration:0.16), value:ready)
            .onChange(of:ready,initial:true) { _,shown in
                if shown {
                    app.tour.displayed(step)
                    #if JARVIS_MEMORY_TEST
                    app.tour.placementProbe?(step,target,place.card)
                    #endif
                }
            }
            #if JARVIS_MEMORY_TEST
            .onChange(of:target) { _,rect in
                if ready { app.tour.placementProbe?(step,rect,place.card) }
            }
            #endif
    }
}

private struct TourOverlay: View {
    @ObservedObject var anchors: TourAnchors
    let step: TourStep
    let advance: () -> Void
    var body: some View {
        GeometryReader { proxy in
            if let rect = anchors.frame(for: step, in: CGRect(origin: .zero, size: proxy.size)) {
                TourTip(step: step, target: rect, size: proxy.size, advance: advance)
            }
        }
    }
}

struct TourLayer: ViewModifier {
    @ObservedObject var app: JarvisStore
    @ObservedObject var tour: TourFlow
    @State private var anchors = TourAnchors()
    let space: TourSpace?
    let ready: Bool
    let inPanel: Bool
    let navigate: (TourStep) -> Void
    let finishPanel: () -> Void

    init(_ app: JarvisStore, space: TourSpace?, ready: Bool = true, inPanel: Bool = false,
         finishPanel: @escaping () -> Void = {}, navigate: @escaping (TourStep) -> Void = { _ in }) {
        self.app=app
        self.tour=app.tour
        self.space=space
        self.ready=ready
        self.inPanel=inPanel
        self.navigate=navigate
        self.finishPanel=finishPanel
    }

    private var available: Bool {
        !app.firstRunning && app.firstPanel == nil && !app.firstReady && !app.showSettings &&
            !app.showSearch && !app.showLogin && app.editTodo == nil && app.dreamMessageID == nil &&
            !app.storageProblem && app.weeklyPopup == nil
    }
    func body(content:Content) -> some View {
        let eligible = available && ready && !inPanel && (space != .jarvis || app.mode == .chat || tour.pending(.jarvis)?.mode == app.mode)
        let capture: TourCapture? = tour.step.flatMap { step in
            guard available, step.space == space, step.panel == inPanel,
                  step.mode == nil || step.mode == app.mode else { return nil }
            return TourCapture(step: step, anchors: anchors)
        }
        // Never conditionally wrap content. Changing steps must preserve focus,
        // drafts, scroll positions and the underlying view's lifecycle.
        return content.environment(\.tourCapture, capture)
        .coordinateSpace(name: ObjectIdentifier(anchors))
        .overlay {
            if let step = capture?.step {
                TourOverlay(anchors: anchors, step: step) {
                    guard tour.step == step else {return}
                    tour.advance(from:step,in:app,navigate:navigate)
                    if step == .connected { finishPanel() }
                }.id(step)
            }
        }
        .task(id:eligible ? space:nil) {
            guard let space,eligible else {return}
            // Let a sheet dismiss and the destination finish laying out first.
            do {try await Task.sleep(for:.milliseconds(360))} catch {return}
            guard !Task.isCancelled, let resumed = tour.begin(space) else {return}
            if let mode = resumed.mode {app.mode = mode}
            if resumed.panel {navigate(resumed)}
        }
        .onChange(of:space) { old,_ in if let old,!inPanel {tour.leave(old)} }
        .onDisappear { if let space,!inPanel {tour.leave(space)} }
        .onChange(of:app.mode) { _,mode in
            guard space == .jarvis,let step=tour.step,step.space == .jarvis,mode != step.mode else{return}
            // A manual tab change must never jump over unfinished steps.
            let steps = TourSpace.jarvis.steps
            if let index = steps.firstIndex(of:step), index+1 < steps.count, steps[index+1].mode == mode {
                tour.move(steps[index+1])
            } // Otherwise hide until the user comes back to the pending step.
        }
    }
}

extension JarvisStore {
    var tourSpace: TourSpace? {
        switch section {
        case .jarvis: .jarvis
        case .memory: memoryCategory == nil && memoryShortcut == nil ? .memory : nil
        case .work: .work
        case .materials: nil
        case .connectors: nil // The connector list and its sheet have separate coordinate spaces.
        }
    }
}

