import SwiftUI

// The isolated find target only needs the selected tab's identity.
@MainActor final class WorkTabs {
    struct Tab { let address = UUID() }
    static let shared = WorkTabs()
    var current = Tab()
}

private struct Fixture: View {
    let scope: TranscriptFind.Scope
    let items: [TranscriptFind.Source]
    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment:.leading,spacing:8) {
                    ForEach(items,id:\.row) { item in
                        Text(verbatim:item.text).padding(8).frame(maxWidth:.infinity,alignment:.leading)
                            .background(.secondary.opacity(0.05),in:.rect(cornerRadius:8)).findRow(item.row)
                    }
                    Color.clear.frame(height:1).id("bottom")
                }.padding(12)
            }.modifier(WorkScrollFollow(proxy:proxy,target:"bottom",revision:items.count,en:false))
                .modifier(TranscriptFindPanel(scope:scope,english:false,returnFocus:{},sources:{items}))
        }.frame(width:640,height:350).background(Color(nsColor:.windowBackgroundColor)).id(scope)
    }
}

@main @MainActor enum TranscriptFindChecks {
    static func main() async throws {
        let one = TranscriptFind.Row.message(UUID())
        let two = TranscriptFind.Row.message(UUID())
        let sample = [TranscriptFind.Source(one,"🍀 Jarvis   Jarvis"),
                      TranscriptFind.Source(two,"一个 JarVis 问题"),
                      TranscriptFind.Source(.live,"还有一个 jarvis")]
        var cursor = TranscriptFind.Selection()
        cursor.load(TranscriptFind.Search(query:"JARVIS",sources:sample).matches(),keeping:nil)
        precondition(cursor.results.count == 4 && cursor.active?.location.row == one)
        cursor.step(-1)
        precondition(cursor.active?.location.row == .live)
        cursor.step(2)
        precondition(cursor.active?.location.ordinal == 1)
        cursor.load(TranscriptFind.Search(query:"jarvis",sources:sample.reversed()).matches(),keeping:cursor.active?.location)
        precondition(cursor.current == 3 && cursor.active?.location.row == one)
        precondition(TranscriptFind.Search(query:"  ",sources:sample).matches().isEmpty)
        precondition(TranscriptFind.Search(query:" jarvis ",sources:sample).matches().count == 2)
        precondition(TranscriptFind.Search(query:"一个",sources:sample).matches().count == 2)
        print("PASS literal spacing, blank query, non-ASCII, duplicate and live matches, wrap, selected occurrence retained")
        let active = WorkTabs.shared.current
        let scope = TranscriptFind.Scope.work(active.address)
        let other = TranscriptFind.Scope.home(UUID())
        TranscriptFind.Memory.save(.init(open:false,query:"核对"),for:scope)
        precondition(TranscriptFind.Memory.load(other).query.isEmpty)
        let rows = (0..<65).map { n in
            TranscriptFind.Source(.message(UUID()), n==4 || n==42 ? "第 \(n+1) 条 · 核对展厅入口的标识和动线。" : "第 \(n+1) 条 · 展览工作组进度")
        }
        let _ = NSApplication.shared
        let view = NSHostingView(rootView:Fixture(scope:scope,items:rows))
        let window = NSWindow(contentRect:NSRect(x:0,y:0,width:640,height:350),styleMask:[.borderless],backing:.buffered,defer:false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        func descendants<V:NSView>(_ base:NSView,_ type:V.Type)->V? {
            if let result = base as? V { return result }
            for child in base.subviews { if let result = descendants(child,type) { return result } }
            return nil
        }
        func settle() async throws {
            try await Task.sleep(for:.milliseconds(350))
            view.layoutSubtreeIfNeeded()
            precondition(!window.isVisible)
        }
        try await settle()
        guard let keys=descendants(view,TranscriptFindKeys.Surface.self), let scroll = descendants(view,NSScrollView.self)
        else { preconditionFailure("No offscreen find or scroll surface") }
        func key(_ text:String,_ flags:NSEvent.ModifierFlags,_ code:UInt16, handled: Bool = true) {
            let event=NSEvent.keyEvent(with:.keyDown,location:.zero,modifierFlags:flags,timestamp:0,windowNumber:0,context:nil,
                                       characters:text,charactersIgnoringModifiers:text,isARepeat:false,keyCode:code)!
            precondition(keys.handle?(event) == handled)
        }
        WorkTabs.shared.current = .init()
        key("f", [.shift,.command], 3, handled: false)
        WorkTabs.shared.current = active
        let bottom=scroll.documentVisibleRect.minY
        key("f", .command, 3, handled: false)
        key("f",[.shift,.command],3)
        try await settle()
        let first=scroll.documentVisibleRect.minY
        if let name = CommandLine.arguments.dropFirst().first,let rep=view.bitmapImageRepForCachingDisplay(in:view.bounds) {
            view.cacheDisplay(in:view.bounds,to:rep)
            try rep.representation(using:.png,properties:[:])!.write(to:URL(fileURLWithPath:name))
        }
        key("g",.command,5)
        try await settle()
        let second=scroll.documentVisibleRect.minY
        key("G",[.shift,.command],5)
        try await settle()
        let previous=scroll.documentVisibleRect.minY
        let longer = rows + [TranscriptFind.Source(.live, "核对一次新消息")]
        view.rootView = Fixture(scope:scope,items:longer)
        try await settle()
        precondition(abs(scroll.documentVisibleRect.minY - first) < 8)
        key("\u{1B}",[],53)
        try await settle()
        print("offsets",bottom,first,second,previous)
        fflush(stdout)
        precondition(bottom > second && second > first && abs(first-previous) < 8)
        precondition(!window.isVisible)
        print("PASS hidden hosted transcript, initial pin, Shift-Command-F, next, previous, parked reader during stream and Escape")
        key("f",[.shift,.command],3)
        try await settle()
        key("g",.command,5)
        try await settle()
        view.rootView = Fixture(scope:other,items:rows)
        try await settle()
        let old = TranscriptFind.Memory.load(scope)
        precondition(old.open && old.query=="核对" && old.selected?.row == rows[42].row)
        precondition(TranscriptFind.Memory.load(other).query.isEmpty)
        view.rootView = Fixture(scope:scope,items:rows)
        try await settle()
        guard let restoredScroll=descendants(view,NSScrollView.self) else { preconditionFailure("Missing restored view") }
        print("restored",restoredScroll.documentVisibleRect,restoredScroll.documentView?.frame ?? .zero)
        fflush(stdout)
        // LazyVStack estimates vary across mounts. Use the transcript’s actual bottom tolerance.
        guard let restoredDocument = restoredScroll.documentView else { preconditionFailure("Missing restored document") }
        precondition(abs(restoredDocument.frame.maxY-restoredScroll.documentVisibleRect.maxY)<=56)
        print("PASS independent tab memory, selection preserved and restored search does not scroll")
    }
}
