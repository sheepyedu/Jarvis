import AppKit
import SwiftUI

/// Artwork is curated at build time. A document (including one imported by the
/// user) cannot choose a file, URL or executable. Account and selection examples use sample data. Confirmation dialogs use clean, reviewed Mac captures.
struct ConnectorIllustration: Identifiable, Hashable {
    let id: String
    let zh: String
    let en: String
    var dialog: Bool { id.hasSuffix("/confirm") }
    func title(_ english: Bool) -> String { english ? en : zh }
    private static let images=NSCache<NSString,NSImage>()
    var picture: NSImage? {
        guard let base = Bundle.main.resourceURL else { return nil }
        let file = base.appendingPathComponent("GuideImages/"+id+(id.hasSuffix(".svg") ? "":".png"))
        let key=file.path as NSString
        if let cached=Self.images.object(forKey:key) {return cached}
        guard let loaded=NSImage(contentsOf:file) else{return nil}
        Self.images.setObject(loaded,forKey:key)
        return loaded
    }
}

enum ConnectorWalkthrough {
    struct Part: Identifiable {
        let id: Int
        let value: String
        let entry: Bool
        let figure: ConnectorIllustration?
    }
    static func stepNumber(_ s: String) -> Int? {
        let digits = s.prefix(while: \.isNumber)
        guard (1...3).contains(digits.count), s.dropFirst(digits.count).hasPrefix(". ") else { return nil }
        return Int(digits)
    }
    static let figures: [String: [Int: ConnectorIllustration]] = {
        var table: [String: [Int: ConnectorIllustration]] = [:]
        func add(_ id: String,_ n: Int,_ name: String,_ zh: String,_ en: String) {
            table[id,default: [:]][n] = .init(id:id+"/"+name,zh:zh,en:en)
        }
        add("calendar",3,"request","在日历卡片申请权限","Request calendar access")
        add("calendar",5,"choose","选择要同步的日历","Choose calendars")
        add("browser",3,"profiles","只勾选要同步的浏览器配置","Choose browser profiles")
        add("messages",4,"choose","选择联系人和对话","Choose conversations")
        add("whatsapp",5,"choose","选择私聊和群聊","Choose direct and group conversations")
        add("github",5,"token","在令牌页验证账号","Verify your access token")
        add("github",6,"repositories","核对账号，选择仓库","Choose repositories")
        add("feishu",5,"authorize","填写应用标识并授权登录","Enter the app ID and authorize")
        add("feishu",6,"chats","选择飞书会话","Select Feishu chats")
        add("notion",5,"integration","验证连接密钥","Verify your connection")
        add("gmail",3,"oauth","连接 Gmail 账号","Connect your Gmail account")
        add("imap",5,"mailbox","核对收件服务器","Check the mail server")
        add("imap",8,"verify","检查后台授权","Check background access")
        add("zoom",2,"local","核对本地录制目录","Review the recording folder")
        add("zoom",5,"cloud","设置云端会议范围","Choose the cloud date range")
        add("tencent-meeting",4,"directory","核对腾讯会议的录制位置","Check the recording folder")
        add("jarvis-pulse",4,"recordings","核对 MemoraX Work 的 iCloud 目录与待办状态","Review MemoraX Work iCloud folder and to-do sync")
        add("just-press-record",4,"recordings","核对 iCloud 目录和文件数","Review the iCloud folder and file count")
        add("eml",3,"import","导入一封原始邮件","Import an EML file")
        add("eml",5,"reread","检查后续同步设置","Check the sync interval")
        add("x",4,"archive","从 ZIP 存档导入","Import a ZIP archive")
        add("usage",2,"sync","检查同步间隔","Check the sync interval")
        add("usage",3,"confirm","确认读取最近七天的活动","Confirm the seven-day range")
        add("usage",4,"review","在复盘里显示前台活动","Show app activity in the review")
        add("codex",4,"index","查看线程索引的同步结果","Verify the thread index")
        add("claude",4,"confirm","确认同步 Claude 会话索引","Confirm the Claude session index")
        add("claude",5,"index","核对会话同步结果","Check the session index")
        add("antigravity",4,"confirm","确认同步 Antigravity 会话索引","Confirm the Antigravity session index")
        add("antigravity",3,"schedule","确认定时同步间隔","Check the sync interval")
        add("orca",3,"connect","打开「连接 Orca」","Enable the Orca connection")
        add("jarvis",2,"permissions","检查 Mac 系统权限","Review permissions on your Mac")
        add("jarvis",5,"background","选择退出后仍要刷新的来源","Choose sources to sync in the background")
        return table
    }()
    static func parts(_ text: String, source: String?) -> [Part] {
        var section = 0
        var result: [Part] = []
        for (i, s) in text.components(separatedBy: "\n\n").enumerated() {
            if i == 0 && s.hasPrefix("# ") { continue }
            if s.hasPrefix("!["),s.contains("](../../GuideImages/") {
                if let source,ExtraSource.ids.contains(source) {
                    let file=source+"/"+(s.hasSuffix("/en.svg)") ? "en.svg":"zh-Hans.svg")
                    result.append(.init(id:i,value:"",entry:false,figure:.init(id:file,zh:"接入流程",en:"Connection steps")))
                }
                continue
            }
            if s.hasPrefix("## ") { section += 1 }
            let index = section == 1 ? stepNumber(s) : nil
            let image = index.flatMap { figures[source ?? ""]?[$0] }
            result.append(.init(id:i,value:s,entry:result.isEmpty,figure:image))
        }
        return result
    }
}

