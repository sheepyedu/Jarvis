import SwiftUI

/// A queued card belongs to a concrete tab + destination. It never inherits a later permission change.
struct WorkFollowUp: Identifiable {
    let id = UUID()
    let address: UUID
    let provider: WorkAgent
    let directory: URL
    let memoryScope: WorkMemoryScope
    let access: WorkAccess
    let options: WorkOptions
    var text: String
    let files: [URL]
    let english: Bool
    // Keep an immutable ownership tuple and a stable message ID until provider hand-off.
    var guiding: Bool = false
    var unconfirmed: Bool = false
}

extension WorkSession {
    var canSteer: Bool {
        active && incomingGrant == nil && peerTurn == nil && !followUps.contains(where: \.guiding)
            && live?.canGuide == true
    }
    @discardableResult func enqueue(_ text: String, english: Bool) -> Bool {
        guard let folder, !text.isEmpty, text.utf8.count <= 512000, followUps.count < 24 else { return false }
        if let issue = imageInputIssue(files,english:english) { error=issue; return false }
        let card = WorkFollowUp(
            address: address, provider: agent, directory: folder, memoryScope: memoryScope, access: access, options: options, text: text,
            files: files, english: english)
        followUps.append(card)
        files = []
        return true
    }
    private func eligible(_ item: WorkFollowUp) -> Bool {
        item.address == address && item.memoryScope == memoryScope && item.directory == folder
            && item.access == access && item.provider == agent && item.options == options
    }

    func nextCard() {
        guard !active, !queuePaused, let item = followUps.first, !followUps.contains(where: \.guiding) else { return }
        guard !item.unconfirmed else { queuePaused = true; return }
        sendCard(item.id)
    }

    func sendCard(_ id: UUID) {
        guard !active, !followUps.contains(where: \.guiding),
              let index = followUps.firstIndex(where: { $0.id == id }) else { return }
        let item = followUps[index]
        guard eligible(item) else {
            queuePaused = true
            error = item.english
                ? "Destination changed. Edit the queued message before sending." : "执行设置已变化，请编辑排队消息后重新发送。"
            return
        }
        followUps.remove(at: index)
        if !submit(item.text, english: item.english, attachments: item.files) {
            followUps.insert(item, at: index)
            queuePaused = true
        } else if followUps.isEmpty { queuePaused = false }
    }

    @discardableResult func moveCard(_ id: UUID, to destination: UUID) -> Bool {
        guard id != destination, !followUps.contains(where: \.guiding),
              let from = followUps.firstIndex(where: { $0.id == id }),
              let to = followUps.firstIndex(where: { $0.id == destination }) else { return false }
        var ordered = followUps
        ordered.insert(ordered.remove(at: from), at: to)
        followUps = ordered
        return true
    }

    func reviseCard(_ id: UUID, text: String) -> Bool {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, text.utf8.count <= 512000,
              let index = followUps.firstIndex(where: { $0.id == id && !$0.guiding }), eligible(followUps[index])
        else { return false }
        followUps[index].text = text
        followUps[index].unconfirmed = false
        return true
    }
    func discardCard(_ card: WorkFollowUp, keepFiles: Bool = false) {
        guard followUps.contains(where: { $0.id == card.id && !$0.guiding }) else { return }
        followUps.removeAll { $0.id == card.id }
        if !keepFiles {
            for url in card.files where !files.contains(url) && !followUps.contains(where: { $0.files.contains(url) })
            {
                if temporaryFiles.remove(url) != nil { try? FileManager.default.removeItem(at: url) }
            }
        }
        if followUps.isEmpty { queuePaused = false }
    }
    @discardableResult func steer(_ text: String) -> Bool {
        guard let folder, files.isEmpty, followUps.count < 24 else { return false }
        let item = WorkFollowUp(address: address, provider: agent, directory: folder, memoryScope: memoryScope,
                                access: access, options: options, text: text, files: [],
                                english: memoryApp?.english ?? JarvisLanguage.english)
        followUps.insert(item, at: 0)
        if steerCard(item.id) { return true }
        discardCard(item)
        return false
    }

