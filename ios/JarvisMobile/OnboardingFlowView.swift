import SwiftUI

struct OnboardingFlowView: View {
    @Environment(MobileAppStore.self) private var app
    @Environment(\.colorScheme) private var scheme
    let stage: Int
    var body: some View {
        VStack(spacing: 10) {
            HStack {
                if stage == 1 {
                    GlyphButton("chevron.left", app.t("返回", "Back"), floating: true) { app.onboarding = 0 }.disabled(app.pairingBusy)
                } else {
                    Color.clear.frame(width: 44, height: 44)
                }
                Spacer()
                HStack(spacing: 6) {
                    ForEach(0..<3, id: \.self) { i in
                        Capsule().fill(i == stage ? app.accent : Color.secondary.opacity(0.2)).frame(
                            width: i == stage ? 22 : 7, height: 5)
                    }
                }
                Spacer()
                Button(app.english ? "中文" : "EN") { app.english.toggle() }.font(.subheadline.bold()).hitArea()
            }.padding(.horizontal, 18)
            switch stage {
            case 1: PairingView()
            case 2: ready
            default: welcome
            }
        }.animation(.glide, value: stage)
    }
    private var welcome: some View {
        VStack(spacing: 17) {
            ZStack {
                MobileAuroraView().mask(
                    LinearGradient(
                        colors: [.clear, .black, .black, .black, .black, .black, .clear], startPoint: .top,
                        endPoint: .bottom))
                VStack(spacing: 8) {
                    Image(systemName: "sparkles").font(.system(size: 37, weight: .medium)).foregroundStyle(
                        VoiceAurora.gradient(scheme))
                    Text("MemoraX Work").font(.system(size: 53, weight: .semibold, design: .rounded)).tracking(-1.5)
                        .lineLimit(1).minimumScaleFactor(0.62).padding(.horizontal, 20)
                }.allowsHitTesting(false)
            }.frame(maxHeight: .infinity)
            Text(app.t("你的助手，随身同行", "Your assistant, on the go")).font(
                .system(.title, design: .rounded, weight: .bold)
            )
            .multilineTextAlignment(.center)
            Text(
                app.t(
                    "和 Mac 接着聊，随时查看任务与记忆。\n只有配对的设备能读到你的内容。",
                    "Pick up conversations, tasks and memories.\nOnly paired devices can read your content.")
            )
            .font(.subheadline).foregroundStyle(.secondary).lineSpacing(5).multilineTextAlignment(.center)
            Button {
                app.onboarding = 1
            } label: {
                HStack {
                    Text(app.t("连接我的 Mac", "Connect my Mac"))
                    Image(systemName: "arrow.right")
                }
            }.actionStyle().padding(.horizontal, 26).padding(.top, 16).accessibilityIdentifier("onboarding.pair")
            Button(app.t("先体验演示", "Try a demo")) {
                app.useDemo()
                app.onboarding = 2
            }.hitArea().padding(.bottom, 6).accessibilityIdentifier("onboarding.demo")
        }
    }
    private var ready: some View {
        VStack(spacing: 19) {
            Spacer()
            ZStack {
                MobileAuroraView().insetAurora()
                Image(systemName: "checkmark").font(.system(size: 53, weight: .medium)).foregroundStyle(app.accent)
            }.frame(maxWidth: 300, maxHeight: 270)
            Text(app.demo ? app.t("演示已就绪", "Demo ready") : app.t("已连接 \(app.hostName)", "Connected to \(app.hostName)"))
                .font(.title.bold()).multilineTextAlignment(.center)
            Text(
                app.demo
                    ? app.t("预览使用本机示例，不会向 Mac 发送任务。", "Sample data stays on this phone. No tasks are sent.")
                    : app.t("聊天、待办和记忆将加密同步。", "Chats, to-dos and memories sync over an encrypted connection.")
            )
            .foregroundStyle(.secondary).multilineTextAlignment(.center)
            if !app.demo {
                Label(app.channelLabel, systemImage: app.state == .connectedLAN ? "wifi" : "cloud")
                    .font(.subheadline).foregroundStyle(.secondary)
            }
            Spacer()
            Button {
                app.onboarding = nil
                app.setHints(true)
                app.visit(.jarvis, mode: .chat)
            } label: {
                Label(app.t("随用随学", "Show tips as I go"), systemImage: "sparkles")
            }.actionStyle(.creative).accessibilityIdentifier("onboarding.learn")
            Button(app.t("跳过指引，直接进入", "Skip tips")) {
                app.onboarding = nil
                app.finishLesson(skipAll: true)
            }.hitArea().accessibilityIdentifier("onboarding.skip")
        }.padding(.horizontal, 24).padding(.bottom, 10)
    }
}
