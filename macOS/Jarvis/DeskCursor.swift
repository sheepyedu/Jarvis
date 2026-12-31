import SwiftUI

// Let SwiftUI resolve the cursor at the hit point, including when a menu,
// scroll or layout change moves a control out from under a stationary mouse.
private struct DeskControlPointer: ViewModifier {
    @Environment(\.isEnabled) private var enabled
    let actionable: Bool

    func body(content: Content) -> some View {
        content.pointerStyle(enabled && actionable ? .link : .default)
    }
}

// Apply the pointer to each button, not its container. Forward the original
// configuration so AppKit keeps its keyboard, accessibility and click behavior.
private struct DeskCursorButtonStyle<Base: PrimitiveButtonStyle>: PrimitiveButtonStyle {
    let base: Base

    func makeBody(configuration: Configuration) -> some View {
        Button(configuration).buttonStyle(base).deskHandCursor()
    }
}

extension View {
    func deskHandCursor(_ actionable: Bool = true) -> some View {
        modifier(DeskControlPointer(actionable: actionable))
    }

    func deskTextCursor() -> some View {
        pointerStyle(.horizontalText)
    }

    func deskSelectableText() -> some View {
        textSelection(.enabled).deskTextCursor()
    }

    func deskButtonCursors(_ style: some PrimitiveButtonStyle = .automatic) -> some View {
        buttonStyle(DeskCursorButtonStyle(base: style))
    }
}