    @discardableResult func steerCard(_ id: UUID) -> Bool {
        guard let driver = live, canSteer, let index = followUps.firstIndex(where: { $0.id == id }),
              eligible(followUps[index]), followUps[index].files.isEmpty else { return false }
        let text = followUps[index].text
        guard !text.isEmpty, text.utf8.count <= 32000,
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        let turn = runID
        followUps[index].guiding = true
        let started = driver.guide(text) { [weak self] accepted in
            Task { @MainActor in self?.finishSteer(id, turn: turn, acknowledged: accepted) }
        }
        if !started { followUps[index].guiding = false }
        return started
    }

    /// As in Orca's queue hand-off, only confirmation from this exact turn consumes the card.
    func finishSteer(_ id: UUID, turn: UUID, acknowledged: Bool?) {
        guard let index = followUps.firstIndex(where: { $0.id == id && $0.guiding }) else { return }
        let item = followUps[index]
        if acknowledged == true && runID == turn {
            followUps.remove(at: index)
            output.append("↳ " + item.text)
            let position = !active && lines.last?.mine == false ? lines.count - 1 : lines.count
            lines.insert(WorkLine(id: item.id, mine: true, text: item.text), at: position)
            if followUps.isEmpty { queuePaused = false }
            if !active { nextCard() }
        } else {
            followUps[index].guiding = false
            followUps[index].unconfirmed = true
            queuePaused = true
            error = item.english ? "Guidance unconfirmed. Verify before sending again." : "这条引导还没收到回执，已保留在队列中。请核对后再发送。"
        }
    }
    func dropAllAttachments() {
        for url in temporaryFiles { try? FileManager.default.removeItem(at: url) }
        temporaryFiles = []
        files = []
        followUps = []
    }
}

struct HomeQueue: View {
    @EnvironmentObject var app: JarvisStore
    var body: some View {
        VStack(spacing:6) {
            HStack {
                Label(app.pending == nil ? app.t("队列已暂停","Queue paused") : app.t("已排队","Queued"), deskIcon:"text.append")
                Text(String(app.upNext.count)).monospacedDigit()
                Spacer()
                if app.pending == nil, let chat = app.chatID {
                    Button(app.t("继续","Resume")) {
                        app.drainHome(chat)
                        if app.pending == nil { app.flash(app.t("请核对设置和回执后编辑重发。","Check settings and receipts before editing and resending.")) }
                    }
                }
            }.foregroundStyle(.secondary)
            DeskScrollView {
                VStack(spacing:7) {
                    ForEach(app.upNext) { card in
                        HStack {
                            Text(verbatim:card.text).lineLimit(1).help(card.text)
                            if !card.files.isEmpty || !card.memories.isEmpty {
                                Label(String(card.files.count + card.memories.count),deskIcon:"paperclip")
                            }
                            Spacer()
                            if card.guiding { ProgressView().controlSize(.small) }
                            if card.uncertain { Text(app.t("未确认","Unconfirmed")).foregroundStyle(.orange) }
                            if app.canGuide(card) {
                                Button { app.guide(card) } label: {
                                    Label(app.t("引导当前轮","Steer now"),deskIcon:"arrow.turn.down.right")
                                }
                            }
                            Button { app.dequeueHome(card,edit:true) } label: { Image(deskIcon:"pencil") }
                                .disabled(card.guiding || !app.draft.isEmpty || !app.chosen.isEmpty || !app.chatInput.files.isEmpty)
                                .help(app.t("编辑","Edit"))
                            Button { app.dequeueHome(card) } label: { Image(deskIcon:"xmark") }
                                .disabled(card.guiding).help(app.t("移除","Remove"))
                        }.frame(height:23)
                    }
                }
            }.deskScrollGutters(10).frame(height:CGFloat(min(3,app.upNext.count)*30))
        }.buttonStyle(.borderless).deskFont(.callout)
          .padding(10).background(.primary.opacity(0.04),in:.rect(cornerRadius:12))
    }
}

