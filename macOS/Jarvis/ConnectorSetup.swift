import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct SetupRow: Identifiable, Codable, Sendable {
    let id: String
    let title: String
    let detail: String
}
struct SetupReply: Decodable, Sendable {
    let ok: Bool
    var rows: [SetupRow]?
    var selected: [String]?
    var account: String?
    var dynamic: Bool?
    var revision: String?
    var error: String?
    var observed: Int?
    var new: Int?
    var skipped: Int?
}
struct SetupRequest: Encodable, Sendable {
    var source: String
    var operation: String
    var account = ""
    var secret = ""
    var selected = [String]()
    var revision = ""
    var path = ""
    var days = 7
    var chat = false
    var materialKind: String?
    var purpose, profile, stamp: String?

    func wireRequest() -> Self {
        var payload = self
        payload.source = ConnectorAccount.provider(source)
        return payload
    }

    func run() -> SetupReply {
        let failed = SetupReply(ok: false, error: "runtime")
        guard let url = Bundle.main.executableURL, ConnectorRuntime.installed,
            let bytes = try? JSONEncoder().encode(wireRequest()), bytes.count <= 2_097_152
        else { return failed }
        let p = Process()
        let input = Pipe()
        let output = Pipe()
        p.executableURL = url
        p.arguments = ConnectorAccount.arguments(source, "--setup")
        p.currentDirectoryURL = FileManager.default.homeDirectoryForCurrentUser
        p.standardInput = input
        p.standardOutput = output
        p.standardError = FileHandle.nullDevice
        let writer = input.fileHandleForWriting
        _ = fcntl(writer.fileDescriptor, F_SETNOSIGPIPE, 1)
        do {
            try p.run()
            let stop = DispatchWorkItem { if p.isRunning { p.terminate() } }
            DispatchQueue.global().asyncAfter(deadline: .now() + 1200, execute: stop)
            defer { stop.cancel() }
            try writer.write(contentsOf: bytes)
            try writer.close()
            let data = try output.fileHandleForReading.readToEnd() ?? Data()
            p.waitUntilExit()
            let reply = try JSONDecoder().decode(SetupReply.self, from: data)
            return p.terminationStatus == 0 || !reply.ok ? reply : failed
        } catch {
            try? writer.close()
            if p.isRunning { p.terminate() }
            return failed
        }
    }
}
enum ConnectorSetupDefaults {
    // Feishu performs its own asynchronous profile and permission check.
    static func preferCLI(_ id: String, home: URL) -> Bool {
        guard id == "github" else {return false}
        let fm = FileManager.default
        let location = home.appendingPathComponent("Library/Application Support/Jarvis/"+id)
        if fm.fileExists(atPath: location.appendingPathComponent("use-token").path) {return false}
        return fm.isReadableFile(atPath:home.appendingPathComponent(".config/gh/hosts.yml").path)
            && ["/opt/homebrew/bin/gh", "/usr/local/bin/gh", "/usr/bin/gh"].contains(where:fm.isExecutableFile(atPath:))
    }
}

