import AppKit
import SwiftUI

/// The guide reader receives exactly the same markup, assets and language as the app. No
/// button is clicked and no app is opened. The live HTTP checks are opt-in in the shell test.
@main @MainActor enum ConnectorWalkthroughChecks {
    static let examples: Set<String> = ["gmail","tencent-meeting","github","imap","claude"]
    static let official: Set<String> = ["console.cloud.google.com","myaccount.google.com","developers.google.com","support.google.com",
        "support.apple.com","account.apple.com","support.microsoft.com","github.com","docs.github.com",
        "app.notion.com","www.notion.com","notion.so","www.notion.so","developers.notion.com",
        "open.feishu.cn","marketplace.zoom.us","support.zoom.com","meeting.tencent.com","x.com",
        "help.x.com","developer.chrome.com","mail.qq.com","email.163.com","help.mail.126.com"]
    static let sources: Set<String> = ["feishu","notion","gmail","calendar","github","jarvis-pulse","just-press-record","whatsapp",
        "messages","browser","x","zoom","tencent-meeting","usage","codex","claude","antigravity","orca","imap","eml","jarvis"]
    static var errors = [String]()
    static func check(_ ok:Bool,_ explanation:String) {
        if !ok { errors.append(explanation); print("FAIL",explanation);fflush(stdout) }
    }
    static func validate(_ url:String, source:String) {
        guard let value = URLComponents(string:url), value.url != nil, value.user == nil,
              value.password == nil, value.port == nil, !url.contains(where:\.isWhitespace) else {
            check(false,"Malformed link in "+source);return
        }
        if value.scheme == "https" {
            check(official.contains(value.host ?? ""),"Review link host in "+source)
        } else {
            check(value.scheme == "x-apple.systempreferences" && value.host == nil &&
                  value.path == "com.apple.preference.security" &&
                  [nil,"Privacy_AllFiles","Privacy_Calendars","Privacy_Accessibility"].contains(value.query),
                  "Unexpected settings pane in "+source)
        }
    }

    /// Independent parser. Only an actual numbered step in the first action section qualifies.
    static func instructions(_ text:String,english:Bool,source:String) -> [Int:String] {
        var active=false
        var steps=[Int:String]()
        for line in text.components(separatedBy:"\n") {
            if line.hasPrefix("## ") {
                if active {break}
                active = line == (english ? "## What to do" : "## 用户操作")
            }
            guard active,let boundary=line.range(of:". "),let number=Int(line[..<boundary.lowerBound]) else {continue}
            check(number == steps.count+1 && steps[number] == nil,"Missing or repeated step \(number) in "+source)
            steps[number] = line
        }
        check(!steps.isEmpty,"No actions in "+source)
        return steps
    }

