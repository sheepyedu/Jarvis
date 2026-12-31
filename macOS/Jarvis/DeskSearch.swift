import AppKit
import SwiftUI

/// Use the native field editor for selection, input methods and secure entry.
/// Only the surrounding chrome and the empty part of its hit area are custom.
struct DeskFieldStyle: TextFieldStyle {
    func _body(configuration: TextField<_Label>) -> some View {
        configuration.textFieldStyle(.plain).modifier(DeskFieldEditor())
    }
}

extension TextFieldStyle where Self == DeskFieldStyle {
    static var desk: Self { Self() }
}

private struct DeskFieldEditor: ViewModifier {
    @FocusState private var focused: Bool

    func body(content: Content) -> some View {
        content.focusEffectDisabled().focused($focused).modifier(DeskFieldSurface(focus: $focused))
    }
}

private struct DeskFieldSurface: ViewModifier {
    let focus: FocusState<Bool>.Binding
    var focusOnAppear = false
    var height: CGFloat?
    @State private var activation = 0
    @Environment(\.isEnabled) private var enabled
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        let fill = scheme == .dark ? Color.white.opacity(0.055) : Color.white.opacity(0.85)
        content
            .padding(.horizontal, 10)
            .padding(.vertical, height == nil ? 6 : 0)
            .frame(minHeight: height ?? 36, maxHeight: height)
            .background {
                // Cover only unclaimed space. The editor keeps native drag selection
                // and embedded buttons handle their own clicks.
                Button { activation += 1 } label: {
                    shape.fill(fill).contentShape(shape)
                }
                .buttonStyle(.plain)
                .focusable(false)
                .accessibilityHidden(true)
            }
            .background { DeskFieldActivation(request: activation, focusOnAppear: focusOnAppear) }
            .overlay {
                shape.strokeBorder(focus.wrappedValue ? Color.blue : Color.primary.opacity(0.13), lineWidth: 1)
                    .allowsHitTesting(false)
            }
            .pointerStyle(enabled ? .horizontalText : .default)
    }
}

/// A detached panel inherits the presenting scene's environment, including its
/// focus context. Resolve the editor in the field's own window on an inset click.
private struct DeskFieldActivation: NSViewRepresentable {
    let request: Int
    let focusOnAppear: Bool

    final class Anchor: NSView {
        var lastRequest = 0
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        func focusEditor() {
            guard let window, let root = window.contentView, !isHiddenOrHasHiddenAncestor else { return }
            let rect = convert(bounds, to: nil)
            func editor(in view: NSView) -> NSView? {
                guard !view.isHidden, rect.intersects(view.convert(view.bounds, to: nil)) else { return nil }
                if let field = view as? NSTextField, field.isEditable && field.isEnabled { return field }
                if let text = view as? NSTextView, text.isEditable && !text.isFieldEditor { return text }
                for child in view.subviews {
                    if let match = editor(in: child) { return match }
                }
                return nil
            }
            if let field = editor(in: root) { window.makeFirstResponder(field) }
        }
    }

    func makeNSView(context: Context) -> Anchor {
        let anchor = Anchor()
        if focusOnAppear { DispatchQueue.main.async { [weak anchor] in anchor?.focusEditor() } }
        return anchor
    }

    func updateNSView(_ anchor: Anchor, context: Context) {
        guard anchor.lastRequest != request else { return }
        anchor.lastRequest = request
        DispatchQueue.main.async { [weak anchor] in anchor?.focusEditor() }
    }
}

extension View {
    /// Composite searches own the focus binding so their clear and submit actions can reuse it.
    func deskSearchSurface(focus: FocusState<Bool>.Binding, focusOnAppear: Bool = false, height: CGFloat? = nil) -> some View {
        modifier(DeskFieldSurface(focus: focus, focusOnAppear: focusOnAppear, height: height))
    }

    func deskEditorField() -> some View {
        scrollContentBackground(.hidden).modifier(DeskFieldEditor())
    }

    /// Include the magnifier and clear button in the search field's click boundary.
    func deskSearchRegion(avoidsInitialFocus: Bool = false) -> some View {
        background { DeskSearchBoundary(avoidsInitialFocus: avoidsInitialFocus) }
    }
}

private struct DeskSearchBoundary: NSViewRepresentable {
    let avoidsInitialFocus: Bool

    func makeNSView(context: Context) -> Boundary {
        let view = Boundary()
        view.avoidsInitialFocus = avoidsInitialFocus
        return view
    }

    func updateNSView(_ view: Boundary, context: Context) {}

    final class Boundary: NSView {
        var avoidsInitialFocus = false
        private var monitor: Any?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        // Give Settings a neutral initial responder, without adding a Tab stop.
        override var acceptsFirstResponder: Bool { avoidsInitialFocus }
        override var canBecomeKeyView: Bool { false }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
            guard let window else { return }
            if avoidsInitialFocus { window.initialFirstResponder = self }
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
                self?.dismissIfOutside(event)
                return event
            }
        }

        private func dismissIfOutside(_ event: NSEvent) {
            guard let window, event.window === window,
                  !isHiddenOrHasHiddenAncestor,
                  let editor = window.firstResponder as? NSTextView, editor.isEditable,
                  !bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
            // A long query can extend the field editor far beyond its control.
            let field: NSView = (editor.delegate as? NSTextField) ?? editor
            let rect = convert(field.bounds, from: field)
            guard !rect.isEmpty else { return }
            guard bounds.contains(NSPoint(x: rect.midX, y: rect.midY)) else { return }
            window.makeFirstResponder(nil)
        }
    }
}
