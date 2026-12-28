import SwiftUI
import UniformTypeIdentifiers
import SQLite3

struct ExtraSourcePanel:View {
    @EnvironmentObject private var app:OddotStore
    @AppStorage(ConnectorMarket.preference) private var market: ConnectorMarket = .oddot
    @ObservedObject private var hub=ConnectorHub.shared
    @ObservedObject private var refresh=SourceRefresh.shared
    @Environment(\.dismiss) private var dismiss
    let source:ExtraSource
    @State private var secret=""
    @State private var scope=""
    @State private var wechatScope = WeChatImportScope()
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
    @State private var wecomLogin=false
    @State private var wecomConfigured=false
    @State private var wecomBound=false
    var item:ConnectorInfo {hub.items.first{$0.id==source.id} ?? source.item(hub.root)}
    var working:Bool {refresh.active.contains(source.id) || authorizing}
    var needsScope:Bool {["ms-teams","slack","wechat-export","wecom"].contains(source.id) || (source.id=="apple-weather" && weatherMode==0)}
    func t(_ zh:String,_ en:String)->String {app.t(zh,en)}
    var body:some View {
        VStack(alignment:.leading,spacing:13) {
            HStack {
                ConnectorLogo(id:source.id,size:38)
                Text(item.title(app.english)).font(.title2.bold())
                if source.thirdParty {ThirdPartyMark()}
                Spacer()
                if item.connected {
                    Toggle(t("用于奇异点","Use in Oddot"),isOn:Binding(get:{item.selected},set:{hub.setSelected(item.id,$0)})).toggleStyle(.switch)
                }
                Button(t("关闭","Close")){dismiss()}.keyboardShortcut(.cancelAction)
            }
            if source.thirdParty {SourceWarning()}
            ScrollView {
                VStack(alignment:.leading,spacing:12){
                    if item.connected {
                        TimingControl(hub:hub,item:item)
                        if let rec=source.receipt(hub.root){
                            Label("\(rec.count) "+t("条记录","records")+" · "+rec.date.formatted(),systemImage:"checkmark.circle").foregroundStyle(Aizuri.secondary)
                        }
                        if item.enabled {
                            DisclosureGroup(t("最近的本机记录","Recent local records"),isExpanded:$loaded) {
                                ForEach(rows.indices,id:\.self){ i in Text(verbatim:rows[i]).lineLimit(3).frame(maxWidth:.infinity,alignment:.leading).padding(5)}
                            }.task(id:loaded){ if loaded {await preview()} }
                        }
                    }
                    fields.disabled(working).onChange(of:scope){ _,_ in consent=false }
                    if source.thirdParty {
                        Toggle(t("我已核对第三方来源和读取范围。","I verified the third-party source and access scope."),isOn:$consent)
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
            if !result.isEmpty {
                ScrollView { Text(result).font(.callout).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }
                    .frame(height: 48)
            }
            HStack {
                if item.connected || source.thirdParty || wecomBound {
                    Button(item.connected || wecomBound ? t("断开","Disconnect"):t("移除下载","Remove download"),role:.destructive){disconnect=true}.disabled(working)
                }
                Spacer()
                if working {ProgressView().controlSize(.small)}
                Button(item.connected ? t("立即同步","Sync now"):t("连接并同步","Connect and sync")){
                    Task {
                        let ok=await refresh.refresh(source,root:hub.root,selection:scope.trimmingCharacters(in:.whitespacesAndNewlines),
                                                     secret:secret,wechatScope:source.id=="wechat-export" ? wechatScope : nil)
                        secret="";loaded=false;rows=[]
                        await hub.refreshAndWait()
                        if source.id == "wechat-export" {
                            if ok, let receipt = source.receipt(hub.root) {
                                result = t("已按所选范围同步 \(receipt.count) 条消息。", "Synced \(receipt.count) messages in the selected scope.")
                            } else {
                                result = message(refresh.errors[source.id]) + t(" 本次范围未生效。", " The new scope was not applied.")
                            }
                        } else if ok, source.id=="wecom", let receipt=source.receipt(hub.root) {
                            result=receipt.count>0
                                ? t("已同步 \(receipt.count) 条记录。","Synced \(receipt.count) records.")
                                : t("已验证连接，所选范围在本次时间窗内没有记录。","Connection verified. No records in the selected time window.")
                        } else {
                            result=ok ? t("同步完成","Synced"):message(refresh.errors[source.id])
                            if !ok, source.id=="wecom", let prior=source.receipt(hub.root), prior.scope != scope {
                                scope=prior.scope
                                result+="\n"+WeComConnection.retainedScope(prior.scope,english:app.english)
                            }
                        }
                    }
                }.buttonStyle(SheetPrimary()).disabled(working || (source.thirdParty && !consent) || (source.cloud && !item.connected && secret.isEmpty) || (needsScope && scope.isEmpty) || (source.id=="wecom" && !wecomConfigured))
            }.sheetControls()
        }.padding(23).sheetBounds(width: 650, height: 645).sheetTint(app.accent)
            .onAppear {
                scope=source.receipt(hub.root)?.scope ?? (source.id=="google-workspace" ? "drive":"")
                if source.id == "wechat-export" {
                    wechatScope = source.receipt(hub.root)?.wechatScope ?? .init()
                }
                if source.id=="wecom" {
                    if scope.isEmpty { scope="todo" }
                    wecomConfigured=WeComConnection.configured(hub.root)
                    wecomBound=WeComConnection.hasBinding(hub.root)
                }
                if source.id=="apple-weather" {
                    if scope.lowercased()=="shortcut" { weatherMode=1 }
                    else { weatherMode=0 }
                }
                if item.issue {result=message(refresh.errors[source.id] ?? source.failureCode(hub.root))}
            }
            .onChange(of:refresh.active.contains(source.id)) { active,nowActive in
                guard active, !nowActive, source.id.hasPrefix("apple-") else {return}
                if let code=refresh.errors[source.id] { result=message(code) }
                else { result=t("同步完成","Synced") }
            }
            .sheet(isPresented:$wecomLogin,onDismiss:{
                wecomBound=WeComConnection.hasBinding(hub.root)
                wecomConfigured=WeComConnection.configured(hub.root)
            }) {
                WeComLoginSheet(root:hub.root,english:app.english) {
                    wecomConfigured=true
                    wecomBound=true
                    result=t("授权已保存。请核对读取范围，再点击同步。","Authorization saved. Check the selected scopes, then sync.")
                }
            }
            .alert(t("清除本机连接与缓存？","Remove the local connection and cache?"),isPresented:$disconnect) {
                Button(t("取消","Cancel"),role:.cancel){}
                Button(t("确认移除","Remove"),role:.destructive){
                    do{
                        guard !working else{return}
                        if source.cloud {_=try source.keychain(hub.root,remove:true)}
                        if source.id=="wecom" { try WeComConnection.forget(hub.root) }
                        let files=item.connected || source.id=="wecom" ? ["receipt.json","snapshot.sqlite3","failure"] : ["definition.json","definition.sig","failure"]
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
        case "wecom":
            VStack(alignment:.leading,spacing:9){
                HStack {
                    Label(wecomConfigured ? t("已保存授权","Authorization saved") : t("需要扫码授权","Authorization required"),
                          systemImage:wecomConfigured ? "checkmark.shield.fill":"qrcode.viewfinder")
                        .font(.headline).foregroundStyle(wecomConfigured ? Aizuri.jade : Aizuri.secondary)
                    Spacer()
                    if wecomBound || item.connected {
                        Text(t("如需重新扫码，请先断开。","Disconnect before scanning again."))
                            .font(.caption).foregroundStyle(Aizuri.secondary)
                    } else {
                        Button(t("企业微信扫码","Scan with WeCom")){
                            wecomLogin=true
                        }.accessibilityIdentifier("wecom.authorize")
                    }
                }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 164), alignment: .leading)], alignment: .leading, spacing: 10) {
                    ForEach(WeComConnection.scopes, id:\.0){ option in
                        Toggle(t(option.1,option.2), isOn: Binding(
                            get: { scope.split(separator:",").contains(Substring(option.0)) },
                            set: { enabled in
                                var selected=Set(scope.split(separator:",").map(String.init))
                                if enabled { selected.insert(option.0) } else { selected.remove(option.0) }
                                scope=selected.sorted().joined(separator:",")
                            }
                        )).toggleStyle(.checkbox).accessibilityIdentifier("wecom."+option.0)
                    }
                }
                Text(t("只读所选项目，不含聊天正文。扫码将绑定智能机器人，官方工具随请求向企业微信提供调用链进程名。",
                       "Selected scopes only, no chat text. Scanning pairs a bot. The official client reports calling process names to WeCom."))
                    .font(.caption).foregroundStyle(Aizuri.secondary).fixedSize(horizontal:false,vertical:true)
            }.sheetInset()
        case "apple-reminders","apple-notes":
            TextField(source.id=="apple-notes" ? t("文件夹名称 · 留空读取所有未锁定笔记","Folder name · blank includes all unlocked notes"):t("列表名称 · 留空读取全部可见列表","List name · blank includes all visible lists"),text:$scope).insetField()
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
                    TextField(t("输入城市名（如 北京、上海、San Francisco）","City name (e.g. Beijing, Tokyo, San Francisco)"),text:$scope).insetField()
                    HStack(spacing:8){
                        ForEach(["北京","上海","深圳","杭州","San Francisco"],id:\.self){ city in
                            Button(city){scope=city}.buttonStyle(.bordered).controlSize(.small)
                        }
                    }
                    Text(t("直接通过 Open-Meteo 获取实时天气与未来 3 日预报，输入城市名即可使用。","Fetches current conditions and a 3-day forecast via Open-Meteo—just enter a city name.")).font(.caption).foregroundStyle(Aizuri.secondary)
                } else {
                    HStack{
                        Button(t("打开快捷指令","Open Shortcuts")){NSWorkspace.shared.open(URL(string:"shortcuts://")!)}
                        Text(t("运行名为 Oddot Weather 的快捷指令并读取文本输出。","Runs the shortcut named Oddot Weather and reads its text output.")).font(.caption).foregroundStyle(Aizuri.secondary)
                    }
                }
            }
        case "ms-teams":
            VStack(alignment:.leading,spacing:8){
                TextField(t("聊天或频道链接、聊天 ID 或 团队 ID/频道 ID","Chat/channel link, Chat ID or Team ID/Channel ID"),text:$scope).insetField()
                Picker("",selection:$oauthMode){
                    Text(t("浏览器一键授权（推荐）","Browser OAuth")).tag(0)
                    Text(t("手动粘贴令牌 / JSON","Manual token / JSON")).tag(1)
                }.labelsHidden().pickerStyle(.segmented)
                if oauthMode==0 {
                    TextField("Microsoft Entra Client ID",text:$clientID).insetField()
                    HStack(spacing:8){
                        Text(t("重定向 URI：","Redirect URI:")).font(.caption).foregroundStyle(Aizuri.secondary)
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
                TextField(t("频道链接或 ID","Channel link or ID"),text:$scope).insetField()
                Link(t("打开 Slack 应用管理","Open Slack apps"),destination:URL(string:"https://api.slack.com/apps")!)
            }
        case "wechat-export":
            VStack(alignment: .leading, spacing: 8) {
                Text(t(
                    "支持本地桥接自动同步，或直接导入明文文件（CSV / JSON / JSONL / ChatLab，最大 64 MB）。下载解压完整工具包后，先点下方「打开完全磁盘访问」将「终端」和包内的「OddotWeChatBridge.app」一起添加到权限中，再依次双击「1-安装环境.command」「2-提取微信密钥.command」「3-开启自动同步.command」（首次提示安全限制时右键选「打开」），最后点「使用桥接文件」即可自动同步最新微信聊天。",
                    "Use the local bridge for automatic sync, or choose a plain export (CSV, JSON, JSONL or ChatLab, up to 64 MB). After unzipping the full kit, click Open Full Disk Access below and add both Terminal and OddotWeChatBridge.app first, then double-click the 1/2/3 .command launchers (right-click and choose Open if macOS prompts), and click Use bridge file."
                )).font(.caption).foregroundStyle(Aizuri.secondary).fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 10) {
                    Button(t("使用桥接文件", "Use bridge file")) {
                        let bridge = FileManager.default.homeDirectoryForCurrentUser
                            .appendingPathComponent(".local/share/oddot-wechat-bridge/messages.jsonl").path
                        if FileManager.default.fileExists(atPath: bridge) {
                            scope = bridge
                            consent = false
                            result = t("已选中本地桥接文件，请勾选下方确认后点「连接并同步」。", "Local bridge file selected. Confirm below and click Connect and sync.")
                        } else {
                            result = t("尚未找到 ~/.local/share/oddot-wechat-bridge/messages.jsonl。请先下载完整工具包并依次双击「1-安装环境.command」「2-提取微信密钥.command」「3-开启自动同步.command」。", "Bridge file not found at ~/.local/share/oddot-wechat-bridge/messages.jsonl. Download the full kit and double-click the 1/2/3 .command launchers first.")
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
                    Link(t("浏览连接器市场", "Open connector catalog"), destination: market.base)
                    Link(t("打开完全磁盘访问", "Open Full Disk Access"), destination: URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")!)
                }.font(.caption)
                WeChatScopeControl(root: hub.root, exportPath: scope, scope: wechatScope) { selection in
                    wechatScope = selection
                    consent = false
                    result = ""
                }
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
                        TextField(t("或填 Client ID（可选）","Or Client ID (optional)"),text:$clientID).insetField()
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
                    Text(t("在 Google Auth Platform 的「受众」页点「发布应用」可避免测试态 7 天过期。","Publish the app under Audience in Google Auth Platform to avoid 7-day test expiry.")).font(.caption).foregroundStyle(Aizuri.secondary)
                }
            }
        }
        if source.cloud && (!["google-workspace","ms-teams"].contains(source.id) || oauthMode==1) {
            SecureField(item.connected ? t("留空沿用钥匙串中的授权","Leave blank to reuse Keychain authorization"):t("访问令牌或授权 JSON · 存在本机钥匙串","Access token or OAuth JSON · saved to Keychain"),text:$secret).insetField()
            Text(t("仅向对应服务的官方接口发送授权。短期令牌到期后需重新授权。","Credentials go only to the selected provider. Temporary tokens expire.")).font(.caption).foregroundStyle(Aizuri.secondary)
        }
    }
    func message(_ code:String?)->String{
        Self.message(code,source:source.id,english:app.english)
    }
    static func message(_ code:String?,source:String,english:Bool)->String {
        func t(_ zh:String,_ en:String)->String {english ? en:zh}
        return switch code {
        case "permission" where source=="apple-reminders":
            t("上次未能读取提醒事项。请在「系统设置 → 隐私与安全性 → 提醒事项」允许奇异点访问，然后重新同步。",
              "Oddot couldn’t read reminders. In System Settings → Privacy & Security → Reminders, allow Oddot access, then sync again.")
        case "reminders_read":
            t("暂时无法读取提醒事项，请在提醒事项中确认列表可见后重试。",
              "Couldn’t load reminders. Check that the list is visible in Reminders and retry.")
        case "permission","source_read":
            switch source {
            case "apple-notes":t("请检查「系统设置 → 隐私与安全性 → 自动化 → 奇异点」中的备忘录权限，然后重试。","Check Notes access under System Settings → Privacy & Security → Automation → Oddot and retry.")
            case "apple-weather":t("请确认「Oddot Weather」快捷指令可运行，或改用城市名。","Check that the Oddot Weather shortcut runs, or use a city name.")
            default:t("无法读取来源，请核对访问权限后重试。","Couldn’t read the source. Check access and retry.")
            }
        case "scope" where source=="apple-reminders":
            t("未找到可见列表，请在提醒事项中核对列表名称。","No matching visible list. Check the list name in Reminders.")
        case "destination","save":
            t("无法保存同步结果，请检查本机存储空间和目录权限。","Couldn’t save the results. Check available space and folder permissions.")
        case "wecom_auth":t("授权已失效。请先断开，再重新扫码并在企业微信确认。","Authorization expired. Disconnect, then scan again and confirm in WeCom.")
        case "wecom_account":t("检测到不同的机器人。请先断开旧连接再更换，避免混入其他企业的数据。","Different bot detected. Disconnect first to avoid mixing organizations.")
        case "wecom_scope":t("请在企业微信核对机器人权限，或减少所选项目后重试。","Check the bot’s permissions or try fewer scopes.")
        case "wecom_missing":t("缺少内置企业微信工具，请重新安装奇异点。","Bundled WeCom tool missing. Reinstall Oddot.")
        case "wecom_identity":t("无法验证文档授权人。请核对身份读取权限或取消文档索引。","Cannot identify the document user. Check identity permissions or deselect Documents.")
        case "wecom_cursor":t("本次数据未读完，已保留原有记录。请减少所选项目后重试。","Incomplete result. The last snapshot was retained. Try a narrower selection.")
        case "network":t("无法连接服务，请确认网络后重试。","Cannot reach the service. Check your network and retry.")
        case "filter_unavailable":t("请检查本机过滤服务。原有记录已保留。","Check the local privacy filter. Previous records were retained.")
        case "auth","keychain": t("检查授权范围、令牌有效期和钥匙串访问。","Check scopes, token expiration and Keychain access.")
        case "rate":t("服务暂时限频，请稍后同步。","Rate limited. Try again later.")
        case "scope":t("未找到该范围，请核对名称或 ID。","Check the selected name or ID.")
        case "wechat_scope":t("请重新选择微信导入范围。","Please select the WeChat import scope again.")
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
