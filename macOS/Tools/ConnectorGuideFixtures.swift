import AppKit
import SwiftUI

/// Compile with connector-guide-fixtures.sh only. This target has no launch or auth path.
@main @MainActor enum ConnectorGuideFixtures {
    static func main() async throws {
        let fm = FileManager.default
        guard CommandLine.arguments.count == 1, let prefix = ProcessInfo.processInfo.environment["ODDOT_SYNTHETIC_FIXTURE"]
        else { exit(64) }
        let base = URL(fileURLWithPath:prefix,isDirectory:true).resolvingSymlinksInPath()
        let home = base.appendingPathComponent("home",isDirectory:true)
        precondition(base.lastPathComponent.hasPrefix("OddotGuideFixtures."))
        precondition(fm.homeDirectoryForCurrentUser.resolvingSymlinksInPath().path == home.path)
        precondition(ConnectorBridge.home.resolvingSymlinksInPath().path.hasPrefix(home.path + "/"))
        precondition(!ConnectorRuntime.installed)
        let _ = NSApplication.shared
        let app = OddotStore(dataFolder:home.appendingPathComponent("desktop"))
        app.english = false
        let out = base.appendingPathComponent("out")
        let win = NSWindow(contentRect:NSRect(x:0,y:0,width:680,height:450),styleMask:.borderless,backing:.buffered,defer:false)
        win.isReleasedWhenClosed = false
        win.appearance = NSAppearance(named:.aqua)
        var names = Set<String>()
        var sources = Set<String>()
        func render<V:View>(_ id:String, _ name:String,_ body:V,_ width:CGFloat, top:CGFloat?=nil) async throws {
            precondition(id != "wechat" && (id == "oddot" || ConnectorInfo.managedSources.contains(id)))
            let path = out.appendingPathComponent(id,isDirectory:true)
            try fm.createDirectory(at:path,withIntermediateDirectories:true)
            precondition(names.insert(id+"/"+name).inserted)
            sources.insert(id)
            let view=NSHostingView(rootView:body.frame(width:width).background(Color(nsColor:.windowBackgroundColor))
                .environment(\.colorScheme,.light).environment(\.controlActiveState,.active)
                .environment(\.locale,Locale(identifier:"zh-Hans")).environmentObject(app))
            win.contentView = view
            try await Task.sleep(for:.milliseconds(110))
            view.layoutSubtreeIfNeeded()
            let size = NSSize(width:width,height:ceil(view.fittingSize.height))
            precondition(size.height > 90 && size.height < 1050 && abs(view.fittingSize.width-width)<1)
            win.setContentSize(size)
            view.frame = NSRect(origin:.zero,size:size)
            try await Task.sleep(for:.milliseconds(160))
            view.layoutSubtreeIfNeeded()
            precondition(!win.isVisible && view.bounds.size == size && ceil(view.fittingSize.height) <= size.height+1)
            let height = min(top ?? size.height,size.height)
            let rect = NSRect(x:0,y:view.isFlipped ? 0 : size.height-height,width:width,height:height)
            let rep = NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:Int(width*2),pixelsHigh:Int(height*2),
                bitsPerSample:8,samplesPerPixel:4,hasAlpha:true,isPlanar:false,colorSpaceName:.deviceRGB,
                bytesPerRow:0,bitsPerPixel:0)!
            rep.size=rect.size
            win.effectiveAppearance.performAsCurrentDrawingAppearance {view.cacheDisplay(in:rect,to:rep)}
            let png = rep.representation(using:.png,properties:[:])!
            precondition(png.count > 16000 && !win.isVisible)
            try png.write(to:path.appendingPathComponent(name+".png"),options:.atomic)
            print(id,name,Int(width),Int(height))
            fflush(stdout)
            win.contentView = nil
        }
        let hub = ConnectorHub.shared
        let catalog = ConnectorInfo.catalog
        precondition(!catalog.contains{ $0.id == "wechat" })
        func source(_ id:String) -> ConnectorInfo {
            if id == "oddot" {return .syncSettings}
            return catalog.first { $0.id==id }!
        }
        func row(_ title:String,_ detail:String = "") -> SetupRow {
            SetupRow(id:title,title:title,detail:detail)
        }
        func range(_ id:String,_ rows:[SetupRow],_ indexes:[Int],user:String?=nil,mode:Int=0,path:String="") -> ConnectorSetup {
            let chosen = Set(indexes.map{rows[$0].id})
            let reply=SetupReply(ok:true,rows:rows,selected:Array(chosen),account:user,dynamic:false)
            return ConnectorSetup(item:source(id),result:reply,selected:chosen,account:id=="x" ? "sample_user" : "",
                                  path:path,mode:mode)
        }