struct WorkQueue: View {
    @ObservedObject var work: WorkSession
    @Binding var draft: String
    @Binding var focus: Bool
    let en: Bool
    @State private var editing: WorkFollowUp?
    @State private var proposed = ""
    @State private var revisionFailed = false
    private func t(_ zh: String, _ english: String) -> String { en ? english : zh }
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Label(work.queuePaused ? t("队列已暂停", "Queue paused") : t("等待发送", "Up next"),
                      deskIcon: "list.bullet")
                Text("\(work.followUps.count)").monospacedDigit()
                Spacer()
                if work.followUps.first?.unconfirmed == true {
                    Text(t("核对后可手动发送", "Check before resending")).foregroundStyle(.orange)
                } else {
                    Button(work.queuePaused ? t("继续", "Resume") : t("暂停", "Pause")) {
                        work.queuePaused.toggle()
                        if !work.queuePaused { work.nextCard() }
                        focus = true
                    }.buttonStyle(.borderless)
                }
            }.deskFont(.caption).foregroundStyle(.secondary)
            DeskScrollView {
                LazyVStack(spacing: 3) {
                    ForEach(work.followUps) { card in row(card) }
                }
            }.deskScrollGutters(12).frame(height: CGFloat(min(3, work.followUps.count)) * 30).scrollBounceBehavior(.basedOnSize)
        }.padding(.horizontal, 12).padding(.vertical, 8).background(
            .primary.opacity(0.035), in: .rect(cornerRadius: 13))
            .deskSheet(item: $editing) { item in
                VStack(alignment: .leading, spacing: 12) {
                    SheetHeading(t("编辑排队消息", "Edit queued message"), "text.bubble", tone: .indigo)
                    TextEditor(text: $proposed).deskNativeScrollBar().deskFont(.body).frame(height: 130)
                        .scrollContentBackground(.hidden).sheetInset(10)
                        .accessibilityLabel(t("消息内容", "Message"))
                    if !item.files.isEmpty {
                        DeskScrollView {
                            VStack(alignment: .leading, spacing: 5) {
                                ForEach(item.files.indices, id: \.self) { index in
                                    let file = item.files[index]
                                    Label(file.lastPathComponent, deskIcon: "paperclip").deskFont(.caption)
                                        .lineLimit(1).truncationMode(.middle).help(file.path)
                                }
                            }.frame(maxWidth: .infinity, alignment: .leading)
                        }.frame(height: CGFloat(min(4, item.files.count)) * 22)
                    }
                    if revisionFailed {
                        SheetNote(t("消息已发出或队列已变更，请先复制需要保留的内容。",
                                    "Message sent or queue changed. Copy your changes before closing."), warning: true)
                    } else if proposed.utf8.count > 512000 {
                        SheetNote(t("消息过长，请缩短后再保存。", "Shorten the message before saving."), warning: true)
                    }
                    HStack {
                        Spacer()
                        Button(t("取消", "Cancel")) { editing = nil }.keyboardShortcut(.cancelAction)
                        Button(t("保存", "Save")) {
                            if work.reviseCard(item.id, text: proposed) { editing = nil }
                            else { revisionFailed = true }
                        }.disabled(proposed.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty || proposed.utf8.count > 512000)
                            .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                    }.sheetControls()
                }.padding(20).frame(width: 440).sheetTint(.indigo)
            }
    }
    private func row(_ card: WorkFollowUp) -> some View {
        HStack(spacing: 8) {
            if card.guiding {
                ProgressView().controlSize(.mini)
                Text(t("正在引导", "Steering")).deskFont(.caption)
            } else if card.unconfirmed {
                Image(deskIcon: "exclamationmark.triangle").foregroundStyle(.orange)
            } else {
                Image(deskIcon: "line.3.horizontal").foregroundStyle(.tertiary)
                    .draggable(card.id.uuidString)
                    .help(t("拖动排序", "Drag to reorder"))
            }
            Text(verbatim: card.text).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading).help(card.text)
            if !card.files.isEmpty {
                Label("\(card.files.count)", deskIcon: "paperclip").foregroundStyle(.secondary)
            }
            if !card.guiding {
                if work.canSteer && card.files.isEmpty && !card.unconfirmed {
                    Button {
                        if work.steerCard(card.id) { focus = true }
                    } label: {
                        Label(work.agent != .claude && work.agent != .dsh ? t("引导", "Steer") : t("中断并发送", "Interrupt & send"),
                              deskIcon: work.agent != .claude && work.agent != .dsh ? "arrow.turn.down.right" : "stop.circle")
                    }.deskFont(.caption).fixedSize()
                } else if !work.active {
                    Button {
                        work.sendCard(card.id)
                        focus = true
                    } label: { Label(t("立即发送", "Send now"), deskIcon: "paperplane") }
                        .deskFont(.caption).fixedSize()
                }
                Button {
                    work.queuePaused = true
                    revisionFailed = false
                    proposed = card.text
                    editing = card
                } label: { Image(deskIcon: "pencil") }.help(t("编辑并保留排队位置", "Edit in place"))
                DeskMenu {
                    if let i = work.followUps.firstIndex(where: { $0.id == card.id }) {
                        if i > 0 {
                            DeskMenuAction(t("上移", "Move up")) { move(card.id, by: -1) }
                        }
                        if i+1 < work.followUps.count {
                            DeskMenuAction(t("下移", "Move down")) { move(card.id, by: 1) }
                        }
                    }
                    DeskMenuAction(t("取回到输入框", "Move to composer")) {
                        guard draft.isEmpty && work.files.isEmpty else { return }
                        work.discardCard(card, keepFiles: true)
                        draft = card.text
                        work.attach(card.files)
                        focus = true
                    }.disabled(!draft.isEmpty || !work.files.isEmpty)
                } label: {Image(deskIcon: "ellipsis")}.fixedSize().deskTooltip(t("更多操作", "More actions"))
                Button {
                    work.discardCard(card)
                    focus = true
                } label: { Image(deskIcon: "xmark") }.help(t("移除", "Remove"))
            }
        }.buttonStyle(.plain).deskFont(.callout).frame(height: 27)
            .contentShape(Rectangle())
            .dropDestination(for: String.self) { items, _ in
                guard items.count == 1, let id = UUID(uuidString: items[0]) else { return false }
                return work.moveCard(id, to: card.id)
            }
    }
    private func move(_ id: UUID, by amount: Int) {
        guard let index = work.followUps.firstIndex(where: { $0.id == id }),
              work.followUps.indices.contains(index + amount) else { return }
        work.moveCard(id, to: work.followUps[index + amount].id)
    }
}

