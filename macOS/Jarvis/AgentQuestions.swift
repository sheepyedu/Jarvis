import SwiftUI

/// One answer belongs to one live request. Nothing here is serialized into the chat or defaults.
struct AgentQuestion: Equatable, Identifiable, Sendable {
    struct Choice: Equatable, Sendable {
        let label: String
        let detail: String
    }
    let id: String
    let title: String
    let choices: [Choice]
    var allowsText = true
    var secret = false
    var multiple=false
    static let separator="\u{1f}"
    func selected(_ value:String)->[String] {multiple ? value.components(separatedBy:Self.separator) : [value]}

    static func decode(_ params: [String: Any]) -> [Self]? {
        guard let rows = params["questions"] as? [[String: Any]], (1...12).contains(rows.count) else { return nil }
        var seen = Set<String>()
        var questions = [Self]()
        for row in rows {
            guard let id = row["id"] as? String, !id.isEmpty, seen.insert(id).inserted,
                let title = row["question"] as? String, !title.isEmpty
            else { return nil }
            var choices = [Choice]()
            if let items = row["options"], !(items is NSNull) {
                guard let options = items as? [[String: Any]], options.count <= 64 else { return nil }
                for option in options {
                    guard let text = option["label"] as? String, !text.isEmpty else { return nil }
                    choices.append(Choice(label: text, detail: option["description"] as? String ?? ""))
                }
            }
            questions.append(
                Self(
                    id: id, title: title, choices: choices,
                    allowsText: choices.isEmpty || (row["isOther"] as? Bool ?? true),
                    secret: row["isSecret"] as? Bool ?? false,multiple:row["multiSelect"] as? Bool ?? false))
        }
        return questions
    }
    var externalOnly: Bool { choices.isEmpty && !allowsText }
    func accepts(_ text: String) -> Bool {
        if externalOnly { return true }
        return !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && text.utf8.count <= 32000
            && (allowsText || selected(text).allSatisfy{ value in choices.contains { $0.label == value } })
    }
}

@MainActor final class AgentQuestions: ObservableObject {
    static let shared = AgentQuestions()
    struct Request: Identifiable {
        let id: UUID
        let destination: ReplyDestination
        let questions: [AgentQuestion]
        var provider:WorkAgent = .codex
        let respond: @MainActor ([String: String]) async -> Bool
        var skip: (@MainActor () -> Void)? = nil
        var drafts = [String: String]()
        var typed = Set<String>()
        var failed = false
        var sending = false
        func nextUnanswered(after current: String?) -> String? {
            let start = current.flatMap { id in questions.firstIndex(where: { $0.id == id }) }.map { $0 + 1 } ?? 0
            return (questions.dropFirst(start) + questions.prefix(start))
                .first { !$0.accepts(drafts[$0.id] ?? "") }?.id
        }
    }
    @Published private(set) var queue = [Request]()
    @Published var expanded = true
    func show(_ row: Request) {
        guard !row.questions.isEmpty, !queue.contains(where: { $0.id == row.id }) else { return }
        queue.append(row)
        expanded = true
        Task { await DreamNotifications.shared.question(row.id) }
    }
    func dismiss(_ id: UUID) {
        guard queue.contains(where: { $0.id == id }) else { return }
        queue.removeAll { $0.id == id }
        DreamNotifications.shared.dismissQuestion(id)
    }
    func focus(_ id: UUID) -> ReplyDestination? {
        guard let index = queue.firstIndex(where: { $0.id == id }) else { return nil }
        let item = queue.remove(at: index)
        queue.insert(item, at: 0)
        expanded = true
        return item.destination
    }
    func update(_ id: UUID, _ question: String, _ value: String, choice: Bool = false) {
        guard let index = queue.firstIndex(where: { $0.id == id }) else { return }
        if choice { queue[index].typed.remove(question) } else { queue[index].typed.insert(question) }
        queue[index].drafts[question] = value
        queue[index].failed = false
    }
    func submit(_ id: UUID, returningTo app: JarvisStore? = nil) async {
        guard let item = queue.first, item.id == id, !item.sending,
            item.questions.allSatisfy({ $0.accepts(item.drafts[$0.id] ?? "") })
        else { return }
        queue[0].sending = true
        if await item.respond(item.drafts) {
            dismiss(id)
            // A slow provider must not steal focus from a different question.
            if let app, queue.isEmpty, !item.questions.contains(where: { $0.externalOnly }) {
                if !item.destination.reveal(in: app) {
                    app.flash(app.t("回答已提交，原会话暂时不可用。","Answer submitted. The conversation is unavailable."))
                }
            }
        } else if let i = queue.firstIndex(where: { $0.id == id }) {
            queue[i].failed = true
            queue[i].sending = false
        }
    }
}

