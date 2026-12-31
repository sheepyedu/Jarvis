import AppKit
import SwiftUI

// Synthetic NSEvents are sent only to this process's test window.
private final class ShortcutPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    // Let SwiftUI focus the test field without taking focus from another app.
    override var isKeyWindow: Bool { true }
    override var isMainWindow: Bool { true }
    override func constrainFrameRect(_ frameRect:NSRect,to screen:NSScreen?) -> NSRect { frameRect }
}

@MainActor private final class Sample:ObservableObject {
    @Published var draft="测试"
    @Published var selected=false
    var open=0,submit=0
}
private struct SampleView:View {
    @ObservedObject var sample:Sample
    @FocusState var focus:Bool
    var body:some View {
        VStack(spacing:0){
            RecentChatButton(selected:sample.selected,open:{sample.open+=1;sample.selected=true}) {
                Text("MemoraX Work").frame(width:300,height:50)
            }
            TextField("Message",text:$sample.draft,axis:.vertical)
                .lineLimit(1...3).frame(width:296,height:50)
                .focused($focus).chatReturn {sample.submit+=1}
                .onAppear {focus=true}
        }.frame(width:300,height:100)
    }
}

@main @MainActor enum ShortcutChecks {
    static func main() async throws {
        let app=NSApplication.shared
        app.setActivationPolicy(.prohibited)
        app.finishLaunching()
        let w=ShortcutPanel(contentRect:.init(x:-7000,y:-3400,width:300,height:100),
                            styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
        let sample=Sample()
        w.contentView=NSHostingView(rootView:SampleView(sample:sample))
        w.isReleasedWhenClosed=false
        w.alphaValue=0
        w.ignoresMouseEvents=true
        w.isExcludedFromWindowsMenu=true
        w.orderBack(nil)
        precondition(!app.isActive && app.keyWindow==nil)
        defer { w.orderOut(nil) }
        func wait(_ seconds:Double=0.09) async throws {try await Task.sleep(for:.seconds(seconds))}
        func click(_ count:Int,dragOut:Bool=false) async throws {
            let events:[NSEvent.EventType] = dragOut ? [.leftMouseDown,.leftMouseDragged,.leftMouseUp] : [.leftMouseDown,.leftMouseUp]
            for type in events {
                let point=NSPoint(x:120,y:dragOut && type != .leftMouseDown ? 23 : 76)
                let ev=NSEvent.mouseEvent(with:type,location:point,modifierFlags:[],timestamp:ProcessInfo.processInfo.systemUptime,windowNumber:w.windowNumber,context:nil,eventNumber:count,clickCount:count,pressure:1)!
                NSApp.sendEvent(ev)
                try await wait(0.018)
            }
        }
        func press(_ flags:NSEvent.ModifierFlags=[]) async throws {
            for type:NSEvent.EventType in [.keyDown,.keyUp] {
                let ev=NSEvent.keyEvent(with:type,location:.zero,modifierFlags:flags,timestamp:ProcessInfo.processInfo.systemUptime,windowNumber:w.windowNumber,context:nil,characters:"\r",charactersIgnoringModifiers:"\r",isARepeat:false,keyCode:36)!
                w.sendEvent(ev)
            }
            try await wait()
        }
        try await wait(0.28)
        guard w.firstResponder is NSTextView else{exit(1)}
        try await press()
        let once=sample.submit==1
        try await press(.shift)
        let newline=sample.submit==1 && sample.draft.contains("\n")
        try await press(.option)
        try await press(.control)
        let noShortcutConflict=sample.submit==1
        print("Enter",sample.submit,"once",once,"Shift newline",newline,"modified keys",noShortcutConflict)
        try await click(1,dragOut:true)
        guard sample.open==0 else{exit(3)}
        try await click(1)
        let immediate=sample.selected && sample.open==1
        try await click(2)
        try await wait()
        print("immediate",immediate,"open",sample.open)
        guard immediate,sample.open==1,once,newline,noShortcutConflict else{exit(2)}
        print("PASS native Return, Shift+Return, immediate selection, no reopen on double click")
    }
}