/// A reader inspecting earlier work should not be displaced by the next stream event.
struct WorkScrollFollow: ViewModifier {
    let proxy: ScrollViewProxy
    let target: String
    let revision: Int
    let en: Bool
    var destination: ReplyDestination? = nil
    var onSeek: (() -> Void)? = nil
    var prepareJump: ((UUID)->Void)? = nil
    @Environment(\.findJump) private var jump
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pinned = true
    @State private var scrolling = false
    @State private var animating = false
    @State private var atEnd = true
    @State private var position = ScrollPosition(edge:.bottom)

    // Use the same coordinate range as DeskScrollView's thumb. Geometry
    // updates are needed only at the edge or after an actual resize.
    private struct EdgeState: Equatable {
        let distance: CGFloat
        let atEnd: Bool

        init(_ geometry: ScrollGeometry) {
            let insets = geometry.contentInsets
            distance = max(0, geometry.contentSize.height + insets.top + insets.bottom - geometry.containerSize.height)
            atEnd = geometry.contentOffset.y + insets.top >= distance - 0.5
        }
    }

    private func bottom() {
        guard pinned, !scrolling, !animating else { return }
        var transaction=Transaction(animation:nil)
        transaction.disablesAnimations=true
        withTransaction(transaction) {position.scrollTo(edge:.bottom)}
    }

