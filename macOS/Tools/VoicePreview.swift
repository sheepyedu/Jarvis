import AppKit
import SwiftUI

/// Real Home and Settings views in a non-ordered window, with synthetic content.
@MainActor enum VoicePreview {
    static func render(at output: URL, home: URL) async throws {
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let app = JarvisStore(dataFolder: home.appendingPathComponent("preview/desktop"))
        let memory = MemoryStore(folder: home.appendingPathComponent("preview/memory"))
        let idle = JarvisStore(dataFolder: home.appendingPathComponent("idle/desktop"))
        for state in [app, idle] {
            state.english = false
            state.name = "小林"
            state.account = WorkAccount(signedIn: true)
            state.homeAccess = .memory
        }
        func conversation(_ state: JarvisStore) -> some View {
            Conversation().padding(.horizontal, 28).padding(.top, 66).padding(.bottom, 20)
                .environmentObject(state)
        }

        func shot<V: View>(_ name: String, _ width: Int, _ height: Int, @ViewBuilder content: () -> V) async throws {
            let dark = name.hasSuffix("-dark")
            let rect = NSRect(x: 0, y: 0, width: width, height: height)
            let window = NSWindow(contentRect: rect, styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            let view = NSHostingView(rootView: content()
                .frame(width: rect.width, height: rect.height)
                .background(Color(white: dark ? 0.115 : 0.975))
                .environmentObject(app).environmentObject(memory)
                .environment(\.colorScheme, dark ? .dark : .light)
                .environment(\.locale, app.locale).tint(app.accent))
            window.contentView = view
            view.frame = rect
            defer { window.contentView = nil; window.close() }
            try await Task.sleep(for: .milliseconds(650))
            if name.hasPrefix("home-voice-active") {
                // A non-ordered window does not get a continuous display link.
                app.voice.aiLevel = dark ? 0.23 : 0.28
            }
            try await Task.sleep(for: .milliseconds(200))
            view.layoutSubtreeIfNeeded()
            guard view.bounds.size == rect.size, let rep = NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: width * 2, pixelsHigh: height * 2,
                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
            else { throw VoiceChecks.Failure.check("capture bounds \(name) \(view.bounds)") }
            rep.size = rect.size
            window.effectiveAppearance.performAsCurrentDrawingAppearance { view.cacheDisplay(in: rect, to: rep) }
            guard let png = rep.representation(using: .png, properties: [:]), png.count > 10000 else {
                throw VoiceChecks.Failure.check("empty capture \(name)")
            }
            try png.write(to: output.appendingPathComponent(name + ".png"), options: .atomic)
            print("PASS", name + ".png", rep.pixelsWide, rep.pixelsHigh)
        }

        app.composing = true
        for mode in ["dark", "light"] {
            // Both mutually exclusive Home states in one contact sheet.
            try await shot("home-empty-" + mode, 950, 930) {
                VStack(spacing: 0) {
                    conversation(idle).frame(height: 408).clipped()
                    Divider()
                    conversation(app).frame(height: 521).clipped()
                }
            }
        }
        app.draft = "帮我把下周的项目评审安排整理成一份清单。"
        try await shot("home-typing-dark", 950, 620) { conversation(app) }
        app.draft = ""
        let log = ChatLog(entries: [
            Entry(user: true, text: "我们上次定的评审主题是什么？", scope: "memory"),
            Entry(user: false, text: "这次评审主要看 **移动端首页** 和 **搜索体验**，两组共用一份清单。", scope: "memory"),
            Entry(user: true, text: "那明天开会前还需要准备什么？", scope: "memory", voice: true)
        ])
        app.desk.chats = [log]
        app.openChat(log.id)
        let voice = app.voice
        voice.activeChatID = log.id
        voice.active = true
        voice.phase = .speaking
        voice.aiLevel = 0.19
        voice.liveUserTranscript = "还有，帮我看看时间有没有冲突……"
        let activity = ChatActivity(started: Date().addingTimeInterval(-5), firstTextAt: Date().addingTimeInterval(-2),
            steps: [
                .init(id: "1", kind: .summary, text: "核对上次评审记录和明天的待办，找出还没确认的材料。", state: .done),
                .init(id: "2", kind: .tool, text: "memory_search", state: .done),
                .init(id: "3", kind: .tool, text: "desktop_search", state: .done)
            ])
        ChatDisclosure.shared.toggle(activity.id)
        voice.liveChat = ChatFrame(activity: activity,
            text: "明天 **10:00** 开始评审。会前还有两件事需要确认。\n\n- 补齐首页改版前后的对比图\n- 和搜索组确认最新的测试数据", version: 8)
        for mode in ["dark", "light"] {
            try await shot("home-voice-active-" + mode, 950, 1036) { conversation(app) }
        }
        voice.stop()
        let settings = VoiceSettings.shared
        settings.engine = .codex
        settings.installing = false
        settings.installError = nil
        for mode in ["dark", "light", "info-dark"] {
            try await shot("settings-voice-" + mode, 590, 592) {
                PreferencePane().overlay(alignment: .topLeading) {
                    if mode == "info-dark" {
                        // NSPopover is a separate window. Compose its actual SwiftUI content in this bitmap.
                        VoiceSettingsView.engineDetails(.codex, app: app)
                            .background(Color(white: 0.185), in: RoundedRectangle(cornerRadius: 15))
                            .overlay(RoundedRectangle(cornerRadius: 15).strokeBorder(.white.opacity(0.16)))
                            .overlay(alignment: .top) {
                                Rectangle().fill(Color(white: 0.185)).frame(width: 15, height: 15)
                                    .rotationEffect(.degrees(45)).offset(x: -7, y: -7)
                            }
                            .shadow(color: .black.opacity(0.4), radius: 20, y: 8)
                            .offset(x: 99, y: 143)
                    }
                }
            }
        }
        settings.installing = true
        settings.installStage = "melo"
        settings.installProgress = 0.72
        settings.installMessage = "68 MB · 167 MB"
        settings.localComponents = zip(settings.localComponents, [221183262,643854,170512960,68000000]).map { component, size in
            VoiceLocalComponentStatus(id: component.id, titleZh: component.titleZh, titleEn: component.titleEn,
                                      ready: component.id != "melo", sizeBytes: Int64(size), sourceURL: component.sourceURL)
        }
        try await shot("settings-voice-local-dark", 590, 828) { PreferencePane() }
        settings.installing = false
    }
}
