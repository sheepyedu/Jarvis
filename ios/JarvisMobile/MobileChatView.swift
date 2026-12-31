import JarvisMobileCore
import SwiftUI

struct MobileChatView: View {
    @Environment(MobileAppStore.self) private var app
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var focused: Bool
    @State private var kick = 0
    @State private var following = true
    private var output: String { app.stream[app.selectedChat ?? ""] ?? "" }

    var body: some View {
        GeometryReader { geometry in
            let fresh = app.selectedChat == nil
            let showSuggestion = fresh && !focused && app.draft.clean.isEmpty && geometry.size.height >= 270
            let dockGap = min(32, max(16, geometry.size.height * 0.05))
            VStack(spacing: 0) {
                if fresh {
                    if geometry.size.height > 205 { landing } else { Spacer(minLength: 0) }
                } else {
                    thread
                }
                composer
                if showSuggestion {
                    suggestionRow.transition(.opacity)
                }
                if !focused {
                    Color.clear.frame(height: fresh && geometry.size.height > 280
                        ? dockGap : 14)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .animation(reduceMotion ? nil : .glide, value: showSuggestion)
        }
    }

    private var composer: some View {
        @Bindable var app = app
        return HStack(alignment: .bottom, spacing: 8) {
            TextField(app.t("有什么想聊的？", "Ask MemoraX Work anything"), text: $app.draft, axis: .vertical)
                .lineLimit(1...5).focused($focused).padding(.leading, 12).padding(.vertical, 12)
                .onChange(of: app.draft) { _, _ in kick &+= 1 }
                .accessibilityIdentifier("chat.input")
            if app.activeChat?.running == true, let id = app.selectedChat, app.draft.clean.isEmpty {
                GlyphButton("stop.fill", app.t("停止", "Stop")) { app.submit("chat.stop", ["chat_id": .string(id)]) }
            } else {
                VoiceComposerActionButton(
                    ready: !app.draft.clean.isEmpty, routing: app.activeChat?.running == true,
                    busy: false, active: false,
                    onSend: {
                        app.sendChat()
                        focused = false
                        following = true
                    },
                    onToggleVoice: {
                        focused = false
                        app.panel = .voice
                    }
                )
                .tourTarget(app.draft.clean.isEmpty ? 1 : 0)
            }
        }.padding(7).glass(30).tourTarget(0).padding(.horizontal, 20)
            .padding(.top, 8).padding(.bottom, focused ? 8 : 3)
    }

    private var landing: some View {
        ZStack {
            MobileAuroraView(focused: focused, typing: kick)
                .mask(
                    LinearGradient(
                        colors: [.clear, .black, .black, .black, .black, .black, .black, .clear], startPoint: .top,
                        endPoint: .bottom))
            if !focused {
                VStack(spacing: 10) {
                    Image(systemName: "sparkles").font(.system(size: 26, weight: .medium))
                        .foregroundStyle(VoiceAurora.gradient(scheme))
                    Text(app.t("今天聊点什么？", "What’s on your mind?"))
                        .font(.system(size: app.english ? 24 : 27, weight: .semibold, design: .rounded))
                    Text(app.demo ? app.t("本机演示 · 不会发送到 Mac", "Local demo · No data sent")
                         : app.online ? app.t("已连接 \(app.hostName)", "Connected to \(app.hostName)")
                         : app.t("等待连接 Mac", "Waiting for your Mac"))
                        .font(.subheadline).foregroundStyle(.secondary).lineLimit(1).padding(.horizontal, 32)
                }.allowsHitTesting(false)
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var suggestionRow: some View {
        let suggestion = app.t("今天有哪些事要跟进？", "What needs my attention today?")
        return HStack(spacing: 0) {
            Button { suggest(suggestion) } label: {
                HStack(spacing: 8) {
                    Image(systemName: "arrow.turn.up.left").foregroundStyle(app.accent)
                    Text(suggestion).multilineTextAlignment(.leading)
                }.frame(minHeight: 44).contentShape(Rectangle())
            }.buttonStyle(.plain)

            Menu {
                Button(app.t("回顾进展", "Review progress"), systemImage: "chart.bar") {
                    suggest(app.t("帮我回顾最近的项目进展。", "Summarize recent project activity."))
                }
                Button(app.t("整理灵感", "Organize ideas"), systemImage: "moon.stars") {
                    suggest(app.t("帮我整理最近的灵感。", "Organize my recent ideas."))
                }
            } label: {
                Image(systemName: "ellipsis").hitArea()
            }.accessibilityLabel(app.t("更多问题", "More suggestions"))
        }.font(.footnote.weight(.medium)).foregroundStyle(.secondary)
            .padding(.horizontal, 20).frame(maxWidth: .infinity)
            .accessibilityIdentifier("chat.suggestions")
    }
    private func suggest(_ text: String) {
        app.draft = text
        focused = true
    }
    private var thread: some View {
        ScrollViewReader { reader in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 18) {
                    if app.thread?.hasMore == true, let id = app.selectedChat {
                        Button(app.t("加载更早的消息", "Load older messages")) { Task { await app.loadChat(id, older: true) } }
                            .hitArea()
                    }
                    ForEach(app.messages) { item in
                        if item.user {
                            VStack(alignment: .trailing, spacing: 4) {
                                Text(item.text).padding(.horizontal, 15).padding(.vertical, 12)
                                    .background(app.accent.opacity(0.105), in: .rect(cornerRadius: 19))
                                if app.queue.pending.contains(where: { $0.id == item.id }) {
                                    Label(app.t("等待发送", "Queued"), systemImage: "clock").font(.caption).foregroundStyle(
                                        .secondary)
                                }
                            }.padding(.leading, 36).frame(maxWidth: .infinity, alignment: .trailing)
                        } else {
                            VStack(alignment: .leading, spacing: 9) {
                                Label("MemoraX Work", systemImage: "sparkles").font(.subheadline.bold()).foregroundStyle(
                                    app.accent)
                                if let tools = item.tools, !tools.isEmpty {
                                    DisclosureGroup(app.t("已使用 \(tools.count) 个工具", "\(tools.count) tools")) {
                                        ForEach(tools.indices, id: \.self) { i in
                                            Text(tools[i]).frame(maxWidth: .infinity, alignment: .leading)
                                        }
                                    }.font(.caption).padding(11).background(
                                        .secondary.opacity(0.075), in: .rect(cornerRadius: 13))
                                }
                                RichReply(text: item.text)
                            }
                        }
                    }
                    if !output.isEmpty {
                        RichReply(text: output)
                    } else if app.activeChat?.running == true {
                        ProgressView().frame(minHeight: 28)
                    } else if app.messages.isEmpty {
                        EmptyHint(app.t("暂无消息", "No messages yet"))
                    }
                    Color.clear.frame(height: 1).id("bottom")
                }.textSelection(.enabled).padding(.horizontal, 20).padding(.vertical, 13)
            }
            .defaultScrollAnchor(.bottom, for: .initialOffset)
            .mask(
                LinearGradient(
                    stops: [
                        .init(color: .clear, location: 0), .init(color: .white, location: 0.045),
                        .init(color: .white, location: 0.985), .init(color: .clear, location: 1),
                    ], startPoint: .top, endPoint: .bottom)
            )
            .scrollDismissesKeyboard(.interactively)
            .onScrollGeometryChange(for: Bool.self) {
                $0.contentSize.height - $0.visibleRect.maxY < 95
            } action: { _, v in
                following = v
            }
            .onChange(of: output) { _, _ in if following { reader.scrollTo("bottom", anchor: .bottom) } }
            .onChange(of: app.messages.last?.id) { _, _ in if following { reader.scrollTo("bottom", anchor: .bottom) } }
            .overlay(alignment: .bottomTrailing) {
                if !following {
                    GlyphButton("arrow.down", app.t("回到底部", "Jump to bottom"), floating: true) {
                        withAnimation(.glide) { reader.scrollTo("bottom", anchor: .bottom) }
                    }.padding(.trailing, 20)
                }
            }
        }.id(app.selectedChat)
    }
}

struct RichReply: View {
    @Environment(MobileAppStore.self) private var app
    let text: String
    @State private var copied: Int?
    private func rich(_ source: String) -> AttributedString {
        var result = AttributedString()
        let parts = source.components(separatedBy: "$")
        for (i, part) in parts.enumerated() {
            if i % 2 == 1 && i + 1 < parts.count {
                var formula = AttributedString(part)
                formula.font = .system(.body, design: .serif).italic()
                formula.foregroundColor = app.accent
                result += formula
            } else {
                let raw = (i % 2 == 1 ? "$" : "") + part
                result +=
                    (try? AttributedString(
                        markdown: raw, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
                    ?? AttributedString(raw)
            }
        }
        return result
    }
    var body: some View {
        let parts = text.components(separatedBy: "```")
        VStack(alignment: .leading, spacing: 12) {
            ForEach(parts.indices, id: \.self) { index in
                let raw = parts[index].clean
                if index % 2 == 0 {
                    if !raw.isEmpty { Text(rich(raw)).lineSpacing(5).fixedSize(horizontal: false, vertical: true) }
                } else {
                    let lines = raw.components(separatedBy: "\n")
                    let code = lines.dropFirst().joined(separator: "\n")
                    VStack(spacing: 0) {
                        HStack {
                            Text(lines.first ?? "").font(.caption.monospaced().weight(.semibold))
                            Spacer()
                            GlyphButton(copied == index ? "checkmark" : "doc.on.doc", app.t("复制代码", "Copy code")) {
                                UIPasteboard.general.string = code
                                copied = index
                                haptic()
                            }
                        }.padding(.leading, 14).foregroundStyle(.secondary)
                        Divider()
                        ScrollView(.horizontal) {
                            Text(code).font(.system(size: 13, design: .monospaced)).lineSpacing(4).padding(14)
                        }
                    }.background(.secondary.opacity(0.07), in: .rect(cornerRadius: 17))
                }
            }
        }
    }
}

struct ChatHistory: View {
    @Environment(MobileAppStore.self) private var app
    @State private var query = ""
    var body: some View {
        VStack(spacing: 4) {
            SheetHeader(app.t("聊天历史", "Chat history"))
            TextField(app.t("搜索对话", "Search conversations"), text: $query).field().padding(.horizontal, 18)
            ScrollPage {
                let matches = app.data.chats.filter { query.isEmpty || $0.displayTitle.localizedCaseInsensitiveContains(query) }
                if matches.isEmpty {
                    EmptyHint(query.isEmpty ? app.t("还没有聊天记录。", "No conversations yet.") : app.t("没有匹配的聊天。", "No matching conversations."))
                }
                ForEach(matches) { chat in
                    Button {
                        app.chooseChat(chat.id)
                    } label: {
                        HStack {
                            BriefingGlyph(symbol: "bubble.left", color: app.accent)
                            VStack(alignment: .leading) {
                                Text(chat.displayTitle).font(.headline)
                                if let date = chat.updated {
                                    Text(date, style: .relative).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            Spacer()
                            Image(systemName: "chevron.right").foregroundStyle(.tertiary)
                        }.tile()
                    }.buttonStyle(.plain)
                }
            }
        }
    }
}