struct GuideFigureCard: View {
    let figure: ConnectorIllustration
    let english: Bool
    let enlarge: () -> Void
    var body: some View {
        if let image = figure.picture {
            Button(action: enlarge) {
                VStack(alignment: .leading, spacing: 8) {
                    Image(nsImage:image).resizable()
                        .aspectRatio(image.size.width/max(image.size.height,1),contentMode:.fit)
                        .frame(maxWidth:figure.dialog ? 286 : .infinity,maxHeight:196)
                        .clipShape(.rect(cornerRadius:figure.dialog ? 33 : 0,style:.circular))
                        .frame(maxWidth: .infinity).background(Color(white: 0.966))
                        .clipShape(.rect(cornerRadius: 8))
                    HStack {
                        Text(figure.dialog ? (english ? "Mac screenshot" : "实机截图") : (english ? "Example" : "操作示例")).deskFont(.caption.weight(.medium)).foregroundStyle(.secondary)
                        Text(figure.title(english)).deskFont(.callout)
                        Spacer()
                        Image(deskIcon: "arrow.up.left.and.arrow.down.right").imageScale(.small)
                    }
                }.padding(9).background(.quaternary.opacity(0.45), in:.rect(cornerRadius:12))
            }.buttonStyle(.plain).textSelection(.disabled).contentShape(Rectangle())
                .transaction{$0.animation=nil}
                .padding(.leading,31)
                .help(english ? "Enlarge example" : "点击放大查看")
                .accessibilityIdentifier("guide.figure."+figure.id)
        }
    }
}

struct GuideImageSheet: View {
    @Environment(\.deskDismiss) var dismiss
    let figure: ConnectorIllustration
    let english: Bool
    var body: some View {
        VStack(alignment:.leading,spacing:14) {
            HStack {
                Text(figure.title(english)).deskFont(.headline)
                Spacer()
                DeskPanelClose(english ? "Close" : "关闭") { dismiss() }
            }
            if let img = figure.picture {
                Image(nsImage:img).resizable().scaledToFit()
                    .frame(maxWidth:figure.dialog ? min(img.size.width, 408) : .infinity,maxHeight:510)
                    .clipShape(.rect(cornerRadius:figure.dialog ? min(img.size.width,408)*0.12 : 0,style:.circular))
                    .frame(maxWidth:.infinity).clipShape(.rect(cornerRadius:10))
            }
        }.padding(DeskSurfaceStyle.titledInsets()).frame(width:figure.dialog ? 466 : 720)
    }
}

