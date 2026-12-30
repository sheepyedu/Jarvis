import SwiftUI

struct HomeQueue: View {
    @EnvironmentObject var app: JarvisStore
    var body: some View {
        VStack(spacing:6) {
            HStack {
                Label(app.pending == nil ? app.t("队列已暂停","Queue paused") : app.t("已排队","Queued"), systemImage:"text.append")
                Text(String(app.upNext.count)).monospacedDigit()
                Spacer()
                if app.pending == nil, let chat = app.chatID {
                    Button(app.t("继续","Resume")) {
                        app.drainHome(chat)
                        if app.pending == nil { app.flash(app.t("请核对设置和回执后编辑重发。","Check settings and receipts before editing and resending.")) }
                    }
                }
            }.foregroundStyle(.secondary)
            ScrollView {
                VStack(spacing:7) {
                    ForEach(app.upNext) { card in
                        HStack {
                            Text(verbatim:card.text).lineLimit(1).help(card.text)
                            if !card.files.isEmpty || !card.memories.isEmpty {
                                Label(String(card.files.count + card.memories.count),systemImage:"paperclip")
                            }
                            Spacer()
                            if card.guiding { ProgressView().controlSize(.small) }
                            if card.uncertain { Text(app.t("未确认","Unconfirmed")).foregroundStyle(.orange) }
                            if app.canGuide(card) {
                                Button { app.guide(card) } label: {
                                    Label(app.t("引导当前轮","Steer now"),systemImage:"arrow.turn.down.right")
                                }
                            }
                            Button { app.dequeueHome(card,edit:true) } label: { Image(systemName:"pencil") }
                                .disabled(card.guiding || !app.draft.isEmpty || !app.chosen.isEmpty || !app.chatInput.files.isEmpty)
                                .help(app.t("编辑","Edit"))
                            Button { app.dequeueHome(card) } label: { Image(systemName:"xmark") }
                                .disabled(card.guiding).help(app.t("移除","Remove"))
                        }.frame(height:23)
                    }
                }
            }.frame(height:CGFloat(min(3,app.upNext.count)*30))
        }.buttonStyle(.borderless).font(.callout)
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
    var prepareJump: ((UUID)->Void)? = nil
    @Environment(\.findJump) private var jump
    @State private var pinned = true
    @State private var scrolling = false
    @State private var atEnd = true
    @State private var position = ScrollPosition(edge:.bottom)
    private func bottom() {
        guard pinned,!scrolling else {return}
        var transaction=Transaction(animation:nil)
        transaction.disablesAnimations=true
        withTransaction(transaction) {position.scrollTo(edge:.bottom)}
    }
    func body(content: Content) -> some View {
        content.defaultScrollAnchor(.bottom, for: .initialOffset)
            .scrollPosition($position)
            .onChange(of:destination,initial:true) { _,_ in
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
            .onScrollGeometryChange(for: Bool.self) { geometry in
            geometry.visibleRect.maxY >= geometry.contentSize.height - 5
        } action: { _, end in
            atEnd = end
            if scrolling || position.isPositionedByUser || end { pinned = end }
        }.onScrollGeometryChange(for: CGSize.self) {
            CGSize(width:$0.containerSize.height,height:$0.contentSize.height)
        } action: { _,_ in
            // An animated page transition changes the viewport after the first layout.
            guard pinned,!scrolling else{return}
            DispatchQueue.main.async { bottom() }
        }.onScrollPhaseChange { _, phase in
            scrolling = phase == .interacting || phase == .decelerating
            if scrolling { pinned = atEnd }
        }.onChange(of: jump) { _, request in
            guard let request else { return }
            pinned = false
            if case .message(let id) = request.row { prepareJump?(id) }
            DispatchQueue.main.async {
                proxy.scrollTo(request.row, anchor:UnitPoint(x:0.5,y:request.y))
            }
        }.onChange(of: revision, initial: true) { _, _ in
            if pinned && !scrolling {
                DispatchQueue.main.async { bottom() }
            }
        }.overlay(alignment: .bottomTrailing) {
            if !pinned {
                Button {
                    pinned = true
                    bottom()
                } label: {
                    Image(systemName: "arrow.down").frame(width: 24, height: 24)
                }.buttonStyle(.bordered).buttonBorderShape(.circle).help(en ? "Latest" : "回到最新").padding(8)
            }
        }
    }
}
