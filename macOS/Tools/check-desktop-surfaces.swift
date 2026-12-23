import AppKit
import ApplicationServices

// Structural diagnostics only. Do not read element values, titles or transcript text.
@main enum DesktopAvailability {
    static func field(_ n: AXUIElement, _ key: String) -> CFTypeRef? {
        var result: CFTypeRef?
        guard AXUIElementCopyAttributeValue(n, key as CFString, &result) == .success else { return nil }
        return result
    }
    static func main() {
        guard AXIsProcessTrusted() else {
            print("No Accessibility grant")
            exit(1)
        }
        for bundle in ["com.openai.codex", "com.google.antigravity", "com.anthropic.claudefordesktop"] {
            let sessions = NSRunningApplication.runningApplications(withBundleIdentifier: bundle)
            print(bundle, sessions.count)
            for app in sessions {
                let root = AXUIElementCreateApplication(app.processIdentifier)
                AXUIElementSetMessagingTimeout(root, 0.5)
                let manual = "AXManualAccessibility"
                let previous = field(root, manual) as? Bool
                var settable = DarwinBoolean(false)
                let code = AXUIElementIsAttributeSettable(root, manual as CFString, &settable)
                print("manual AX", previous as Any, code.rawValue, settable.boolValue)
                let request =
                    CommandLine.arguments.contains("--transient-antigravity") && bundle == "com.google.antigravity"
                    && previous == false
                var changed = false
                if request {
                    changed = AXUIElementSetAttributeValue(root, manual as CFString, kCFBooleanTrue) == .success
                    if changed {
                        print("transient", field(root, manual) as? Bool == true)
                        Thread.sleep(forTimeInterval: 4)
                    }
                }
                defer {
                    if changed {
                        let result = AXUIElementSetAttributeValue(root, manual as CFString, kCFBooleanFalse)
                        print("restored", result == .success, field(root, manual) as? Bool == previous)
                    }
                }
                for window in (field(root, "AXWindows") as? [AXUIElement]) ?? [] {
                    var queue = [window]
                    var i = 0
                    var forms = [String: Int]()
                    var web = [Int]()
                    var input = [Int]()
                    var ready = 0
                    while i < queue.count && i < 16000 {
                        let n = queue[i]
                        let role = field(n, "AXRole") as? String ?? ""
                        if role == "AXWebArea" { web.append(i) }
                        if ["AXTextArea", "AXTextField", "AXComboBox", "AXWebArea"].contains(role) {
                            var mutable = DarwinBoolean(false)
                            _ = AXUIElementIsAttributeSettable(n, "AXValue" as CFString, &mutable)
                            if mutable.boolValue {
                                input.append(i)
                                if role == "AXTextArea" {
                                    var node = n
                                    for _ in 0..<16 {
                                        guard let parent = field(node, "AXParent"),
                                            CFGetTypeID(parent) == AXUIElementGetTypeID()
                                        else { break }
                                        let par = parent as! AXUIElement
                                        let children = field(par, "AXChildren") as? [AXUIElement] ?? []
                                        let ix = children.firstIndex(where: { CFEqual($0, node) }) ?? -1
                                        let kind = field(par, "AXRole") as? String ?? ""
                                        let prior = children.prefix(max(0, ix)).map {
                                            field($0, "AXRole") as? String ?? ""
                                        }
                                        print("ancestry", kind, ix, children.count, prior.suffix(6))
                                        if kind == "AXWebArea" { break }
                                        node = par
                                    }
                                }
                            }
                        }
                        if role == "AXButton"
                            && ["发送", "Send", "Send message", "发送消息", "Send prompt"].contains(
                                field(n, "AXDescription") as? String ?? "")
                        {
                            ready += 1
                        }
                        forms[role, default: 0] += 1
                        queue.append(
                            contentsOf: ((field(n, "AXChildren") as? [AXUIElement]) ?? []).prefix(
                                max(0, 16000 - queue.count)))
                        i += 1
                    }
                    if changed { print("AX role totals", forms) }
                    print(
                        "window", field(window, "AXSubrole") as? String ?? "-", i, "web roots", web.prefix(8),
                        "mutable fields", input.prefix(8), "send controls", ready, "types",
                        forms.filter {
                            ["AXTextArea", "AXTextField", "AXComboBox", "AXWebArea", "AXSplitGroup"].contains($0.key)
                        })
                }
            }
        }
    }
}
