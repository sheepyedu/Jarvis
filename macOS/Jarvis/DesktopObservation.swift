import AppKit
import ApplicationServices

/// Desktop clients own their transcripts. Snapshots update a temporary bubble only.
/// Only the existing nonce/receipt check in NativeDestinations can finish a task.
@MainActor final class DesktopObservation {
    let destination: ReplyDestination?
    private let active: () -> Bool
    private let publish: (String) -> Void
    private var form: DesktopQuestionForm?
    private var formID: UUID?
    private var marker = ""
    private var previous = ""
    init(destination: ReplyDestination?, active: @escaping () -> Bool, publish: @escaping (String) -> Void) {
        self.destination = destination
        self.active = active
        self.publish = publish
    }
    func close() {
        if let formID { AgentQuestions.shared.dismiss(formID) }
        formID = nil
        form = nil
    }
    var trace: ((WorkJournal)->Void)?
    func receive(_ value:String,journal:WorkJournal) {
        guard active() else{return}
        trace?(journal)
        partial(value)
    }
    private func partial(_ text: String) {
        guard text != previous, active() else { return }
        previous = text
        publish(text)
    }
    func orca(_ rows: [WorkLine], key: String) {
        guard active(), let start = rows.lastIndex(where: { $0.mine && $0.text.contains("[Jarvis \(key)]") }) else {
            return
        }
        let body = rows.dropFirst(start + 1)
        guard !body.contains(where: { $0.mine }) else { return }
        partial(DesktopRoute.visiblePart(body.map(\.text).joined(separator: "\n"), key: key))
    }
    func update(_ body: String, key: String, route: DesktopRoute, cursor: DesktopRoute.Cursor) {
        guard active(), cursor.key == key, !cursor.writing else { return }
        if marker != key {
            close()
            marker = key
            partial("")
        }
        guard route.provider == .codex, let destination else {
            partial(body)
            return
        }
        guard let current = DesktopQuestionForm.find(in: route) else {
            close()
            partial(body)
            return
        }
        // Do not copy a questionnaire or the user's edit buffer into the model's stream.
        if let start = body.range(of: current.question.title) {
            partial(String(body[..<start.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines))
        }
        guard form?.same(as: current) != true else { return }
        close()
        let id = UUID()
        form = current
        formID = id
        AgentQuestions.shared.show(
            .init(
                id: id, destination: destination, questions: [current.question],
                respond: {
                    [weak self, weak cursor] values in
                    guard let self, self.formID == id, self.active(), let cursor, !cursor.writing, cursor.key == key
                    else { return false }
                    let value = values[current.question.id] ?? ""
                    var sameTurn = false
                    do {
                        guard try route.response(key, preview: { _ in sameTurn = true }) == nil, sameTurn,
                            let fresh = DesktopQuestionForm.find(in: route), current.same(as: fresh)
                        else { return false }
                        return await fresh.submit(value, route: route) {
                            guard self.active(), self.formID == id, !cursor.writing, cursor.key == key else {
                                return false
                            }
                            var matches = false
                            do {
                                return try route.response(key, preview: { _ in matches = true }) == nil && matches
                            } catch { return false }
                        }
                    } catch { return false }
                }))
    }
}

/// Recognize dedicated Codex forms only. No keyboard shortcuts, clipboard or global Send button.
/// An ambiguous panel is opened at its source, never treated as consent for a command.
@MainActor struct DesktopQuestionForm {
    let container: AXUIElement
    let question: AgentQuestion
    let options: [AXUIElement]
    let entry: AXUIElement?
    let send: AXUIElement?
    func same(as other: Self) -> Bool {
        CFEqual(container, other.container) && question == other.question
    }
    static func label(_ item: AXUIElement) -> String {
        for key in ["AXTitle", "AXDescription", "AXValue"] {
            let text = DesktopRoute.string(item, key).trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty { return text }
        }
        return ""
    }
    static func find(in target: DesktopRoute) -> Self? {
        let route = target.firstTurn?.pinned ?? target
        guard route.provider == .codex else { return nil }
        // Scan the current editor surface first. Avoid repeatedly walking the history
        // and sidebar when the client exposes a separate composer.
        let input = route.anchor?.input ?? target.firstTurn?.editor
        var root = route.content
        if let input, let anchor = route.anchor {
            var node = input
            for _ in 0..<12 {
                guard let ref = DesktopRoute.attribute(node, "AXParent"), CFGetTypeID(ref) == AXUIElementGetTypeID()
                else { break }
                let parent = ref as! AXUIElement
                if CFEqual(parent, route.content) { break }
                if (DesktopRoute.attribute(parent, "AXChildren") as? [AXUIElement] ?? []).contains(where: {
                    CFEqual($0, anchor.conversation)
                }) {
                    root = parent
                    break
                }
                node = parent
            }
        }
        let nodes = DesktopRoute.walk(root, limit: 2200)
        return identify(nodes, composer: input)
    }
    static func identify(_ nodes: [AXUIElement], composer: AXUIElement?) -> Self? {
        let role: (AXUIElement) -> String = { DesktopRoute.string($0, "AXRole") }
        let submitNames: Set<String> = [
            "submit answers", "submit answer", "send answers", "send answer", "submit", "next question", "next",
            "提交回答", "提交答案", "提交", "发送回答", "下一题", "下一个问题", "下一步",
        ]
        let groups: Set<String> = [
            "question", "questions", "user input", "request user input", "questionnaire", "提问", "问题", "回答问题",
            "需要用户输入", "等待回答",
        ]
        var result: Self?
        for button in nodes where role(button) == "AXButton" && submitNames.contains(label(button).lowercased()) {
            var candidate = button
            for _ in 0..<7 {
                guard let ref = DesktopRoute.attribute(candidate, "AXParent"),
                    CFGetTypeID(ref) == AXUIElementGetTypeID()
                else { break }
                candidate = ref as! AXUIElement
                guard !["AXWebArea", "AXWindow", "AXApplication"].contains(role(candidate)) else { break }
                let items = DesktopRoute.walk(candidate, limit: 96)
                guard items.count < 96 else { break }
                if let composer, items.contains(where: { CFEqual($0, composer) }) { break }
                let fields = items.filter { ["AXTextField", "AXTextArea"].contains(role($0)) }
                let radios = items.filter { role($0) == "AXRadioButton" }
                let lines = items.filter { role($0) == "AXStaticText" }.map(label).filter { !$0.isEmpty }
                let headings = items.filter { role($0) == "AXHeading" }.map(label).filter { !$0.isEmpty }
                let title = (headings + lines).first(where: { $0.hasSuffix("?") || $0.hasSuffix("？") })
                let named =
                    groups.contains(label(candidate).lowercased())
                    || (DesktopRoute.attribute(candidate, "AXDOMClassList") as? [String] ?? []).contains(where: {
                        $0.contains("request-user-input")
                    })
                let specific = [
                    "提交回答", "提交答案", "发送回答", "send answer", "send answers", "submit answers", "submit answer",
                ].contains(
                    label(button).lowercased())
                guard named || specific || (!radios.isEmpty && title != nil) else { continue }
                guard let text = title ?? (named || specific ? (headings + lines).first : nil), text.count > 1 else {
                    continue
                }
                let labels = radios.map(label)
                let controls = items.filter { role($0) == "AXButton" && !CFEqual($0, button) }.map {
                    label($0).lowercased()
                }
                let unknown = controls.contains(where: {
                    !["cancel", "取消", "skip", "跳过", "back", "上一步", "previous", "上一题"].contains($0)
                })
                let supported =
                    !unknown && (named || specific || !radios.isEmpty) && fields.count <= 1
                    && (!radios.isEmpty || !fields.isEmpty) && !labels.contains("")
                    && labels.count == Set(labels).count
                    && !fields.contains(where: { DesktopRoute.string($0, "AXSubrole") == "AXSecureTextField" })
                    && !labels.contains(where: {
                        ["allow", "deny", "approve", "允许", "批准", "拒绝", "yes, proceed"].contains($0.lowercased())
                    })
                let question = AgentQuestion(
                    id: "desktop", title: text, choices: supported ? labels.map { .init(label: $0, detail: "") } : [],
                    allowsText: supported && fields.count == 1)
                guard result == nil else { return nil }
                result = Self(
                    container: candidate, question: question, options: radios, entry: fields.first,
                    send: supported ? button : nil)
                break
            }
        }
        if let result { return result }
        // Some desktop builds expose only a question panel with custom controls.
        // Notify on an explicit form, and route the user back without guessing an action.
        for candidate in nodes where ["AXGroup", "AXDialog", "AXRadioGroup"].contains(role(candidate)) {
            let name = DesktopRoute.string(candidate, "AXDescription").lowercased()
            guard groups.contains(name) || name.hasPrefix("codex needs your input") || name.hasPrefix("需要你回答") else {
                continue
            }
            let items = DesktopRoute.walk(candidate, limit: 96)
            guard items.count < 96,
                items.contains(where: { ["AXButton", "AXRadioButton", "AXTextField"].contains(role($0)) }),
                let text = items.filter({ ["AXHeading", "AXStaticText"].contains(role($0)) }).map(label).first(
                    where: { $0.hasSuffix("?") || $0.hasSuffix("？") })
            else { continue }
            return Self(
                container: candidate,
                question: AgentQuestion(id: "desktop", title: text, choices: [], allowsText: false),
                options: [], entry: nil, send: nil)
        }
        return nil
    }
    func submit(_ answer: String, route: DesktopRoute, valid: () -> Bool) async -> Bool {
        guard let app = NSRunningApplication(processIdentifier: route.pid),
            app.bundleIdentifier == route.provider.applicationIdentifier
        else { return false }
        guard let send else {
            guard AXUIElementPerformAction(route.window, kAXRaiseAction as CFString) == .success else { return false }
            return app.activate()
        }
        guard question.accepts(answer), entry.map({ DesktopRoute.string($0, "AXValue").isEmpty }) ?? true else {
            return false
        }
        let verified: () -> Bool
        if let index = question.choices.firstIndex(where: { $0.label == answer }) {
            let control = options[index]
            if DesktopRoute.attribute(control, "AXValue") as? Int != 1 {
                guard AXUIElementPerformAction(control, kAXPressAction as CFString) == .success else { return false }
            }
            verified = { DesktopRoute.attribute(control, "AXValue") as? Int == 1 }
        } else if let entry {
            guard !options.contains(where: { DesktopRoute.attribute($0, "AXValue") as? Int == 1 }) else {
                return false
            }
            _ = AXUIElementSetAttributeValue(entry, kAXFocusedAttribute as CFString, kCFBooleanTrue)
            try? await Task.sleep(for: .milliseconds(80))
            guard valid(), DesktopRoute.string(entry, "AXValue").isEmpty,
                AXUIElementSetAttributeValue(entry, kAXValueAttribute as CFString, answer as CFString) == .success
            else { return false }
            verified = { DesktopRoute.string(entry, "AXValue") == answer }
        } else {
            return false
        }
        for _ in 0..<12 {
            if verified() { break }
            do { try await Task.sleep(for: .milliseconds(45)) } catch { return false }
        }
        guard verified(), valid(), let live = Self.find(in: route), same(as: live), let control = live.send,
            CFEqual(control, send),
            DesktopRoute.attribute(control, "AXEnabled") as? Bool != false, verified()
        else { return false }
        return AXUIElementPerformAction(control, kAXPressAction as CFString) == .success
    }
}
