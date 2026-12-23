import SwiftUI
import UniformTypeIdentifiers
import SQLite3

struct ExtraSourcePanel:View {
    @EnvironmentObject private var app:JarvisStore
    @ObservedObject private var hub=ConnectorHub.shared
    @ObservedObject private var refresh=SourceRefresh.shared
    @Environment(\.dismiss) private var dismiss
    let source:ExtraSource
    @State private var secret=""
    @State private var scope=""
    @State private var consent=false
    @State private var disconnect=false
    @State private var result=""
    @State private var loaded=false
    @State private var rows:[String]=[]
    @State private var oauthMode=0
    @State private var clientID=""
    @State private var clientSecret=""
    @State private var clientJSONPath=""
    @State private var authorizing=false
    @State private var weatherMode=0
    var item:ConnectorInfo {hub.items.first{$0.id==source.id} ?? source.item(hub.root)}
    var working:Bool {refresh.active.contains(source.id) || authorizing}
    var needsScope:Bool {["ms-teams","slack","wechat-export"].contains(source.id) || (source.id=="apple-weather" && weatherMode==0)}
    func t(_ zh:String,_ en:String)->String {app.t(zh,en)}
    var body:some View {
        VStack(alignment:.leading,spacing:13) {
            HStack {
                ConnectorLogo(id:source.id,size:38)
                Text(item.title(app.english)).font(.title2.bold())
                if source.thirdParty {ThirdPartyMark()}
                Spacer()
                if item.connected {
                    Toggle(t("用于 Jarvis","Use in Jarvis"),isOn:Binding(get:{item.selected},set:{hub.setSelected(item.id,$0)})).toggleStyle(.switch)
                }
                Button(t("关闭","Close")){dismiss()}.keyboardShortcut(.cancelAction)
            }
            if source.thirdParty {SourceWarning()}
            ScrollView {
                VStack(alignment:.leading,spacing:12){
                    if item.connected {
                        TimingControl(hub:hub,item:item)
                        if let rec=source.receipt(hub.root){
                            Label("\(rec.count) "+t("条记录","records")+" · "+rec.date.formatted(),systemImage:"checkmark.circle").foregroundStyle(.secondary)
                        }
                        if item.enabled {
                            DisclosureGroup(t("最近的本机记录","Recent local records"),isExpanded:$loaded) {
                                ForEach(rows.indices,id:\.self){ i in Text(verbatim:rows[i]).lineLimit(3).frame(maxWidth:.infinity,alignment:.leading).padding(5)}
                            }.task(id:loaded){ if loaded {await preview()} }
                        }
                    }
                    // The standalone Markdown includes the same notice shown above.
                    let guide=source.guide(hub.root,en:app.english).components(separatedBy:"\n").filter {
                        !$0.hasPrefix("来自第三方的连接器。") && !$0.hasPrefix("Third-party connector.")
                    }.joined(separator:"\n")
                    if !guide.isEmpty {
                        ConnectorGuide(text:guide,raw:false,source:source.id)
                    } else {Text(item.scope(app.english))}
                }.frame(maxWidth:.infinity,alignment:.leading).padding(.trailing,8)
            }
            Divider()
            fields.disabled(working).onChange(of:scope){ _,_ in consent=false }
            if source.thirdParty {
                Toggle(t("我已核对第三方来源和读取范围。","I verified the third-party source and access scope."),isOn:$consent)
            }
            if !result.isEmpty {Text(result).foregroundStyle(.secondary).font(.callout).fixedSize(horizontal:false,vertical:true)}
            HStack {
                if item.connected || source.thirdParty {
                    Button(item.connected ? t("断开","Disconnect"):t("移除下载","Remove download"),role:.destructive){disconnect=true}.disabled(working)
                }
                Spacer()
                if working {ProgressView().controlSize(.small)}
                Button(item.connected ? t("立即同步","Sync now"):t("连接并同步","Connect and sync")){
                    Task {
                        let ok=await refresh.refresh(source,root:hub.root,selection:scope.trimmingCharacters(in:.whitespacesAndNewlines),secret:secret)
                        secret="";loaded=false;rows=[]
                        await hub.refreshAndWait()
                        result=ok ? t("同步完成","Synced"):message(refresh.errors[source.id])
                    }
                }.buttonStyle(.borderedProminent).disabled(working || (source.thirdParty && !consent) || (source.cloud && !item.connected && secret.isEmpty) || (needsScope && scope.isEmpty))
            }
        }.padding(23).frame(width:650,height:645)
            .onAppear {
                scope=source.receipt(hub.root)?.scope ?? (source.id=="google-workspace" ? "drive":"")
                if source.id=="apple-weather" {
                    if scope.lowercased()=="shortcut" { weatherMode=1 }
                    else { weatherMode=0 }
                }
                if item.issue {result=message(refresh.errors[source.id])}
            }
            .alert(t("清除本机连接与缓存？","Remove the local connection and cache?"),isPresented:$disconnect) {
                Button(t("取消","Cancel"),role:.cancel){}
                Button(t("确认移除","Remove"),role:.destructive){
                    do{
                        guard !working else{return}
                        if source.cloud {_=try source.keychain(hub.root,remove:true)}
                        let files=item.connected ? ["receipt.json","snapshot.sqlite3","failure"] : ["definition.json","definition.sig","failure"]
                        for name in files {
                            let file=source.file(hub.root,name)
                            if FileManager.default.fileExists(atPath:file.path){try FileManager.default.removeItem(at:file)}
                        }
                        hub.refresh()
                        dismiss()
                    }catch{result=t("移除失败，请检查本机权限。","Check file and Keychain access.")}
                }
            }
    }
    @ViewBuilder var fields:some View {
        switch source.id {
        case "apple-reminders","apple-notes":
            TextField(source.id=="apple-notes" ? t("文件夹名称 · 留空读取所有未锁定笔记","Folder name · blank includes all unlocked notes"):t("列表名称 · 留空读取全部可见列表","List name · blank includes all visible lists"),text:$scope)
        case "google-workspace":
            Picker(t("服务","Service"),selection:$scope){
                Text("Drive").tag("drive");Text("Gmail").tag("gmail");Text("Calendar").tag("calendar")
            }.pickerStyle(.segmented)
        case "apple-weather":
            VStack(alignment:.leading,spacing:8){
                Picker("",selection:$weatherMode){
                    Text(t("城市直连（免配置）","City weather (Zero setup)")).tag(0)
                    Text(t("Apple 快捷指令","Apple Shortcuts")).tag(1)
                }.labelsHidden().pickerStyle(.segmented).onChange(of:weatherMode){ _,next in
                    scope = next==1 ? "shortcut" : (scope=="shortcut" ? "" : scope)
                }
                if weatherMode==0 {
                    TextField(t("输入城市名（如 北京、上海、San Francisco）","City name (e.g. Beijing, Tokyo, San Francisco)"),text:$scope)
                    HStack(spacing:8){
                        ForEach(["北京","上海","深圳","杭州","San Francisco"],id:\.self){ city in
                            Button(city){scope=city}.buttonStyle(.bordered).controlSize(.small)
                        }
                    }
                    Text(t("直接通过 Open-Meteo 获取实时天气与未来 3 日预报，输入城市名即可使用。","Fetches current conditions and a 3-day forecast via Open-Meteo—just enter a city name.")).font(.caption).foregroundStyle(.secondary)
                } else {
                    HStack{
                        Button(t("打开快捷指令","Open Shortcuts")){NSWorkspace.shared.open(URL(string:"shortcuts://")!)}
                        Text(t("运行名为 Jarvis Weather 的快捷指令并读取文本输出。","Runs the shortcut named Jarvis Weather and reads its text output.")).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        case "ms-teams":
            VStack(alignment:.leading,spacing:8){
                TextField(t("聊天或频道链接、聊天 ID 或 团队 ID/频道 ID","Chat/channel link, Chat ID or Team ID/Channel ID"),text:$scope)
                Picker("",selection:$oauthMode){
                    Text(t("浏览器一键授权（推荐）","Browser OAuth")).tag(0)
                    Text(t("手动粘贴令牌 / JSON","Manual token / JSON")).tag(1)
                }.labelsHidden().pickerStyle(.segmented)
                if oauthMode==0 {
                    TextField("Microsoft Entra Client ID",text:$clientID)
                    HStack(spacing:8){
                        Text(t("重定向 URI：","Redirect URI:")).font(.caption).foregroundStyle(.secondary)
                        Text(verbatim:"http://localhost").font(.system(size:11,design:.monospaced)).textSelection(.enabled)
                        Button(t("复制","Copy")){
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString("http://localhost",forType:.string)
                        }.buttonStyle(.link).font(.caption)
                    }
                    HStack{
                        Button(t("在浏览器授权 Microsoft","Authorize with Microsoft")){
                            Task {
                                authorizing=true; defer{authorizing=false}
                                do {
                                    secret=try await source.authorizeOAuth(clientID:clientID.trimmingCharacters(in:.whitespaces),clientSecret:"",clientJSON:"",scope:scope.trimmingCharacters(in:.whitespacesAndNewlines))
                                    result=t("已获取自动续期授权，请勾选下方确认后点「连接并同步」。","Authorization ready. Confirm below and click Connect and sync.")
                                } catch {
                                    result=message((error as? ExtraSource.Failure)?.code)
                                }
                            }
                        }.disabled(clientID.trimmingCharacters(in:.whitespaces).isEmpty)
                        Link(t("打开 Microsoft Entra","Open Microsoft Entra"),destination:URL(string:"https://entra.microsoft.com/")!)
                    }
                }
            }
        case "linear":
            HStack{
                Link(t("前往 Linear 生成 API Key","Create Linear API key"),destination:URL(string:"https://linear.app/settings/api")!)
                Spacer()
            }
        case "slack":
            VStack(alignment:.leading,spacing:6){
                TextField(t("频道链接或 ID","Channel link or ID"),text:$scope)
                Link(t("打开 Slack 应用管理","Open Slack apps"),destination:URL(string:"https://api.slack.com/apps")!)
            }
        case "wechat-export":
            VStack(alignment: .leading, spacing: 8) {
                Text(t(
                    "支持本地桥接自动同步，或直接导入明文文件（CSV / JSON / JSONL / ChatLab，最大 64 MB）。下载解压完整工具包后，先点下方「打开完全磁盘访问」将「终端」和包内的「JarvisWeChatBridge.app」一起添加到权限中，再依次双击「1-安装环境.command」「2-提取微信密钥.command」「3-开启自动同步.command」（首次提示安全限制时右键选「打开」），最后点「使用桥接文件」即可自动同步最新微信聊天。",
                    "Use the local bridge for automatic sync, or choose a plain export (CSV, JSON, JSONL or ChatLab, up to 64 MB). After unzipping the full kit, click Open Full Disk Access below and add both Terminal and JarvisWeChatBridge.app first, then double-click the 1/2/3 .command launchers (right-click and choose Open if macOS prompts), and click Use bridge file."
                )).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 10) {
                    Button(t("使用桥接文件", "Use bridge file")) {
                        let bridge = FileManager.default.homeDirectoryForCurrentUser
                            .appendingPathComponent(".local/share/jarvis-wechat-bridge/messages.jsonl").path
                        if FileManager.default.fileExists(atPath: bridge) {
                            scope = bridge
                            consent = false
                            result = t("已选中本地桥接文件，请勾选下方确认后点「连接并同步」。", "Local bridge file selected. Confirm below and click Connect and sync.")
                        } else {
                            result = t("尚未找到 ~/.local/share/jarvis-wechat-bridge/messages.jsonl。请先下载完整工具包并依次双击「1-安装环境.command」「2-提取微信密钥.command」「3-开启自动同步.command」。", "Bridge file not found at ~/.local/share/jarvis-wechat-bridge/messages.jsonl. Download the full kit and double-click the 1/2/3 .command launchers first.")
                        }
                    }.buttonStyle(.bordered)
                    Button(t("选择导出文件", "Choose export")) {
                        let p = NSOpenPanel()
                        p.allowedContentTypes = ["csv", "json", "jsonl", "ndjson"].compactMap { UTType(filenameExtension: $0) }
                        if p.runModal() == .OK, let path = p.url?.path { scope = path; consent = false }
                    }
                    if !scope.isEmpty {
                        Text(URL(fileURLWithPath: scope).lastPathComponent).lineLimit(1).truncationMode(.middle).help(scope)
                    }
                }
                HStack(spacing: 14) {
                    Link(t("下载完整工具包", "Download full kit"), destination: ExchangePackage.base.appendingPathComponent("packages/wechat-export.zip"))
                    Link(t("打开完全磁盘访问", "Open Full Disk Access"), destination: URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")!)
                }.font(.caption)
            }
        default:EmptyView()
        }
        if source.id=="google-workspace" {
            Picker("",selection:$oauthMode){
                Text(t("浏览器一键授权（推荐）","Browser OAuth")).tag(0)
                Text(t("手动粘贴令牌 / JSON","Manual token / JSON")).tag(1)
            }.labelsHidden().pickerStyle(.segmented)
            if oauthMode==0 {
                VStack(alignment:.leading,spacing:6){
                    HStack{
                        Button(t("选择 Google 桌面 JSON","Choose Google Desktop JSON")){
                            let p=NSOpenPanel()
                            p.allowedContentTypes=[.json]
                            if p.runModal() == .OK,let path=p.url?.path { clientJSONPath=path }
                        }
                        if !clientJSONPath.isEmpty { Text(URL(fileURLWithPath:clientJSONPath).lastPathComponent).lineLimit(1).font(.caption) }
                        Spacer()
                        Link(t("打开 Google 客户端管理","Open Google clients"),destination:URL(string:"https://console.cloud.google.com/auth/clients")!)
                    }
                    HStack{
                        TextField(t("或填 Client ID（可选）","Or Client ID (optional)"),text:$clientID)
                        Button(t("在浏览器授权 Google","Authorize with Google")){
                            Task {
                                authorizing=true; defer{authorizing=false}
                                do {
                                    secret=try await source.authorizeOAuth(clientID:clientID.trimmingCharacters(in:.whitespaces),clientSecret:clientSecret.trimmingCharacters(in:.whitespaces),clientJSON:clientJSONPath,scope:scope)
                                    result=t("已获取自动续期授权，请勾选下方确认后点「连接并同步」。","Authorization ready. Confirm below and click Connect and sync.")
                                } catch {
                                    result=message((error as? ExtraSource.Failure)?.code)
                                }
                            }
                        }.disabled(clientJSONPath.isEmpty && clientID.trimmingCharacters(in:.whitespaces).isEmpty)
                    }
                    Text(t("在 Google Auth Platform 的「受众」页点「发布应用」可避免测试态 7 天过期。","Publish the app under Audience in Google Auth Platform to avoid 7-day test expiry.")).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        if source.cloud && (!["google-workspace","ms-teams"].contains(source.id) || oauthMode==1) {
            SecureField(item.connected ? t("留空沿用钥匙串中的授权","Leave blank to reuse Keychain authorization"):t("访问令牌或授权 JSON · 存在本机钥匙串","Access token or OAuth JSON · saved to Keychain"),text:$secret)
            Text(t("仅向对应服务的官方接口发送授权。短期令牌到期后需重新授权。","Credentials go only to the selected provider. Temporary tokens expire.")).font(.caption).foregroundStyle(.secondary)
        }
    }
    func message(_ code:String?)->String{
        switch code {
        case "auth","keychain": t("检查授权范围、令牌有效期和钥匙串访问。","Check scopes, token expiration and Keychain access.")
        case "rate":t("服务暂时限频，请稍后同步。","Rate limited. Try again later.")
        case "scope":t("未找到该范围，请核对名称或 ID。","Check the selected name or ID.")
        case "format","size","empty":t("请核对文件格式、大小或服务返回的内容。","Check the file format, size or service response.")
        default:t("同步未完成，请核对指南中的授权和来源。","Sync did not complete. Review setup and access.")
        }
    }
    func preview() async {
        let root=hub.root,id=source.id
        rows=await Task.detached(priority:.utility){
            (try? MemoryTools.withCache(root:root,file:id+"/snapshot"){db in
                var stmt:OpaquePointer?
                defer{sqlite3_finalize(stmt)}
                var samples=[String]()
                if sqlite3_prepare_v2(db,"SELECT title,substr(body,1,160) FROM events ORDER BY ts DESC LIMIT 5",-1,&stmt,nil)==SQLITE_OK {
                    while sqlite3_step(stmt)==SQLITE_ROW {
                        samples.append(String(cString:sqlite3_column_text(stmt,0))+" · "+String(cString:sqlite3_column_text(stmt,1)))
                    }
                }
                return samples
            }) ?? []
        }.value
    }
}
