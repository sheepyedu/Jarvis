import AppKit
import SwiftUI

// Synthetic NSEvents are sent only to this process's test window.
@MainActor private final class Sample:ObservableObject {
    @Published var draft="测试"
    var open=0,rename=0,submit=0
}
private struct SampleView:View {
    @ObservedObject var sample:Sample
    @FocusState var focus:Bool
    var body:some View {
        VStack(spacing:0){
            Button {sample.open+=1} label:{Text("Jarvis").frame(width:300,height:50)}
                .buttonStyle(RecentChatStyle(rename:{sample.rename+=1},renameLabel:"Rename"))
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
        app.setActivationPolicy(.accessory)
        let w=NSWindow(contentRect:.init(x:0,y:0,width:300,height:100),styleMask:[.titled],backing:.buffered,defer:false)
        let sample=Sample()
        w.contentView=NSHostingView(rootView:SampleView(sample:sample))
        w.isReleasedWhenClosed=false
        w.title="Jarvis test"
        w.alphaValue=0.01
        w.orderBack(nil)
        w.makeKey()
        defer { w.orderOut(nil) }
        func wait(_ seconds:Double=0.09) async throws {try await Task.sleep(for:.seconds(seconds))}
        func click(_ count:Int) async throws {
            for type:NSEvent.EventType in [.leftMouseDown,.leftMouseUp] {
                let ev=NSEvent.mouseEvent(with:type,location:.init(x:120,y:76),modifierFlags:[],timestamp:ProcessInfo.processInfo.systemUptime,windowNumber:w.windowNumber,context:nil,eventNumber:count,clickCount:count,pressure:1)!
                NSApp.sendEvent(ev)
                try await wait(0.018)
            }
        }
        func press(_ flags:NSEvent.ModifierFlags=[]) async throws {
            for type:NSEvent.EventType in [.keyDown,.keyUp] {
                let ev=NSEvent.keyEvent(with:type,location:.zero,modifierFlags:flags,timestamp:ProcessInfo.processInfo.systemUptime,windowNumber:w.windowNumber,context:nil,characters:"\r",charactersIgnoringModifiers:"\r",isARepeat:false,keyCode:36)!
                NSApp.sendEvent(ev)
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
        try await click(1)
        try await wait(NSEvent.doubleClickInterval+0.15)
        let single=sample.open==1 && sample.rename==0
        try await click(1)
        try await click(2)
        try await wait(NSEvent.doubleClickInterval+0.15)
        let double=sample.open==1 && sample.rename==1
        print("single",single,"open",sample.open,"rename",sample.rename)
        guard single,double,once,newline,noShortcutConflict else{exit(2)}
        print("PASS native Return, Shift+Return, single click, double click without opening")
    }
}
