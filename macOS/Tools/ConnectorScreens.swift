import SwiftUI
import AppKit

@main struct ConnectorScreens {
    @MainActor static func main() async throws {
        let app=NSApplication.shared
        app.setActivationPolicy(.accessory)
        let temp=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer{try? FileManager.default.removeItem(at:temp)}
        let store=JarvisStore(dataFolder:temp)
        store.english=false
        let out=URL(fileURLWithPath:CommandLine.arguments[1])
        try FileManager.default.createDirectory(at:out,withIntermediateDirectories:true)
        func render<V:View>(_ name:String,_ v:V,_ w:Int=580,_ h:Int=500) async throws {
            let rect=NSRect(x:0,y:0,width:w,height:h)
            let win=NSWindow(contentRect:rect,styleMask:.borderless,backing:.buffered,defer:false)
            win.isReleasedWhenClosed=false
            win.appearance=NSAppearance(named:name.hasSuffix("dark") ? .darkAqua:.aqua)
            let view=NSHostingView(rootView:v.environmentObject(store).frame(width:rect.width,height:rect.height).background(Color(nsColor:.windowBackgroundColor)))
            win.contentView=view
            view.frame=rect
            try await Task.sleep(for:.milliseconds(280))
            view.layoutSubtreeIfNeeded()
            let rep=NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:2*w,pixelsHigh:2*h,bitsPerSample:8,samplesPerPixel:4,hasAlpha:true,isPlanar:false,colorSpaceName:.deviceRGB,bytesPerRow:0,bitsPerPixel:0)!
            rep.size=rect.size
            win.effectiveAppearance.performAsCurrentDrawingAppearance{view.cacheDisplay(in:view.bounds,to:rep)}
            try rep.representation(using:.png,properties:[:])!.write(to:out.appendingPathComponent(name+".png"))
            win.close()
        }
        let args=WorkBridge.arguments(.codex,access:.restricted,assistant:true)
        let c=ConnectorAI(url:"https://api.example.org/v1",model:"demo",key:"test-only")
        let a=try c.route(args)
        precondition(a.contains(c.model) && !a.joined().contains(c.key) && a.last=="-")
        precondition(!ConnectorAI(url:"https://user@other.example",model:"demo",key:"demo").valid)
        precondition(!ConnectorAI(url:"http://example.org",model:"demo",key:"demo").valid)
        precondition(!ConnectorAI(url:c.url,model:"test\n-injection",key:"demo").valid)
        precondition((try? c.route(["app-server"]))==nil)
        let root=temp.appendingPathComponent("Library/Application Support/Jarvis")
        let suite="local.jarvis.guides."+UUID().uuidString
        let defaults=UserDefaults(suiteName:suite)!
        defer { defaults.removePersistentDomain(forName:suite) }
        let hub=ConnectorHub(defaults:defaults,root:root)
        hub.refresh()
        while hub.refreshing { try await Task.sleep(for:.milliseconds(15)) }
        try await render("overview",ConnectorsView(hub:hub).padding(22),1010,914)
        for id in ["messages","whatsapp","browser","feishu","github"] {
            let folder=root.appendingPathComponent(id)
            try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
            try Data("{}".utf8).write(to:folder.appendingPathComponent("settings.json"))
            let stamp=Int(Date().timeIntervalSince1970)-360
            try JSONSerialization.data(withJSONObject:["ok":true,"time":stamp,"last_ok":stamp]).write(to:folder.appendingPathComponent(id=="browser" ? "background.json":"status.json"))
        }
        hub.refresh()
        while hub.refreshing { try await Task.sleep(for:.milliseconds(15)) }
        try await render("individual-dark",ConnectorsView(hub:hub).padding(22),940,480)
        try await render("compact",ConnectorsView(hub:hub).padding(14),730,520)
        try await render("settings",ConnectorPanel(id:"jarvis"),720,624)
        try await render("guide",ConnectorPanel(id:"browser"),720,624)
        try await render("agent",ConnectorPanel(id:"github",agent:true),720,624)
        try await render("ai",ConnectorAIView(),540,570)
        for id in ["gmail","github","feishu","notion","zoom","tencent-meeting","x","calendar","browser","messages","jarvis"]{
            let item=ConnectorInfo.catalog.first{$0.id==id} ?? .syncSettings
            let sample=["browser":["chrome:Default","chrome:Profile 1","safari:Default"],"calendar":["工作","个人","节假日"],"messages":["项目小组","家人","读书会"],"jarvis":["messages","whatsapp","browser","usage","calendar","github","codex","orca","claude","antigravity","feishu"],"x":["post","reply","like","bookmark","history"]][id]
            let rows=sample?.map{SetupRow(id:$0,title:$0,detail:"")}
            let selected=Set(sample?.prefix(1) ?? [])
            let model=ConnectorSetup(item:item,result:rows.map{SetupReply(ok:true,rows:$0)},selected:selected)
            try await render(id,model)
        }
        store.english=true
        try await render("dark",ConnectorPanel(id:"gmail",agent:true),720,624)
        try await render("english",ConnectorsView(hub:hub).padding(14),730,520)
        print("Rendered privacy-safe SwiftUI fixtures. API settings validation passed.")
    }
}
