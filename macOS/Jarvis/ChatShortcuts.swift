import AppKit
import SwiftUI

/// Applied only to the focused message field, never to a window or terminal.
enum ChatReturn {
    static func accepts(_ flags:NSEvent.ModifierFlags,marked:Bool,repeating:Bool)->Bool {
        !marked && !repeating && flags.intersection([.shift,.command,.option,.control]).isEmpty
    }
}

extension View {
    func chatReturn(enabled:Bool=true,perform action:@escaping ()->Void)->some View {
        modifier(ChatReturnModifier(enabled:enabled,action:action))
    }
}

// Resolve the field editor in its own window. This also handles attached sheets
// and embedded panes without registering a global key or event monitor.
private struct ChatReturnModifier:ViewModifier {
    let enabled:Bool
    let action:()->Void
    final class Reference {
        weak var anchor:NSView?
    }
    struct Anchor:NSViewRepresentable {
        let ref:Reference
        func makeNSView(context:Context)->NSView {
            let view=NSView()
            ref.anchor=view
            return view
        }
        func updateNSView(_ nsView:NSView,context:Context) {ref.anchor=nsView}
    }
    @State private var ref=Reference()
    func body(content:Content)->some View {
        content.background(Anchor(ref:ref).allowsHitTesting(false))
            .onKeyPress(.return,phases:[.down,.repeat]) { key in
            let flags=key.modifiers.intersection([.shift,.option,.command,.control])
            let editor=ref.anchor?.window?.firstResponder as? NSTextView
            if editor?.hasMarkedText()==true {return .ignored}
            if key.phase == .repeat {return .handled}
            if flags == .shift,let editor {
                editor.insertText("\n",replacementRange:editor.selectedRange())
                return .handled
            }
            guard flags.isEmpty else{return .ignored}
            let event=NSApp.currentEvent
            let down=event?.type == .keyDown
            guard ChatReturn.accepts(down ? event?.modifierFlags ?? [] : [],marked:false,
                                     repeating:down && event?.isARepeat == true) else{return .ignored}
            if enabled {action()}
            return .handled
        }.submitScope()
    }
}

/// Repeated clicks on the same selection must not reload its draft.
struct RecentChatButton<Label: View>: View {
    let selected: Bool
    let open: () -> Void
    @ViewBuilder let label: () -> Label

    var body: some View {
        Button {
            if !selected { open() }
        } label: {
            label().contentShape(Rectangle())
        }
        .deskButtonCursors(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
