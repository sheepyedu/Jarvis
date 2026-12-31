import JarvisMobileCore
import SwiftUI

struct HomeDeskView: View {
    @Environment(MobileAppStore.self) private var app
    @State private var composerRevision = 0
    private func newChat() {
        haptic(.soft)
        app.chooseChat(nil)
        composerRevision &+= 1
    }
    var body: some View {
        VStack(spacing: 0) {
            HStack {
                GlyphButton("line.3.horizontal", app.t("聊天历史", "History"), floating: true) { app.panel = .history }
                Spacer()
                Button(action: newChat) {
                    HStack(spacing: 6) {
                        Text("MemoraX Work").font(.system(size: 21, weight: .semibold, design: .rounded))
                        if app.demo {
                            Text(app.t("演示", "Demo")).font(.caption2.weight(.medium)).foregroundStyle(.secondary)
                        }
                    }.lineLimit(1).minimumScaleFactor(0.75).padding(.horizontal, 12).hitArea()
                }
                .buttonStyle(.plain)
                .accessibilityLabel(app.t("MemoraX Work，新建聊天", "MemoraX Work, new chat"))
                .accessibilityIdentifier("home.newChat")
                Spacer()
                GlyphButton("square.and.pencil", app.t("新建聊天", "New chat"), floating: true, action: newChat)
            }.padding(.horizontal, 16).padding(.top, 5)
            Picker(app.t("首页视图", "Home view"), selection: Binding(
                get: { app.desk },
                set: { mode in
                    guard mode != app.desk else { return }
                    haptic(.soft)
                    app.visit(.jarvis, mode: mode)
                })
            ) {
                ForEach(DeskMode.allCases) { mode in
                    Text(mode.name(app.english)).tag(mode).accessibilityIdentifier("desk." + mode.rawValue)
                }
            }.pickerStyle(.segmented).labelsHidden()
                .padding(.horizontal, 18).padding(.vertical, 8)
            switch app.desk {
            case .chat: MobileChatView().id(composerRevision)
            case .tasks: MobileTodoView()
            case .review: MobileReviewView()
            case .dream: MobileDreamView()
            }
        }
    }
}