    /// These semantic checks are independent of the numbered registration table.
    /// A newly inserted paragraph must not silently shift a picture onto the wrong action.
    static func titlesMatch(_ id:String,step:String,english:Bool) -> Bool {
        let terms:[String:([String],[String])] = [
            "calendar/request":(["日历授权","日历权限"],["allow calendar","calendar access"]),
            "calendar/choose":(["读取范围","勾选日历"],["load choices","select calendars"]),
            "browser/profiles":(["Chrome","Safari"],["chrome","safari"]),
            "messages/choose":(["搜索","勾选"],["search","select"]),
            "whatsapp/choose":(["搜索","勾选"],["search","select"]),
            "github/token":(["personal access token","令牌"],["personal access token","token"]),
            "github/repositories":(["读取范围","勾选"],["load choices","select"]),
            "feishu/authorize":(["用户令牌","access token","浏览器授权"],["user token","access token","authorize in browser"]),
            "feishu/chats":(["读取范围","勾选"],["load choices","select"]),
            "notion/integration":(["integration token","密钥"],["integration token","token"]),
            "gmail/oauth":(["选择文件","使用 Google 登录","JSON","应用专用密码"],["choose file","sign in with google","json","app password"]),
            "imap/mailbox":(["服务器","登录名","邮箱地址"],["server","username","address"]),
            "imap/verify":(["后台授权"],["background access"]),
            "zoom/local":(["录制","目录","Zoom"],["recording","folder","zoom"]),
            "zoom/cloud":(["云端","Client ID"],["cloud","client id"]),
            "tencent-meeting/directory":(["目录","文件夹"],["folder","location"]),
            "jarvis-pulse/recordings":(["目录","待办","文件数量","片段"],["folder","to-do","clip","count"]),
            "just-press-record/recordings":(["目录","文件数量"],["folder","count"]),
            "eml/import":(["导入 EML"],["import eml"]),
            "eml/reread":(["按需同步","重读","再次读取","定时同步","同一"],["import result","reread","same file","sync"]),
            "x/archive":(["ZIP"],["zip"]),
            "usage/sync":(["同步"],["sync"]),
            "usage/confirm":(["立即同步","弹窗"],["sync now","confirm"]),
            "claude/confirm":(["立即同步","弹窗"],["sync now","confirm"]),
            "antigravity/confirm":(["立即同步","弹窗"],["sync now","confirm"]),
            "usage/review":(["复盘","活动分布"],["review","activity"]),
            "codex/index":(["同步"],["sync"]),
            "claude/index":(["同步"],["sync"]),
            "antigravity/schedule":(["同步","间隔"],["sync","interval"]),
            "orca/connect":(["连接 Orca"],["connect orca"]),
            "jarvis/permissions":(["权限","系统设置"],["permission","system settings"]),
            "jarvis/background":(["后台同步"],["background sync"])
        ]
        guard let list=terms[id] else {return true}
        return (english ? list.1 : list.0).contains {step.localizedCaseInsensitiveContains($0)}
    }
    static func verifyImage(_ art:ConnectorIllustration, base:URL) {
        guard let image=art.picture, image.isValid,
              let bitmap=image.cgImage(forProposedRect:nil,context:nil,hints:nil) else {
            check(false,"Missing NSImage for "+art.id);return
        }
        let file=base.appendingPathComponent("GuideImages/"+art.id+".png")
        check(file.path == file.resolvingSymlinksInPath().path,"Symlinked asset "+art.id)
        check(bitmap.width>=120 && bitmap.height>=60,"Tiny image "+art.id)
        if art.id.hasSuffix("/confirm") {
            check(bitmap.width < 600 && bitmap.height < 440,"Confirmation still includes whole app window "+art.id)
        }
        let color=CGColorSpaceCreateDeviceRGB()
        guard let preview=CGContext(data:nil,width:80,height:64,bitsPerComponent:8,bytesPerRow:320,
                                    space:color,bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue),
              let pixels=preview.data?.assumingMemoryBound(to:UInt8.self) else {check(false,"Image staging "+art.id);return}
        preview.draw(bitmap,in:CGRect(x:0,y:0,width:80,height:64))
        var values=Set<Int>()
        for i in stride(from:0,to:80*64*4,by:4) where pixels[i+3]>100 {
            values.insert(Int(pixels[i])+Int(pixels[i+1])+Int(pixels[i+2]))
        }
        check(values.count>6,"Blank or transparent image "+art.id)
    }