    private func returnToBottom() {
        pinned = true
        scrolling = false
        if reduceMotion {
            bottom()
        } else {
            // Animate the same position that drives the thumb. A wheel or drag
            // can interrupt this without a pending timer forcing another seek.
            withAnimation(.easeInOut(duration: 0.28)) { position.scrollTo(edge: .bottom) }
        }
    }

    func body(content: Content) -> some View {
        content.defaultScrollAnchor(.bottom, for: .initialOffset)
            .scrollPosition($position)
            .environment(\.deskScrollSeek, { y, end in
                // Thumb seeks are programmatic to SwiftUI, but the reader
                // chose the position. Resume following only at the bottom.
                onSeek?()
                pinned = end
                scrolling = false
                if end { position.scrollTo(edge: .bottom) }
                else { position.scrollTo(y: y) }
            })
            .onChange(of:destination) { _,_ in
                guard jump==nil else{return}
                pinned=true
                DispatchQueue.main.async {bottom()}
            }
            .onReceive(NotificationCenter.default.publisher(for:.revealJarvisReply)) { notice in
                guard let destination, notice.object as? ReplyDestination == destination else {return}
                pinned = true
                scrolling = false
                DispatchQueue.main.async { bottom() }
            }
            .onScrollGeometryChange(for: EdgeState.self) { EdgeState($0) } action: { before, now in
                atEnd = now.atEnd
                if now.atEnd {
                    pinned = true
                } else if scrolling || before.distance == now.distance {
                    // A wheel, trackpad, keyboard or thumb moved away from the end.
                    pinned = false
                } else if pinned {
                    // Only follow growth when the reader was at the tail.
                    bottom()
                }
            }
            .onScrollPhaseChange { previous, phase in
                animating = phase == .animating
                scrolling = phase == .interacting || phase == .decelerating
                if scrolling { pinned = atEnd }
                // A streaming reply can grow while the animation is in flight.
                if previous == .animating && phase == .idle && !atEnd { bottom() }
            }
            .onChange(of: jump) { _, request in
                guard let request else { return }
                pinned = false
                if case .message(let id) = request.row { prepareJump?(id) }
                DispatchQueue.main.async {
                    proxy.scrollTo(request.row, anchor: UnitPoint(x: 0.5, y: request.y))
                }
            }
            .onChange(of: revision) { _, _ in
                if !atEnd && pinned && !scrolling { bottom() }
            }
            .overlay(alignment: .bottom) {
                if !pinned && !atEnd {
                    let hint = en ? "Back to bottom" : "回到底部"
                    Button(action: returnToBottom) {
                        Image(deskIcon: "arrow.down")
                    }
                    .buttonStyle(ReturnButtonStyle())
                    .tint(.primary)
                    .focusEffectDisabled()
                    .accessibilityLabel(hint)
                    .accessibilityIdentifier("chat.scrollToBottom")
                    .help(hint)
                    .padding(.bottom, 8)
                }
            }
    }

    private struct ReturnButtonStyle: ButtonStyle {
        @Environment(\.colorScheme) private var scheme
        @Environment(\.colorSchemeContrast) private var contrast
        @Environment(\.isFocused) private var focused
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        @State private var hovering = false

        func makeBody(configuration: Configuration) -> some View {
            let dark = scheme == .dark
            let pressed = configuration.isPressed
            let shade = dark ? (pressed ? 0.34 : hovering ? 0.28 : 0.21)
                             : (pressed ? 0.81 : hovering ? 0.88 : 0.94)
            let ink = Color(white: dark ? 0.94 : 0.16)
            let outline = focused ? 0.95 : contrast == .increased ? 0.5 : 0.12
            configuration.label
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(ink)
                .frame(width: 32, height: 32)
                .background(Color(white: shade), in: Circle())
                .overlay {
                    Circle().strokeBorder(ink.opacity(outline), lineWidth: focused ? 2 : 1)
                }
                .scaleEffect(reduceMotion ? 1 : pressed ? 0.94 : hovering ? 1.06 : 1)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.11), value: hovering)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.08), value: pressed)
                .contentShape(Circle())
                .onHover { hovering = $0 }
        }
    }
}
