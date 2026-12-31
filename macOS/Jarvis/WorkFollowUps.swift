import SwiftUI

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
                        if app.pending == nil, app.chatInput.pendingTransfers == 0, app.chatInput.error == nil {
                            app.flash(app.t("请核对设置和回执后编辑重发。","Check settings and receipts before editing and resending."))
                        }
                    }
                }
            }.foregroundStyle(.secondary)
            DeskScrollView {
                VStack(spacing:7) {
                    ForEach(app.upNext) { card in
                        HStack {
                            let summary = card.input.summary(english: app.english)
                            Text(verbatim: summary).lineLimit(1).help(summary)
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
                            Button { app.dequeueHome(card, edit: true) } label: {
                                Image(deskIcon: "pencil").frame(width: 22, height: 22)
                            }.buttonStyle(DeskActionStyle(subdued: true))
                                .disabled(card.guiding || !app.composer.isEmpty || !app.chosen.isEmpty || !app.chatInput.files.isEmpty)
                                .help(app.t("编辑","Edit"))
                            Button { app.dequeueHome(card) } label: {
                                Image(deskIcon: "xmark").frame(width: 22, height: 22)
                            }.buttonStyle(DeskActionStyle(subdued: true))
                                .disabled(card.guiding).help(app.t("移除","Remove"))
                        }.frame(height:23)
                    }
                }
            }.deskScrollGutters(10).frame(height:CGFloat(min(3,app.upNext.count)*30))
        }.buttonStyle(.borderless).deskFont(.callout)
          .padding(10).background(.primary.opacity(0.04),in:.rect(cornerRadius:12))
    }
}

/// A reader inspecting earlier replies should not be displaced by the next stream event.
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
                        Circle().fill(.background.opacity(0.84))
                            .strokeBorder(.gray.opacity(0.38))
                            .overlay { RailGlyph(symbol: "arrow.down") }
                    }
                    .buttonStyle(DeskCircleStyle())
                    .deskTooltip(hint).accessibilityLabel(hint)
                    .accessibilityIdentifier("chat.scrollToBottom")
                    .padding(.bottom, 8)
                }
            }
    }
}