        // The folder indicator uses its normal scan against empty placeholder files inside the isolated home.
        for (id,files) in ["just-press-record":["sample1.m4a","sample2.m4a","sample3.m4a"],
                           "oddot-pulse":["14-05-00.m4a","16-20-00.m4a"],
                           "zoom":["sample.mp4","sample.vtt"],"tencent-meeting":["sample1.mp4","sample2.mp4"]] {
            let folder = RecordingFolder.standard(id)!
            precondition(folder.path.hasPrefix(home.path+"/"))
            try fm.createDirectory(at:folder,withIntermediateDirectories:true)
            for name in files { try Data().write(to:folder.appendingPathComponent(name)) }
            precondition(RecordingFolder(id,saved:nil)?.scan().found == files.count)
        }
        let pending = SystemPermissionStatus(probe:{.init(notifications:true,disk:.denied,calendar:false,accessibility:false)})
        try await render("oddot","permissions",PermissionChecklist(status:pending,applicationURL:URL(fileURLWithPath:"/Applications/Oddot.app"))
            .padding(24),570)
        let jobs = ["messages","whatsapp","browser","usage","calendar","github","codex","feishu","orca","claude","antigravity"]
        try await render("oddot","background",range("oddot",jobs.map{row($0)},[0,3,4,6]),580)
        try await render("calendar","request",ConnectorPanel(id:"calendar"),680)
        try await render("calendar","choose",range("calendar",[row("工作"),row("个人"),row("共享项目"),row("节假日")],[0,2]),580)
        try await render("messages","choose",range("messages",[row("项目小组","iMessage"),row("活动通知","SMS"),row("读书会","iMessage")],[0,2]),580)
        try await render("whatsapp","choose",range("whatsapp",[row("Design team"),row("Travel planning"),row("Book club")],[0]),580)
        try await render("browser","profiles",range("browser",[row("safari:Default"),row("chrome:Default"),row("chrome:Profile 1")],[0,2]),580)
        try await render("github","token",ConnectorSetup(item:source("github")),580,top:305)
        try await render("github","repositories",range("github",[row("demo-team/web","Private"),row("demo-team/docs","Public"),
            row("demo-team/sandbox","Private")],[0,1],user:"sample-user",mode:1),580)
        try await render("feishu","authorize",ConnectorSetup(item:source("feishu")),580,top:334)
        try await render("feishu","chats",range("feishu",[row("展览工作组","group"),row("设计讨论","group"),row("示例联系人","p2p")],[0,1],user:"示例用户",mode:1),580)
        try await render("notion","integration",ConnectorSetup(item:source("notion")),580,top:335)
        try await render("gmail","oauth",ConnectorSetup(item:source("gmail"),path:"desktop-client.json"),580,top:328)
        try await render("imap","mailbox",ConnectorIMAP { _ in preconditionFailure("unexpected submission") },420)
        try await render("imap","verify",ConnectorSetup(item:source("imap")),580,top:245)
        try await render("zoom","local",ConnectorSetup(item:source("zoom")),580,top:250)
        var cloud = source("zoom")
        cloud.zoomDays=7
        try await render("zoom","cloud",ConnectorSetup(item:cloud),580,top:388)
        try await render("tencent-meeting","directory",ConnectorSetup(item:source("tencent-meeting")),580,top:227)
        try await render("oddot-pulse","recordings",ConnectorPanel(id:"oddot-pulse"),680)
        try await render("just-press-record","recordings",ConnectorPanel(id:"just-press-record"),680)
        let xRows = ["post","reply","like","bookmark"].map {row($0)}
        try await render("x","archive",range("x",xRows,[0,3],user:"sample_user",path:"x-archive.zip"),580)
        try await render("eml","import",ConnectorPanel(id:"eml"),680)

        var configured = catalog
        for i in configured.indices {
            let id=configured[i].id
            configured[i].connected = true
            configured[i].lastSync=Date(timeIntervalSince1970:1797585000)
            configured[i].timing.minutes = 20
            if id=="orca" {configured[i].timing.orcaLink=true}
            if id=="antigravity" {configured[i].scheduled=true}
        }
        hub.installGuideItems(configured)
        for (id,name) in [("usage","sync"),("codex","index"),("antigravity","schedule"),("orca","connect"),
                          ("claude","index"),("eml","reread")] {
            try await render(id,name,ConnectorPanel(id:id),680)
        }
        let activity=configured.filter {["usage","browser","calendar","codex","claude","antigravity","orca"].contains($0.id)}
        try await render("usage","review", ReviewSourcesSheet(items:activity,
            initial:ReviewActivitySelection("usage,calendar,browser,codex")){_ in preconditionFailure("Unexpected save")},676)
        precondition(sources == ConnectorInfo.managedSources.subtracting(["codex-remote"]).union(["oddot"]))
        print("PASS",sources.count,"sources",names.count,"offscreen examples")
    }
}
