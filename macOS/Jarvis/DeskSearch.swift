import AppKit
import SwiftUI

extension View {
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