struct ConnectorSetup: View {
    @EnvironmentObject var app: JarvisStore
    @Environment(\.deskDismiss) var dismiss
    let item: ConnectorInfo
    var materialKind: String? = nil
    var cliPurpose: String? = nil
    var cliAccount = ""
    var materialsAuthorized: (() -> Void)? = nil
    private var usesToken: Bool {
        FileManager.default.fileExists(atPath: ConnectorBridge.home.appendingPathComponent(ConnectorAccount.folder(item.id)+"/use-token").path)
    }
    var id: String { item.provider }
    private var feishuCLI: Bool { id == "feishu" && mode == 2 }
    private var legacyCLI: Bool {
        let folder = ConnectorBridge.home.appendingPathComponent(ConnectorAccount.folder(item.id))
        return !FileManager.default.fileExists(atPath: folder.appendingPathComponent("cli-disconnected").path)
            && FileManager.default.isExecutableFile(atPath: ConnectorBridge.home.appendingPathComponent("feishu/lark-cli").path)
    }
    var social: Bool { ["feishu", "github"].contains(id) }
    var cloud: Bool { ["notion", "gmail", "imap", "zoom"].contains(id) }
    var choices: Bool { materialsAuthorized == nil && (social || ["messages", "browser", "whatsapp", "calendar", "jarvis", "x"].contains(id)) }
    @State var busy = false
    @State var result: SetupReply?
    @State var original = Set<String>()
    @State var selected = Set<String>()
    @State var query = ""
    @State var account = ""
    @State var secret = ""
    @State var path = ""
    @State var days = 7
    @State var chat = false
    @State var feedback = ""
    @State private var permissionURL: URL?
    @State var failed = false
    @State var pending = ""
    @State var imap = false
    @State var mode = 0
    @State private var connectedThisVisit = false
    @State private var processingSlowly = false
    @State private var activeRequest: UUID?
    @State private var attemptedDefaults = false
    @ObservedObject private var editingHub = ConnectorHub.shared
    func t(_ zh: String, _ en: String) -> String { app.t(zh, en) }
    func label(_ r: SetupRow) -> String {
        if id == "jarvis" {
            return (ConnectorAccount(r.id)?.info ?? ConnectorInfo.catalog.first(where: { $0.id == r.id }))?.title(app.english) ?? r.title
        }
        if id == "x" {
            return ["reply":t("回复","Replies"), "post":t("帖子","Posts"), "like":t("点赞","Likes"), "bookmark":t("书签","Bookmarks")][r.id] ?? r.title
        }
        return r.title
    }
    var visible: [SetupRow] {
        (result?.rows ?? []).filter {
            query.isEmpty || (label($0) + " " + $0.detail + " " + $0.id).localizedCaseInsensitiveContains(query)
        }
    }
    func pick(_ kind: String) {
        let p = NSOpenPanel()
        if kind=="folder" {p.directoryURL=path.isEmpty ? item.recordingLocation?.url:URL(fileURLWithPath:path)}
        p.canChooseDirectories = kind == "folder"
        p.canChooseFiles = kind != "folder"
        if ["google","zip"].contains(kind) {
            p.directoryURL = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
        }
        if kind == "google" { p.allowedContentTypes = [.json] }
        if kind == "zip" { p.allowedContentTypes = [.zip] }
        if p.runModal() == .OK, let url = p.url { path = url.path }
    }
    func problem(_ code: String) -> String {
        if ConnectorReadFailure.isMail(id), let problem = ConnectorReadFailure.classify(code, for: id) {
            return problem.hint(item.title(app.english), english: app.english)
        }
        if materialKind != nil && ["missing_scope", "invalid_scope"].contains(code) {
            return t("请在飞书开放平台开通并发布下列资料权限，然后重新授权。",
                     "Enable and publish the material permissions listed here, then authorize again.")
        }
        switch code {
        case "folder","folder_unavailable","zoom_folder_unavailable": return t("目录不可用。请核对访问权限，或点「修改目录」。","Folder unavailable. Check access or use Change folder.")
        case "stale": return t("设置已更新，请重新读取范围。", "Settings changed. Reload the selection.")
        case "missing_scope": return t("部分已选项目不可见。请先恢复来源访问，再修改范围。", "Restore missing items before changing scope.")
        case "bind_first": return t("请先为勾选的来源完成首次同步。", "Set up and sync the selected sources first.")
        case "bound_pending": return t("已保存选择，同步未完成。请核对权限，回到来源重试同步。", "Selection saved. Check access and retry sync.")
        case "restore_failed": return t("新计划和回滚均失败，请重新检查后台任务。", "New plan and rollback failed. Inspect the schedule.")
        case "account_changed", "source_changed", "wrong_profile":
            return t("身份与已有记录不符，请切回原账号。", "Switch back to the original account.")
        case "KeyringError", "KeyringLocked", "not_connected", "PasswordDeleteError", "PasswordSetError", "keychain_write_failed":
            return t("本机凭据不可用。请在本页重新登录或填写自己的密钥。若钥匙串已锁定，请先在系统中解锁。", "Reconnect here with your own account. Unlock your Mac keychain if needed.")
        case "invalid_client", "JSONDecodeError":
            return t("请使用 Google 桌面应用的 OAuth 客户端 JSON。", "Choose a Google desktop client JSON.")
        case "imap_address":
            return t("请填写完整的 Gmail 邮箱地址。", "Enter a valid Gmail email address.")
        case "imap_password":
            return t("请填写有效的 16 位应用专用密码（英文和数字）。", "Enter a valid 16-character Google app password.")
        case "port_busy":
            return t("本地授权回调端口 56330 已被占用，请关闭占用程序后重试。", "Local callback port 56330 is busy. Close the conflicting app and retry.")
        case "archive_required", "archive_path", "BadZipFile":
            return t("请重新选择下载的 X 存档 ZIP 原文件。", "Choose the original X ZIP archive.")
        case "archive_format", "missing_archive_account", "invalid_archive_account", "UnicodeDecodeError":
            return t("存档缺少账号信息或数据格式不受支持。请重新下载完整的 X 存档。", "Account information is missing or malformed. Download the complete X archive again.")
        case "archive_too_large":
            return t("导入文件超过限制。单个数据文件上限 64 MiB，合计 512 MiB。", "The archive exceeds the limit of 64 MiB per data file or 512 MiB combined.")
        case "archive_no_category", "archive_empty":
            return t("所选类别在这份存档里没有可导入的记录。请重新选择类别，部分存档不提供书签。", "No importable records for these categories. Select others. Some archives omit bookmarks.")
        case "invalid_handle", "different_cache":
            return t("请填写存档对应的 X 用户名，不要填昵称或邮箱。", "Enter the X handle that matches the archive, not a display name or email.")
        case "feishu_oauth_denied":
            return t("飞书授权已取消或被拒绝。", "Feishu authorization was denied or cancelled.")
        case "feishu_token_error":
            return t("飞书令牌交换失败，请核对 App ID、App Secret、回调地址 http://127.0.0.1:56330/feishu/callback 及应用权限。", "Feishu token exchange failed. Check App ID, App Secret, callback URL http://127.0.0.1:56330/feishu/callback and scopes.")
        case "feishu_browser":
            return t("无法自动打开浏览器，请检查默认浏览器设置。", "Could not open your browser. Check your default browser settings.")
        case "install_gh","gh_unavailable","install_cli_first":
            return id=="github" ? t("请切换到「访问令牌」页直接连接。","Switch to the Access token tab to connect directly.")
                : t("请使用「浏览器授权」或「临时令牌」连接。","Use Browser OAuth or a temporary user token to connect.")
        case "login_required","not_configured","unauthorized","not_authorized","http_401","RefreshError","invalid_token","invalid_app","scope_or_refresh_token":
            if id=="feishu" { return t("请在浏览器重新授权，或在「临时令牌」页填写 App ID 和用户访问令牌。","Authorize again in your browser, or enter your App ID and user access token.") }
            return t("请重新登录，或换用有效的授权令牌。","Sign in again or use a valid access token.")
        case "http_403","access_denied","forbidden","invalid_scope":
            return t("请核对登录账号和授权范围，确认该账号可以打开要同步的内容。","Check the signed-in account and permissions for the selected content.")
        case "http_429","rate_limited": return t("请求过于频繁，稍后再试。","Too many requests. Try again later.")
        case "browser_bound_permission":
            return t("已保存配置。请给 MemoraX Work 开启完全磁盘访问，重新打开 MemoraX Work 后点「立即同步」。","Profiles saved. Allow Full Disk Access for MemoraX Work, reopen it, then click Sync now.")
        case "browser_bound_busy":
            return t("已保存配置。浏览器正占用历史记录，稍后点「立即同步」。","Profiles saved. The browser history is busy. Try Sync now again shortly.")
        case "browser_bound_format":
            return t("已保存配置。当前版本无法读取这种浏览器历史格式，请检查 MemoraX Work 更新。","Profiles saved. Check for a MemoraX Work update to read this history format.")
        case "browser_bound_unavailable":
            return t("已保存配置。请在浏览器打开这些个人资料，确认有本地历史记录，再点「立即同步」。","Profiles saved. Open them in your browser, check for local history and click Sync now.")
        case "messages_missing","whatsapp_missing","whatsapp_unavailable","messages_unavailable":
            return id=="whatsapp" ? t("请打开 Mac 版 WhatsApp，完成手机配对，等会话出现在 Mac 后再读取范围。","Open WhatsApp on your Mac, link your phone and wait for conversations before loading choices.")
            : t("请在 Mac 的「信息」里登录，等会话同步到这台 Mac 后再读取范围。","Sign in to Messages and wait for conversations to sync to this Mac, then load choices.")
        case "local_permission","history_permission":
            return t("请在「完全磁盘访问」里打开 MemoraX Work，按提示重新打开应用，再点「读取范围」。","Allow Full Disk Access for MemoraX Work, reopen the app as prompted, then click Load choices.")
        case "sync_busy": return t("来源正在写入数据。稍等片刻后再试。","The source is being updated. Try again shortly.")
        case "unsupported_schema","unsupported_store","unknown_store":
            return t("当前版本无法读取这种本地记录格式。请检查 MemoraX Work 更新。","This local data format is not supported. Check for a MemoraX Work update.")
        case "calendar_denied","calendar_write_only":
            return t("请在「系统设置 → 隐私与安全性 → 日历」给 MemoraX Work 完全访问权限，再读取范围。","In System Settings → Privacy & Security → Calendars, allow full access for MemoraX Work and load choices again.")
        case "calendar_not_determined":
            return t("回到日历卡片申请权限，在 Mac 提示里选「允许完全访问」。","Request access on the Calendar card and allow full access in the Mac prompt.")
        case "calendar_restricted":
            return t("这台 Mac 限制了日历访问。请检查屏幕使用时间或设备管理设置。","Calendar access is restricted. Check Screen Time or device management settings.")
        case "calendar_unavailable":
            return t("请先在 Mac 的「日历」中检查日程是否已同步，再重新读取。","Check that events are visible in Calendar on this Mac, then reload.")
        case "PermissionError", "OperationalError", "history_unavailable":
            return t("检查来源是否有数据，以及 MemoraX Work 的磁盘或日历权限。", "Check local data, disk or calendar access.")
        default: return t("未完成。请按指南核对来源、网络和权限。", "Check source, network and permissions.")
        }
    }
    func perform(_ op: String) {
        guard !busy else { return }
        if editingHub.busyID != nil && !["inventory","check"].contains(op) {
            feedback = t("请等当前同步完成后再保存。", "Wait for the current sync to finish before saving.")
            failed = true
            return
        }
        let requestID = UUID()
        activeRequest = requestID
        processingSlowly = false
        busy = true
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(6))
            if activeRequest == requestID { processingSlowly = true }
        }
        feedback = ""
        permissionURL = nil
        let req = SetupRequest(
            source: item.id, operation: op, account: account, secret: ["token", "gmail_app", "feishu_oauth"].contains(op) ? secret : "", selected: selected.sorted(),
            revision: result?.revision ?? "", path: path, days: days, chat: chat, materialKind: materialKind)
        if ["token", "gmail_app", "feishu_oauth"].contains(op) {secret = ""}
        Task { @MainActor in
            let reply = await Task.detached(priority: .userInitiated) { req.run() }.value
            activeRequest = nil
            processingSlowly = false
            busy = false
            failed = !reply.ok
            if reply.ok {
                if let materialsAuthorized {
                    materialsAuthorized()
                    dismiss()
                    return
                }
                let hub=ConnectorHub.shared
                if op=="folder",["zoom","tencent-meeting"].contains(id), var choice=hub.items.first(where:{$0.id==id})?.timing {
                    choice.file=URL(fileURLWithPath:req.path).standardizedFileURL.path
                    if !hub.setTiming(id,choice){failed=true;feedback=t("无法保存所选目录","Could not remember folder");return}
                }
                if (op=="sync" || op=="folder" || op=="apply") && id != "x" && id != "jarvis" {hub.markManual(item.id)}
                switch op {
                case "inventory":
                    result = reply
                    selected = Set(reply.selected ?? [])
                    original = selected
                    if id == "x" && (account.isEmpty || reply.account?.isEmpty==false) { account = reply.account ?? "" }
                    if reply.rows?.isEmpty == true {
                        feedback = t("没有可选项目，请检查账号、权限和本机数据。", "No items found. Check account, access and local data.")
                    }
                case "token", "google", "gmail_app", "feishu_oauth", "zoom", "cli":
                    connectedThisVisit = op != "cli"
                    result = nil
                    feedback =
                        social
                        ? t("已更新登录方式。请读取范围并勾选项目。", "Access updated. Load and select items.")
                        : t("已连接。请点「同步」并检查后台授权。", "Connected. Sync and check background access.")
                case "disconnect":
                    connectedThisVisit = false
                    result = nil
                    feedback = t("已移除本机凭据，历史缓存仍保留。", "Local credential removed. Cache retained.")
                case "check":
                    feedback = t(
                        "钥匙串可静默读取。网络和账号状态请通过同步验证。",
                        "Keychain is readable silently. Sync to verify network and account.")
                default:
                    result = nil
                    if id == "x", let observed=reply.observed {
                        let added=reply.new ?? 0, skipped=reply.skipped ?? 0
                        feedback = t("已读取 \(observed) 条，新增 \(added) 条，跳过 \(skipped) 条。更新时请选择新 ZIP。","Read \(observed) items, added \(added), skipped \(skipped). Select a new ZIP to refresh.")
                        path=""
                    } else {
                        feedback =
                            id == "jarvis"
                            ? t("定时计划已保存。", "Schedule saved.")
                            : t("同步完成，请返回查看最近成功时间。", "Synced. Check the latest successful sync.")
                    }
                }
            } else {
                let code = reply.error ?? "runtime"
                feedback = problem(code)
                if ["local_permission", "browser_bound_permission", "history_permission", "PermissionError"].contains(code),
                   ["messages","whatsapp","browser"].contains(id) {
                    permissionURL = URL(string:"x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")
                } else if id=="calendar" && ["calendar_denied","calendar_write_only"].contains(code) {
                    permissionURL = URL(string:"x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars")
                }
                if code.hasPrefix("browser_bound_") || ["bound_pending","stale","missing_scope","account_changed","source_changed","wrong_profile"].contains(code) { result=nil }
            }
            if !["inventory", "check"].contains(op) { ConnectorHub.shared.refresh() }
        }
    }
    func ask(_ op: String) { pending = op }
    var warning: String {
        if pending=="folder" {
            return path+"\n"+t("读取该目录的会议资料并更新本地快照。更换目录会替换旧目录的缓存，不会修改原文件。","Sync meeting data from this folder. Changing folders replaces the previous local cache. Original files stay intact.")
        }
        if pending == "disconnect" {
            return t(
                "删除此来源保存在本机的凭据，保留缓存。平台端授权仍需在对应网站撤销。",
                "Remove local credentials, keep cache. Revoke provider access separately.")
        }
        if pending == "cli" {
            return t("改用已登录的官方 CLI。原令牌若仍保存在钥匙串中，可单独移除。", "Use the signed-in CLI. Remove any saved token separately.")
        }
        if pending == "apply" {
            let a = selected.subtracting(original).count
            let b = original.subtracting(selected).count
            let detail =
                id == "jarvis"
                ? t("将替换退出后仍运行的来源清单。各来源单独设置的按需或定时间隔保持不变。", "Changes which sources can run after quitting. Individual preferences are preserved.")
                : t(
                    "只保留此次选择。范围外的缓存可能被移除，原始数据不受影响。",
                    "Only this selection is kept. Excluded cache may be removed. Originals stay intact.")
            return t(
                "共选 \(selected.count) 项，新增 \(a) 项，移除 \(b) 项。",
                "\(selected.count) selected, \(a) added, \(b) removed. ") + detail
        }
        return t(
            "按当前设置读取所选资料并更新本地快照，可能替换旧缓存。",
            "Read the selected data and update the local snapshot. Old cache may be replaced.")
    }
    @ViewBuilder var authFields: some View {
        if social || id == "notion" {
            if id == "feishu" {
                if mode != 2, let materialKind {
                    Text(t("连接后将返回资料导入，无需选择或同步聊天。请在飞书开放平台开通以下用户身份权限并发布应用。",
                           "Enable and publish these user permissions in Feishu. You’ll return to the import without selecting or syncing chats."))
                        .fixedSize(horizontal: false, vertical: true)
                    let shared = "offline_access docx:document:readonly docs:document:export docs:permission.member:auth "
                    let extra = materialKind == "meeting"
                        ? "vc:meeting.search:read vc:meeting.meetingevent:read vc:note:read vc:record:readonly minutes:minutes.artifacts:read"
                        : "search:docs:read wiki:node:retrieve"
                    Text(verbatim: shared + extra).deskSelectableText().font(.caption.monospaced())
                        .fixedSize(horizontal: false, vertical: true)
                }
                Picker("", selection: $mode) {
                    Text(t("飞书 CLI", "Feishu CLI")).tag(2)
                    Text(t("浏览器授权", "Browser OAuth")).tag(0)
                    if materialKind == nil || (!usesToken && !item.connected) {
                        Text(t("临时令牌", "Temp token")).tag(1)
                    }
                }.labelsHidden().pickerStyle(.segmented)
            } else if id == "github" {
                Picker("", selection: $mode) {
                    Text(t("访问令牌", "Access token")).tag(0)
                    Text(t("已有 CLI 登录", "Existing CLI login")).tag(1)
                }.labelsHidden().pickerStyle(.segmented)
            }
            if id == "feishu" && mode == 0 {
                TextField("App ID · cli_…", text: $account)
                SecureField("App Secret", text: $secret)
                HStack(spacing: 8) {
                    Text(t("回调地址：", "Redirect URL:")).deskFont(.caption).foregroundStyle(.secondary)
                    Text(verbatim: "http://127.0.0.1:56330/feishu/callback")
                        .font(.system(size: 11, design: .monospaced)).deskSelectableText()
                    Button(t("复制", "Copy")) {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString("http://127.0.0.1:56330/feishu/callback", forType: .string)
                    }.deskButtonCursors(.link).deskFont(.caption)
                }
                if materialsAuthorized != nil {
                    Text(t("在飞书应用的安全设置中添加上方重定向地址。已有浏览器授权时可留空两项，直接补充授权。",
                           "Add the redirect URL in Security Settings. Leave both fields blank to extend an existing browser grant."))
                        .deskFont(.caption).foregroundStyle(.secondary)
                } else {
                    Text(t("在飞书应用的「安全设置 → 重定向 URL」添加上方地址，并开通 6 项只读权限及 offline_access。授权后自动续期，开箱即用。", "Add the redirect URL above under Security Settings in your Feishu app and enable the 6 read scopes plus offline_access. Renews automatically once authorized."))
                        .deskFont(.caption).foregroundStyle(.secondary)
                }
                HStack {
                    Button(t("在浏览器授权飞书", "Authorize in browser")) { perform("feishu_oauth") }
                        .buttonStyle(.deskPrimary)
                        .disabled((account.isEmpty || secret.isEmpty) &&
                                  !(materialsAuthorized != nil && usesToken && account.isEmpty && secret.isEmpty))
                    Link(t("打开飞书开放平台", "Open Feishu Console"), destination: URL(string: "https://open.feishu.cn/app")!)
                }
            } else if (id == "feishu" && mode == 1) || (id != "feishu" && mode == 0) {
                if id == "feishu" { TextField("App ID · cli_…", text: $account) }
                SecureField(
                    id == "notion"
                        ? "Integration token" : id == "github" ? "GitHub personal access token" : "User access token",
                    text: $secret)
                Text(
                    id == "notion"
                        ? t("先把目标页面共享给集成。", "Share pages with your integration first.")
                        : id == "feishu"
                            ? t(
                                "使用临时用户令牌（约 2 小时过期）。推荐改用「浏览器授权」自动续期。",
                                "Temporary user token (~2h expiry). Prefer Browser OAuth for auto-renewal.")
                            : t("只选目标仓库及所需读取权限。", "Restrict to the intended repositories and read permissions.")
                ).foregroundStyle(.secondary)
                HStack {
                    Button(t("验证并保存", "Verify & save")) { perform("token") }.disabled(
                        secret.isEmpty || (id == "feishu" && account.isEmpty))
                    let link =
                        id == "github"
                        ? "https://github.com/settings/personal-access-tokens"
                        : id == "notion" ? "https://app.notion.com/developers/connections" : "https://open.feishu.cn/app"
                    Link(t("前往服务商", "Open provider"), destination: URL(string: link)!)
                }
            } else if feishuCLI {
                FeishuCLISetup(instance: item.id, purpose: cliPurpose ?? "account", expectedAccount: cliAccount,
                               usesToken: usesToken, legacy: legacyCLI, connected: {
                    materialsAuthorized?()
                    dismiss()
                }, loadChats: {
                    result = nil
                    perform("inventory")
                }, resetSelection: {
                    result = nil
                    selected = []
                    feedback = ""
                })
            } else {
                if let slot = ConnectorAccount(item.id) {
                    Text(t("请使用已单独登录的 CLI 配置。也可以切换到上方的授权方式。", "Use a separately signed-in CLI profile, or choose another sign-in method above."))
                    Text(verbatim: "GH_CONFIG_DIR=\"$HOME/Library/Application Support/Jarvis/\(slot.relative)/github/gh\"")
                        .font(.caption.monospaced()).deskSelectableText()
                } else {
                    Text(t("使用本机已登录的 gh。切换前确认当前账号。", "Confirm the signed-in gh account before switching."))
                }
                if usesToken {
                    Button(t("切换到 CLI", "Use CLI")) { ask("cli") }
                } else {
                    Button(t("用本机账号读取范围", "Load from this Mac")) { perform("inventory") }
                }
            }
        }
        if id == "gmail" {
            Picker("", selection: $mode) {
                Text(t("应用专用密码", "App password")).tag(0)
                Text(t("Google OAuth 配置", "Google OAuth JSON")).tag(1)
            }.labelsHidden().pickerStyle(.segmented)
            if mode == 0 {
                TextField(t("Gmail 邮箱地址", "Gmail address"), text: $account)
                SecureField(t("16 位 Google 应用专用密码", "16-character Google app password"), text: $secret)
                Text(t("个人 Gmail 默认已开启 IMAP，开启两步验证后生成 16 位应用专用密码即可连接；如账号未提供该选项，请切换至「Google OAuth 配置」。", "Personal Gmail has IMAP enabled by default. Turn on 2-Step Verification and create a 16-character app password, or switch to Google OAuth JSON if unavailable."))
                    .deskFont(.caption).foregroundStyle(.secondary)
                HStack {
                    Button(t("验证并保存", "Verify & save")) { perform("gmail_app") }
                        .buttonStyle(.deskPrimary)
                        .disabled(account.isEmpty || secret.isEmpty)
                    Link(t("生成 Google 应用专用密码", "Create Google app password"), destination: URL(string: "https://myaccount.google.com/apppasswords")!)
                }
            } else {
                Text(
                    t(
                        "导入 Google 桌面应用 OAuth 配置。如为测试应用，请确认当前邮箱在测试用户中。仅在 Google 网页完成登录，允许只读邮件。",
                        "Choose a Google desktop OAuth configuration. For a test app, make sure your email is an approved test user. Sign in on Google and allow read-only mail."))
                    .deskFont(.caption).foregroundStyle(.secondary)
                fileField("google")
                Link(t("打开 Google 客户端管理", "Open Google clients"), destination: URL(string:"https://console.cloud.google.com/auth/clients")!)
                Button(t("使用 Google 登录", "Sign in with Google")) { perform("google") }.disabled(path.isEmpty)
            }
        }
        if id == "zoom" || id == "tencent-meeting" {
            if id == "zoom" {
                Picker("", selection: $mode) {
                    Text(t("云端", "Cloud")).tag(0)
                    Text(t("录制目录", "Recording folder")).tag(1)
                }.labelsHidden().pickerStyle(.segmented)
            }
            if id == "zoom" && mode == 0 {
                TextField("Zoom OAuth Client ID", text: $account)
                Button(t("在浏览器授权", "Authorize in browser")) { perform("zoom") }.disabled(account.isEmpty)
                Stepper(t("最近 \(days) 天", "Last \(days) days"), value: $days, in: 1...30)
                Toggle(t("包含 Team Chat", "Include Team Chat"), isOn: $chat)
            } else {
                if let location=RecordingFolder(id,saved:path.isEmpty ? nil:path) {
                    RecordingFolderPreview(location:location)
                    HStack {
                        Button(t("修改目录","Change folder")) {pick("folder")}
                        if location.custom {
                            Button(t("恢复默认","Use default")) {path=RecordingFolder.standard(id)?.path ?? ""}
                        }
                        Spacer()
                        Button(t("同步此目录", "Sync this folder")) {path=location.url.path;ask("folder")}.buttonStyle(.deskPrimary)
                    }.deskActionGroup()
                } else {Button(t("修改目录","Change folder")){pick("folder")}}
            }
        }
        if id == "imap" {
            Button(t("重新配置邮箱", "Configure mailbox")) { imap = true }
        }
        if cloud && !(id == "zoom" && mode == 1) {
            Text(t("连接后先同步，再检查钥匙串能否静默读取。检查通过后仍需核对下次自动同步时间。","After connecting, sync first and check silent Keychain access. Verify the next automatic sync separately.")).deskFont(.callout).foregroundStyle(.secondary)
            Divider()
            HStack {
                Button(t("同步", "Sync")) { ask("sync") }.buttonStyle(.deskPrimary)
                    .disabled(editingHub.busyID != nil || (!item.connected && !connectedThisVisit && item.lastSync == nil))
                Button(t("检查后台授权", "Check background access")) { perform("check") }
                    .disabled(!item.connected && !connectedThisVisit && item.lastSync == nil)
            }.deskActionGroup()
        }
        if materialsAuthorized == nil && (social || cloud) && (item.connected || connectedThisVisit) && !(id == "feishu" ? mode == 2 : social && mode == 1) {
            Button(t("移除本机凭据", "Remove saved credential"), role: .destructive) { ask("disconnect") }.buttonStyle(
                .link)
        }
    }
    func fileField(_ kind: String) -> some View {
        HStack {
            Button(kind == "folder" ? t("选择目录", "Choose folder") : t("选择文件", "Choose file")) { pick(kind) }
            Text(path.isEmpty ? t("尚未选择", "None selected") : URL(fileURLWithPath: path).lastPathComponent).lineLimit(
                1
            ).foregroundStyle(.secondary)
        }
    }
    @ViewBuilder var selection: some View {
        if id == "jarvis" {
            Text(
                t(
                    "勾选退出 MemoraX Work 后仍可刷新的来源。各来源的开关和同步方式优先。未设置时默认每 20 分钟。",
                    "Select sources to refresh after quitting MemoraX Work. Per-source switches and modes take precedence. Default 20 minutes."
                ))
        }
        if id == "x" {
            TextField(t("X 用户名", "X handle"), text: $account)
            fileField("zip")
            Text(t("直接选择 X 官方导出的 ZIP 数据包即可导入。", "Select your official X data archive ZIP to import directly."))
                .deskFont(.caption).foregroundStyle(.secondary)
            Link(t("前往 X 申请官方数据存档", "Request official X data archive"), destination: URL(string: "https://x.com/settings/download_your_data")!)
        }
        if let result {
            if social, let who=result.account { Label(who,deskIcon:"person.crop.circle").deskFont(.headline) }
            if result.dynamic == true {
                Text(t("原范围包含未来新增项。保存后会改成下方固定清单。", "Saving replaces the dynamic selection with a fixed list."))
                    .foregroundStyle(.orange)
            }
            HStack {
                TextField(t("搜索名称或标识", "Search name or ID"), text: $query)
                    .deskSearchRegion()
                Text(t("已选 \(selected.count)", "\(selected.count) selected")).monospacedDigit()
                Button(t("全选结果", "Select results")) { selected.formUnion(visible.map(\.id)) }
                Button(t("清空", "Clear")) { selected.removeAll() }
            }.deskActionGroup()
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(visible) { r in
                    Toggle(
                        isOn: Binding(
                            get: { selected.contains(r.id) },
                            set: { on in if on { selected.insert(r.id) } else { selected.remove(r.id) } })
                    ) {
                        HStack {
                            Text(verbatim: label(r)).lineLimit(1).truncationMode(.middle)
                            Spacer()
                            Text(verbatim: r.detail).foregroundStyle(.secondary).deskFont(.caption)
                        }.contentShape(Rectangle())
                    }.toggleStyle(.checkbox).help(r.id).padding(.vertical, 7)
                    Divider()
                }
            }
        }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                ConnectorLogo(id: id, size: 40)
                VStack(alignment: .leading, spacing: 4) {
                    Text(id == "jarvis" ? t("后台同步", "Background sync") : item.title(app.english)).deskFont(.title2.bold())
                    Text(t("设置仅保存在这台 Mac", "Settings stay on this Mac")).foregroundStyle(.secondary)
                }
                Spacer()
                if choices && !feishuCLI {
                    Button(result == nil ? t("读取范围", "Load choices") : t("重新读取", "Reload")) { perform("inventory") }
                        .disabled(busy)
                }
            }
            DeskScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    authFields
                    if choices && (!feishuCLI || result != nil) {
                        if social { Divider() }
                        if result == nil {
                            Text(
                                t(
                                    "点右上角「读取范围」查看可选项目，勾选后再保存。已有登录可直接读取。",
                                    "Load choices at top right, select and save. Existing logins can load directly.")
                            ).foregroundStyle(.secondary)
                        }
                        selection
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(5)
            }.deskSheetScroll().disabled(busy)
            if busy {
                HStack {
                    ProgressView().controlSize(.small)
                    Text(processingSlowly && ["zoom","tencent-meeting","browser","messages","whatsapp"].contains(id)
                         ? t("请检查 Mac 的访问提示。首次读取文件夹时，系统可能在等你允许访问。", "Check your Mac for a prompt to allow folder access.")
                         : t("正在处理。如浏览器弹出授权，请返回此处查看结果。", "Working. If prompted, authorize in your browser."))
                }
            }
            if let other = editingHub.busyID, other != item.id {
                Text(t("另一项同步正在进行。你可以先核对设置，等同步结束后再保存。", "Another sync is running. Review settings now and save when it finishes."))
                    .deskFont(.callout).foregroundStyle(.secondary)
            }
            if !feedback.isEmpty {
                Label(feedback, deskIcon: failed ? "exclamationmark.circle" : "checkmark.circle").foregroundStyle(
                    failed ? Color.orange : Color.green
                ).deskSelectableText()
                if failed, let permissionURL {
                    Link(id=="calendar" ? t("打开日历权限", "Open Calendar access") : t("打开完全磁盘访问", "Open Full Disk Access"), destination:permissionURL)
                }
            }
            HStack {
                Button(materialsAuthorized != nil ? t("取消", "Cancel") : feishuCLI ? t("关闭", "Close") : t("完成", "Done")) {
                    dismiss()
                }.keyboardShortcut(.cancelAction)
                Spacer()
                if choices && (!feishuCLI || result != nil) {
                    Button(
                        id == "jarvis"
                            ? t("保存计划", "Save schedule")
                            : id == "x" ? t("导入并同步", "Import & sync") : t("保存并同步", "Save & sync")
                    ) { ask("apply") }
                    .buttonStyle(.deskPrimary)
                    .disabled(
                        editingHub.busyID != nil || result == nil || (selected.isEmpty && id != "jarvis")
                            || (id == "x" && (account.isEmpty || path.isEmpty)))
                }
            }.disabled(busy).deskSheetFooter(outerInset: DeskSurfaceStyle.contentInset)
        }.padding(DeskSurfaceStyle.contentInset).sheetBounds(width: 580, height: 500).controlSize(.regular).textFieldStyle(.roundedBorder)
            .interactiveDismissDisabled(busy)
            .onChange(of: mode) { _, _ in
                if id == "feishu" { result = nil; selected = []; feedback = "" }
            }
            .onAppear {
                guard !attemptedDefaults else { return }
                attemptedDefaults = true
                if materialsAuthorized == nil && item.awaitingSelection {
                    connectedThisVisit = true
                    feedback = t("已保存授权。请读取范围，勾选项目后保存并同步。",
                                 "Access saved. Load choices, select items, then save and sync.")
                }
                if id == "feishu" && !usesToken {
                    mode = 2
                } else if id == "github" && ConnectorSetupDefaults.preferCLI(item.id, home: FileManager.default.homeDirectoryForCurrentUser) {
                    mode = 1
                }
                #if !JARVIS_MEMORY_TEST && !JARVIS_PREVIEW && !JARVIS_ASSISTANT_FIXTURE
                // Only local category names. No new account, network, calendar,
                // repository or conversation access on opening the setup screen.
                if id == "x", result == nil { perform("inventory") }
                #endif
                if id=="zoom" || id=="tencent-meeting" {
                    path=item.recordingLocation?.url.path ?? ""
                    if id=="zoom" && item.zoomDays==nil {mode=1}
                }
                days = item.zoomDays ?? 7
                chat = item.zoomChat
            }
            .deskAlert(
                t("确认更改", "Confirm changes"),
                isPresented: Binding(get: { !pending.isEmpty }, set: { if !$0 { pending = "" } })
            ) {
                let op = pending
                DeskAlertButton(t("取消", "Cancel"), role: .cancel) {}
                DeskAlertButton(t("确认", "Confirm")) { perform(op) }
            } message: {
                Text(warning)
            }
            .deskSheet(isPresented: $imap) {
                ConnectorIMAP { action in
                    ConnectorHub.shared.perform(action, id: id, project: app.projectRoot, english: app.english)
                    dismiss()
                }.environmentObject(app)
            }
    }
}
