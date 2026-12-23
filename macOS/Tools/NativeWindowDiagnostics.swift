import AppKit
import ApplicationServices

// Inspect accessibility structure only. Never fetch AXValue from any chat.
func attr(_ el: AXUIElement, _ k: String) -> AnyObject? {
    var result: CFTypeRef?
    guard AXUIElementCopyAttributeValue(el, k as CFString, &result) == .success else { return nil }
    return result
}
func routeType(_ raw: String) -> String {
    guard let u = URLComponents(string: raw) else { return "invalid" }
    let exposed: Set<String> = [
        "threads", "local", "chat", "conversations", "code", "index.html", "new", "thread", "session", "agent",
        "workbench.html",
    ]
    return (u.scheme ?? "-") + " "
        + u.path.split(separator: "/").map { exposed.contains(String($0)) ? String($0) : "_" }.joined(separator: "/")
        + " fragment=" + String(u.fragment != nil) + " knownParams="
        + String(
            (u.queryItems ?? []).filter {
                ["threadId", "sessionId", "chatId", "conversationId", "route", "path"].contains($0.name)
            }.map(\.name).joined(separator: ","))
}
guard AXIsProcessTrusted() else {
    print("Not authorized")
    exit(1)
}
for id in ["com.openai.codex", "com.google.antigravity", "com.anthropic.claudefordesktop"] {
    for app in NSRunningApplication.runningApplications(withBundleIdentifier: id) {
        let ax = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(ax, 0.3)
        let windows = attr(ax, "AXWindows") as? [AXUIElement] ?? []
        print(id, "windows", windows.count)
        for win in windows.prefix(4) {
            var items = [win]
            var i = 0
            var counts = [String: Int]()
            var direct = 0
            var selected = 0
            var edits = 0
            var aliases = 0
            var locators = Set<String>()
            while i < items.count && i < 3200 {
                let node = items[i]
                i += 1
                let role = attr(node, "AXRole") as? String ?? "?"
                counts[role, default: 0] += 1
                if role == "AXTextArea" {
                    var n = node
                    for index in 0..<14 {
                        guard let parent = attr(n, "AXParent") else { break }
                        n = parent as! AXUIElement
                        let roles = (attr(n, "AXChildren") as? [AXUIElement] ?? []).map {
                            attr($0, "AXRole") as? String ?? "?"
                        }
                        if roles.count > 1 && index > 2 {
                            var prior = (attr(n, "AXChildren") as? [AXUIElement] ?? []).prefix(1).map { $0 }
                            var j = 0
                            var texts = 0
                            while j < prior.count && j < 500 {
                                if attr(prior[j], "AXRole") as? String == "AXStaticText" { texts += 1 }
                                prior += attr(prior[j], "AXChildren") as? [AXUIElement] ?? []
                                j += 1
                            }
                            print("conversation group", index, "total", j, "static", texts)
                        }
                        if attr(n, "AXRole") as? String == "AXWebArea" { break }
                    }
                }
                if role == "AXButton", let d = attr(node, "AXDescription") as? String,
                    [
                        "Send", "Send message", "Stop", "Send prompt", "发送", "发送消息", "停止", "停止生成", "停止响应",
                        "Stop generating", "Stop response", "Queue message", "排队",
                    ].contains(d)
                {
                    print("Action", d)
                }

                if ["AXWindow", "AXWebArea", "AXGroup", "AXScrollArea"].contains(role) {
                    if let url = attr(node, "AXURL") as? URL { locators.insert(routeType(url.absoluteString)) }
                    if let path = attr(node, "AXDocument") as? String { locators.insert(routeType(path)) }
                }
                if let identifier = (attr(node, "AXDOMIdentifier") ?? attr(node, "AXIdentifier")) as? String,
                    !identifier.isEmpty
                {
                    aliases += 1
                    if identifier.range(of: #"[a-zA-Z0-9-]{16,}"#, options: .regularExpression) != nil {
                        direct += 1
                        let prefix = identifier.split(separator: "-").prefix(3).filter {
                            [
                                "chat", "thread", "sidebar", "group", "message", "conversation", "prompt", "editor",
                                "composer", "session", "input", "codex", "worktree", "title", "menu", "button",
                                "turn",
                            ].contains($0.lowercased())
                        }
                        print(
                            role, "id-shape", prefix.joined(separator: "-"), identifier.count,
                            identifier.range(of: #"[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-"#, options: .regularExpression)
                                != nil)
                    }
                }
                if attr(node, "AXSelected") as? Bool == true { selected += 1 }
                if role == "AXTextArea" || role == "AXTextField" {
                    var okay = DarwinBoolean(false)
                    if AXUIElementIsAttributeSettable(node, "AXValue" as CFString, &okay) == .success
                        && okay.boolValue
                    {
                        edits += 1
                    }
                }
                items += attr(node, "AXChildren") as? [AXUIElement] ?? []
            }
            print(
                attr(win, "AXSubrole") as? String ?? "-", i, counts, locators, "IDs", aliases, direct, "selected",
                selected, "settable", edits)
        }
    }
}
