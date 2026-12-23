import AppKit
import ApplicationServices

// Test helper. Only interact with buttons on the calling fixture's own windows.
guard CommandLine.arguments.count == 3, let pid = Int32(CommandLine.arguments[1]),
    pid == getppid(), CommandLine.arguments[2].hasPrefix("chat."),
    NSWorkspace.shared.frontmostApplication?.processIdentifier == pid
else { exit(3) }
let ident = CommandLine.arguments[2]
let process = AXUIElementCreateApplication(pid)
func value(_ node: AXUIElement, _ key: String) -> AnyObject? {
    var v: CFTypeRef?
    if AXUIElementCopyAttributeValue(node, key as CFString, &v) == .success { return v }
    return nil
}
func click(_ node: AXUIElement) -> Bool {
    guard let pos = value(node, "AXPosition"), let size = value(node, "AXSize") else { return false }
    var p = CGPoint.zero
    var s = CGSize.zero
    guard AXValueGetValue(pos as! AXValue, .cgPoint, &p), AXValueGetValue(size as! AXValue, .cgSize, &s),
        s.width > 0, s.height > 0
    else { return false }
    let target = CGPoint(x: p.x + s.width / 2, y: p.y + s.height / 2)
    let start = CGEvent(source: nil)?.location
    defer { if let start { CGWarpMouseCursorPosition(start) } }
    for kind in [CGEventType.mouseMoved, .leftMouseDown, .leftMouseUp] {
        guard
            let event = CGEvent(
                mouseEventSource: nil, mouseType: kind, mouseCursorPosition: target, mouseButton: .left),
            NSWorkspace.shared.frontmostApplication?.processIdentifier == pid
        else { return false }
        event.setIntegerValueField(.mouseEventClickState, value: 1)
        event.post(tap: .cghidEventTap)
        usleep(50000)
    }
    return true
}
func visit(_ node: AXUIElement, _ depth: Int) -> Bool {
    guard depth < 42 else { return false }
    if value(node, "AXIdentifier") as? String == ident, value(node, "AXRole") as? String == "AXButton" {
        return click(node)
    }
    for child in (value(node, "AXChildren") as? [AXUIElement]) ?? [] { if visit(child, depth + 1) { return true } }
    return false
}
for window in value(process, "AXWindows") as? [AXUIElement] ?? [] { if visit(window, 0) { exit(0) } }
print("missing fixture button", ident)
exit(1)