struct ConnectorGuideLinks: View {
    let source: String
    let english: Bool
    struct Route: Identifiable {
        var id: String { target }
        let zh, en, target: String
        init(_ zh:String,_ en:String,_ target:String) { self.zh=zh;self.en=en;self.target=target }
    }
    static let sites: [String:[Route]] = [
        "gmail":[.init("应用专用密码","App passwords","https://myaccount.google.com/apppasswords"),
                 .init("启用 Gmail API","Gmail API","https://console.cloud.google.com/apis/library/gmail.googleapis.com"),
                 .init("设置受众","Audience","https://console.cloud.google.com/auth/audience"),
                 .init("创建客户端","Clients","https://console.cloud.google.com/auth/clients")],
        "github":[.init("GitHub 令牌","GitHub tokens","https://github.com/settings/personal-access-tokens")],
        "notion":[.init("管理 Notion 连接","Notion connections","https://app.notion.com/developers/connections")],
        "feishu":[.init("飞书开放平台","Feishu apps","https://open.feishu.cn/app"),.init("API 调试台","API explorer","https://open.feishu.cn/api-explorer")],
        "zoom":[.init("Zoom 应用市场","Zoom Marketplace","https://marketplace.zoom.us/")],
        "tencent-meeting":[.init("腾讯会议帮助","Tencent Meeting help","https://meeting.tencent.com/support/topic/1548/")],
        "x":[.init("申请数据存档","Request archive","https://x.com/settings/download_your_data")],
        "just-press-record":[.init("iCloud 云盘设置","iCloud Drive setup","https://support.apple.com/zh-cn/118443")],
        "jarvis-pulse":[.init("iCloud 云盘设置","iCloud Drive setup","https://support.apple.com/zh-cn/118443")],
        "usage":[.init("完全磁盘访问","Full Disk Access","x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")],
        "jarvis":[.init("隐私与安全性","Privacy & Security","x-apple.systempreferences:com.apple.preference.security")],
        "whatsapp":[.init("完全磁盘访问","Full Disk Access","x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")],
        "messages":[.init("完全磁盘访问","Full Disk Access","x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")],
        "browser":[.init("完全磁盘访问","Full Disk Access","x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")],
        "calendar":[.init("日历权限","Calendar access","x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars")],
        "imap":[.init("Apple 专用密码","Apple app passwords","https://support.apple.com/zh-cn/102654")],
        "eml":[.init("下载原始邮件","Download an email","https://support.google.com/mail/answer/9261412")]
    ]
    static let clients = ["calendar":"com.apple.iCal","messages":"com.apple.MobileSMS","eml":"com.apple.mail",
        "browser":"com.apple.Safari","claude":"com.anthropic.claudefordesktop","codex":"com.openai.codex",
        "antigravity":"com.google.antigravity","orca":"com.stablyai.orca","whatsapp":"net.whatsapp.WhatsApp",
        "zoom":"us.zoom.xos","feishu":"com.bytedance.macos.feishu","tencent-meeting":"com.tencent.meeting"]
    var body:some View {
        HStack(spacing:14) {
            ForEach(Self.sites[source] ?? []) { item in
                if let url=URL(string:item.target) {
                    Link(destination:url) {
                        Label(english ? item.en:item.zh,deskIcon:"arrow.up.right.square")
                    }.help(item.target)
                }
            }
            if let identifier=Self.clients[source],let path=NSWorkspace.shared.urlForApplication(withBundleIdentifier:identifier) {
                Button {
                    NSWorkspace.shared.openApplication(at:path, configuration:.init()) {_,_ in }
                } label: {
                    Label(english ? "Open app" : "打开应用",deskIcon:"macwindow")
                }.buttonStyle(.link).help(path.lastPathComponent)
            }
        }.deskFont(.callout).textSelection(.disabled)
    }
}