    static func main() async throws {
        guard let dir=ProcessInfo.processInfo.environment["JARVIS_SYNTHETIC_FIXTURE"],
              let base=Bundle.main.resourceURL?.resolvingSymlinksInPath(), CommandLine.arguments.count==2 else {exit(64)}
        let temp=URL(fileURLWithPath:dir,isDirectory:true).resolvingSymlinksInPath()
        precondition(temp.lastPathComponent.hasPrefix("JarvisGuideWalkthrough.") && base.path.hasPrefix(temp.path+"/"))
        let home=FileManager.default.homeDirectoryForCurrentUser.resolvingSymlinksInPath()
        precondition(home.path == temp.appendingPathComponent("home").path)
        let out=URL(fileURLWithPath:CommandLine.arguments[1],isDirectory:true)
        let _ = NSApplication.shared
        let app=JarvisStore(dataFolder:home.appendingPathComponent("test"))
        let window=NSWindow(contentRect:NSRect(x:0,y:0,width:708,height:680),styleMask:.borderless,backing:.buffered,defer:false)
        window.isReleasedWhenClosed=false
        window.appearance=NSAppearance(named:.aqua)
        let fm=FileManager.default
        let docs=base.appendingPathComponent("Guides")
        let folderIDs=try fm.contentsOfDirectory(at:docs,includingPropertiesForKeys:nil,options:.skipsHiddenFiles).map(\.lastPathComponent)
        // Remote Codex ships a text-only guide with no walkthrough figures or links.
        let builtIns = sources.union(["codex-remote"])
        check(Set(folderIDs)==builtIns,"Unexpected built-in guides")
        check(Set(ConnectorWalkthrough.figures.keys)==sources,"Missing or unknown guide registrations")
        check(Set(ConnectorGuideLinks.sites.keys).union(ConnectorGuideLinks.clients.keys)==sources,
              "Every guide should declare a trusted site, settings panel, or optional local application")
        var mappings=[String](),urls=[String](),applications=[String]()
        var decoded=Set<String>()
        var renders=0, embedded=0, agentCount=0
        for (id,rows) in ConnectorGuideLinks.sites {
            check(sources.contains(id) && Set(rows.map(\.target)).count==rows.count,"Invalid or duplicate links in "+id)
            for row in rows {
                check(!row.en.isEmpty && !row.zh.isEmpty,"Missing bilingual link label in "+id)
                validate(row.target,source:id)
                urls.append(id+"\t"+row.target)
            }
        }
        for (id,identifier) in ConnectorGuideLinks.clients {
            check(sources.contains(id) && identifier.contains(".") && !identifier.contains("/"),"Unknown application for "+id)
            let found=NSWorkspace.shared.urlForApplication(withBundleIdentifier:identifier) != nil
            applications.append(id+"\t"+identifier+"\t"+(found ? "available" : "hidden-unavailable"))
        }
        try (urls.sorted().joined(separator:"\n")+"\n").write(to:out.appendingPathComponent("links.tsv"),atomically:true,encoding:.utf8)
        try (applications.sorted().joined(separator:"\n")+"\n").write(to:out.appendingPathComponent("clients.tsv"),atomically:true,encoding:.utf8)
        func measure<V:View>(_ component:V,_ page:String?=nil, width:CGFloat=664) async throws -> CGFloat {
            let content=component.frame(width:width,alignment:.leading).fixedSize(horizontal:false,vertical:true)
                .padding(22).background(Color(nsColor:.windowBackgroundColor))
                .environment(\.locale,app.locale).environment(\.colorScheme,.light)
                .environment(\.controlActiveState,.active).environmentObject(app)
            let view=NSHostingView(rootView:content)
            window.contentView=view
            try await Task.sleep(for:.milliseconds(page == nil ? 12:60))
            view.layoutSubtreeIfNeeded()
            let size=NSSize(width:width+44,height:ceil(view.fittingSize.height))
            check(size.height>42 && size.height<=12500 && abs(view.fittingSize.width-size.width)<1,"View bounds "+(page ?? "sample"))
            window.setContentSize(size)
            view.frame=NSRect(origin:.zero,size:size)
            try await Task.sleep(for:.milliseconds(page == nil ? 14:90))
            view.layoutSubtreeIfNeeded()
            precondition(!window.isVisible && !NSApplication.shared.windows.contains(where:\.isVisible))
            check(view.bounds.size==size && ceil(view.fittingSize.height)<=size.height+1,"Clipping "+(page ?? "sample"))
            if page?.hasPrefix("apple-notes-")==true {
                // Synthetic events are local to this hidden fixture window only.
                window.acceptsMouseMovedEvents=true
                let start=view.fittingSize
                for i in 0..<48 {
                    let position=NSPoint(x:i.isMultiple(of:2) ? 46:size.width-46,
                                         y:25+CGFloat(i)*(size.height-50)/47)
                    if let event=NSEvent.mouseEvent(with:.mouseMoved,location:position,modifierFlags:[],
                         timestamp:ProcessInfo.processInfo.systemUptime,windowNumber:window.windowNumber,
                         context:nil,eventNumber:i,clickCount:0,pressure:0) {window.sendEvent(event)}
                    try await Task.sleep(for:.milliseconds(5))
                    view.layoutSubtreeIfNeeded()
                    check(view.fittingSize==start,"Notes guide moved at event \(i)")
                }
            }
            if let page {
                let rep=NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:Int(size.width*2),pixelsHigh:Int(size.height*2),
                    bitsPerSample:8,samplesPerPixel:4,hasAlpha:true,isPlanar:false,colorSpaceName:.deviceRGB,bytesPerRow:0,bitsPerPixel:0)!
                rep.size=size
                window.effectiveAppearance.performAsCurrentDrawingAppearance {view.cacheDisplay(in:view.bounds,to:rep)}
                let data=rep.representation(using:.png,properties:[:])!
                check(data.count>25000,"Empty rendered page "+page)
                try data.write(to:out.appendingPathComponent(page+".png"),options:.atomic)
            }
            window.contentView=nil
            return size.height
        }
        for english in [false,true] {
            app.english=english
            let lang=english ? "en":"zh-Hans"
            for role in ["human", "agent"] {
                let file = docs.appendingPathComponent("codex-remote/" + lang + "-" + role + ".md")
                let guide = try String(contentsOf: file, encoding: .utf8)
                let source = role == "human" ? "codex-remote" : nil
                check(ConnectorWalkthrough.parts(guide, source: source).allSatisfy { $0.figure == nil }, "Unexpected remote artwork")
                _ = try await measure(ConnectorGuide(text: guide, raw: false, source: source))
                if role == "human" { renders += 1 } else { agentCount += 1 }
            }
            let file=base.appendingPathComponent("SourceGuides/apple-notes/"+lang+"-human.md")
            let text=try String(contentsOf:file,encoding:.utf8)
            let artwork=ConnectorWalkthrough.parts(text,source:"apple-notes").compactMap(\.figure).first
            check(artwork?.picture != nil && artwork?.picture === artwork?.picture,"Notes artwork should be reused")
            _=try await measure(ConnectorGuide(text:text,raw:false,source:"apple-notes"),"apple-notes-"+lang)
        }
        print("PASS Notes guides, 96 synthetic mouse moves, invariant fitting size and reused artwork")
        for id in sources.sorted() {
            guard let table=ConnectorWalkthrough.figures[id], !table.isEmpty else {check(false,id+" lacks figures");continue}
            var baseline = Set<Int>()
            for english in [false,true] {
                app.english=english
                let lang=english ? "en" : "zh-Hans"
                let key=id+"-"+lang
                let url=docs.appendingPathComponent(id)
                let human=try String(contentsOf:url.appendingPathComponent(lang+"-human.md"),encoding:.utf8)
                let agent=try String(contentsOf:url.appendingPathComponent(lang+"-agent.md"),encoding:.utf8)
                let steps=instructions(human,english:english,source:key)
                if english {check(Set(steps.keys)==baseline,key+" bilingual step count differs")} else {baseline=Set(steps.keys)}
                let parts=ConnectorWalkthrough.parts(human,source:id)
                check(parts.filter(\.entry).count==1 && parts.first?.entry==true,key+" links should have one entry")
                let section=parts.firstIndex(where:{$0.value.hasPrefix("## ")})
                let next=section.flatMap{ index in parts.indices.first(where:{ $0>index && parts[$0].value.hasPrefix("## ") }) }
                var covered=Set<Int>()
                for (index,part) in parts.enumerated() {
                    guard let art=part.figure else {continue}
                    guard index > (section ?? Int.max), index < (next ?? Int.min),
                          let step=ConnectorWalkthrough.stepNumber(part.value),
                          let raw=steps[step], raw==part.value.components(separatedBy:"\n")[0],
                          table[step]==art, covered.insert(step).inserted else {
                        check(false,key+" unexpected attachment "+art.id);continue
                    }
                    check(art.id.hasPrefix(id+"/") && !art.id.contains("..") && art.id.split(separator:"/").count==2,
                          "Cross-source figure "+art.id)
                    check(!art.zh.isEmpty && !art.en.isEmpty,"Missing localized label "+art.id)
                    check(titlesMatch(art.id,step:raw,english:english),"Check step \(step) in "+key+" for "+art.id)
                    if decoded.insert(art.id).inserted {
                        verifyImage(art,base:base)
                        let zoom = art.id.hasSuffix("/confirm") ? id+"-confirm" : nil
                        let height = try await measure(GuideImageSheet(figure:art,english:english),zoom,width:720)
                        check(height>120,"Missing expanded view "+art.id)
                    }
                    mappings.append([id,lang,String(step),art.id,art.title(english),raw].joined(separator:"\t"))
                    embedded += 1
                }
                check(covered==Set(table.keys),key+" missing steps \(Set(table.keys).subtracting(covered).sorted())")
                for text in [human,agent] {
                    check(ConnectorWalkthrough.parts(text,source:nil).allSatisfy{$0.figure==nil},key+" picture in Agent mode")
                }
                check(ConnectorWalkthrough.parts(human,source:"local-untrusted").allSatisfy{$0.figure==nil},key+" custom source leak")
                let page: String? = examples.contains(id) ? key : nil
                let height=try await measure(ConnectorGuide(text:human,raw:false,source:id),page)
                let plain=try await measure(ConnectorGuide(text:human,raw:false,source:nil))
                check(height>=plain+55*CGFloat(covered.count),key+" visible images missing")
                _ = try await measure(ConnectorGuide(text:agent,raw:false,source:nil))
                let rawHeaders=try await measure(ConnectorGuide(text:human,raw:true,source:id))
                let rawPlain=try await measure(ConnectorGuide(text:human,raw:true,source:nil))
                check(rawPlain==rawHeaders,key+" raw source must hide pictures and links")
                renders+=1
                agentCount+=1
            }
            print("PASS rendered",id,"both languages",table.count,"registered steps")
            fflush(stdout)
        }
        try (mappings.joined(separator:"\n")+"\n").write(to:out.appendingPathComponent("anchors.tsv"),atomically:true,encoding:.utf8)
        let allFiles=FileManager.default.enumerator(atPath:base.appendingPathComponent("GuideImages").path)?.allObjects as? [String] ?? []
        let unused=Set(allFiles.filter{$0.hasSuffix(".png")}.map{String($0.dropLast(4))}).subtracting(decoded)
        if !unused.isEmpty {print("INFO artwork without registration",unused.sorted().joined(separator:", "))}
        check(renders == builtIns.count * 2 && agentCount == renders, "Expected both locales for every human and Agent guide")
        if !errors.isEmpty {print("FAIL",errors.count,"walkthrough checks");exit(1)}
        print("PASS",renders,"user views,",agentCount,"Agent views,",embedded,"step attachments,",decoded.count,"valid NSImages")
    }
}