struct AgentQuestionOverlay: View {
    @ObservedObject var inbox = AgentQuestions.shared
    @EnvironmentObject private var app: JarvisStore
    var body: some View {
        if let row = inbox.queue.first {
            if inbox.expanded {
                ZStack {
                    Color.black.opacity(0.16).ignoresSafeArea().onTapGesture { inbox.expanded = false }
                    AgentQuestionCard(inbox: inbox, row: row).id(row.id).padding(22)
                }
            } else {
                VStack {
                    Button {
                        inbox.expanded = true
                    } label: {
                        Label(
                            row.provider.title + app.t(" 等待回答", " needs input") + " · \(inbox.queue.count)",
                            systemImage: "questionmark.bubble.fill")
                    }.buttonStyle(.borderedProminent).padding()
                    Spacer()
                }
            }
        }
    }
}

struct AgentQuestionCard: View {
    @ObservedObject var inbox: AgentQuestions
    let row: AgentQuestions.Request
    @FocusState private var editing: String?
    @State private var target: String?
    @State private var questionHeight: CGFloat = 120
    private func advance(_ id: String?) {
        if let event=NSApp.currentEvent,event.type == .keyDown {
            guard ChatReturn.accepts(event.modifierFlags,marked:(event.window?.firstResponder as? NSTextView)?.hasMarkedText()==true,
                                     repeating:event.isARepeat) else{return}
        }
        guard let current = inbox.queue.first, current.id == row.id, !current.sending else { return }
        if let next = current.nextUnanswered(after: id) {
            target = next
            editing = next
        } else {
            Task { await inbox.submit(current.id, returningTo: app) }
        }
    }
    @EnvironmentObject private var app: JarvisStore
    private func t(_ cn: String, _ en: String) -> String { app.t(cn, en) }
    private var origin: String {
        switch row.destination.kind {
        case .desktop: return "Desktop"
        case .cli: return t("终端", "Terminal")
        case .home: return "Jarvis"
        case .work: return t("聊天", "Chat")
        }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Image(systemName: "questionmark.bubble.fill").font(.title2).foregroundStyle(app.accent)
                VStack(alignment: .leading, spacing: 4) {
                    Text(row.provider.title + t(" 等待你的回答", " needs your input")).font(.headline)
                    Text("\(origin)  ·  \(row.destination.id.uuidString.suffix(8))").font(.caption).foregroundStyle(
                        .secondary)
                }
                Spacer()
                if inbox.queue.count > 1 {
                    Button(t("下一个", "Next") + " (\(inbox.queue.count))") {
                        _ = inbox.focus(inbox.queue[1].id)
                    }
                }
                if let skip = row.skip {
                    Button(t("跳过", "Skip")) { skip(); inbox.dismiss(row.id) }.buttonStyle(.borderless)
                }
                Button(t("稍后", "Later")) { inbox.expanded = false }.buttonStyle(.borderless)
            }
            Divider()
            ScrollViewReader { scroll in
                // A single copy of each field keeps Return and focus bound to
                // the same question when the card switches to scrolling.
                ScrollView {
                    questions.padding(4).fixedSize(horizontal:false,vertical:true)
                        .onGeometryChange(for:CGFloat.self) { $0.size.height } action: { questionHeight = $0 }
                }.frame(height:min(340,questionHeight)).scrollBounceBehavior(.basedOnSize)
                .onChange(of: target) { _, id in if let id { scroll.scrollTo(id, anchor: .center) } }
                .onAppear { editing = row.nextUnanswered(after: nil) }
            }
            if row.failed {
                Text(
                    t(
                        "未能确认提交。请核对原会话，不要重复发送。",
                        "Submission unconfirmed. Check the original conversation before retrying.")
                )
                .foregroundStyle(.orange).font(.callout)
            }
            HStack {
                Button(t("查看会话", "View conversation")) {
                    if row.destination.reveal(in: app) {
                        inbox.expanded = false
                    } else {
                        app.flash(t("会话不可用", "Conversation unavailable"))
                    }
                }.buttonStyle(.borderless)
                Spacer()
                Button(
                    row.questions.first?.externalOnly == true
                        ? t("在 Codex 中回答", "Answer in Codex")
                        : row.questions.count > 1 && row.nextUnanswered(after: editing) != nil
                            ? t("下一题", "Next question") : t("提交回答", "Submit answers")
                ) { advance(editing) }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent).controlSize(.large)
                .disabled(row.questions.count == 1 && row.nextUnanswered(after: editing) != nil)
                .accessibilityIdentifier("agent.question.submit")
            }
        }.disabled(row.sending).padding(22).frame(maxWidth: 530)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 21))
            .overlay(RoundedRectangle(cornerRadius: 21).stroke(.quaternary))
            .shadow(color: .black.opacity(0.15), radius: 20, y: 6)
    }
    private var questions: some View {
        VStack(alignment: .leading, spacing: 18) {
            ForEach(row.questions) { q in
                VStack(alignment: .leading, spacing: 10) {
                    Text(verbatim: q.title).font(.body.weight(.medium)).textSelection(.enabled)
                    ForEach(q.choices.indices, id: \.self) { i in
                        let option = q.choices[i]
                        let on = q.selected(row.drafts[q.id] ?? "").contains(option.label)
                        Button {
                            var selected=q.multiple && !row.typed.contains(q.id) ? q.selected(row.drafts[q.id] ?? "").filter{!$0.isEmpty} : []
                            if on && q.multiple {selected.removeAll{$0==option.label}} else {selected.append(option.label)}
                            inbox.update(row.id,q.id,selected.joined(separator:AgentQuestion.separator),choice:true)
                            if row.questions.count == 1 && !q.multiple && !q.externalOnly && !q.secret {
                                advance(q.id)
                            }
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: on ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(on ? app.accent : .secondary)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(verbatim: option.label)
                                    if !option.detail.isEmpty {
                                        Text(verbatim: option.detail).font(.callout).foregroundStyle(.secondary)
                                    }
                                }
                                Spacer()
                            }.padding(10).background(
                                on ? app.accent.opacity(0.1) : .secondary.opacity(0.07),
                                in: RoundedRectangle(cornerRadius: 10))
                        }.buttonStyle(.plain)
                    }
                    if q.externalOnly {
                        Text(t("请在原窗口核对这个问题并作答。", "Review this question and respond in the original window."))
                            .foregroundStyle(.secondary)
                    }
                    if q.allowsText {
                        let value = Binding(
                            get: {
                                let current = row.drafts[q.id] ?? ""
                                return !row.typed.contains(q.id) && !q.choices.isEmpty
                                    ? "" : current
                            }, set: { inbox.update(row.id, q.id, $0) })
                        if q.secret {
                            SecureField(t("输入回答", "Your answer"), text: value)
                                .focused($editing, equals:q.id).onSubmit { advance(q.id) }
                        } else {
                            TextField(t("输入自己的回答…", "Write your own answer…"), text: value)
                                .textFieldStyle(.roundedBorder).controlSize(.large)
                                .focused($editing, equals:q.id).onSubmit { advance(q.id) }
                        }
                    }
                }.id(q.id)
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}
