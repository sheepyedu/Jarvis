"""Human connector guides. Each bilingual instruction names its location first."""


def at(zh, en, action):
    first, second = action.split("|")
    return f"在{zh}，{first}|{en}, {second}"


def app(action):
    return at(" MemoraX Work 里", "In MemoraX Work", action)


def settings(action):
    return at("「系统设置」里", "In System Settings", action)


def finder(action):
    return at("「访达」里", "In Finder", action)


def page(summary, steps, permissions, scope, check):
    return summary, steps, permissions, scope, check


DISK = [
    app("回到「连接器」列表，点右上角「同步与权限」里的「完全磁盘访问」。这项系统权限允许应用读取受保护的文件，请先确认正在使用的 MemoraX Work 来自你信任的安装包。|return to Connectors and open Sync & permissions at the top right. Click Full Disk Access. This grants access to protected files across your Mac, so check that you trust the installed copy of MemoraX Work."),
    settings("打开「隐私与安全性 → 完全磁盘访问权限」，找到 MemoraX Work，打开右侧开关。列表里缺少它时，点 ＋，按 ⇧⌘G，输入 `~/Applications/MemoraX Work.app` 并按回车。装在公共「应用程序」文件夹时，请选那里正在使用的那一份。|choose Privacy & Security → Full Disk Access and turn on MemoraX Work. If it’s missing, click +, press ⇧⌘G, enter `~/Applications/MemoraX Work.app` and press Return. If you installed it in the main Applications folder, select that copy instead."),
    settings("按提示用触控 ID 或 Mac 登录密码确认。若系统要求重启 MemoraX Work，先保存草稿，再点「退出并重新打开」。|confirm with Touch ID or your Mac login password. If asked to restart MemoraX Work, save any drafts and choose Quit & Reopen."),
    app("重新打开 MemoraX Work，在「设置 → 通用 → 系统权限」点「刷新检查」。看到「受保护目录可读」后，回到连接器点「读取范围」或「立即同步」。|reopen MemoraX Work and click Recheck in Settings → General → System permissions. Once protected folders are readable, return to the connector and click Load choices or Sync now."),
    settings("开关亮着，MemoraX Work 却仍提示「受保护目录不可读」时，先核对当前安装位置。选中列表里的旧 MemoraX Work，点减号移除这一项，再点加号添加正在使用的 MemoraX Work。按提示重启应用后再检查一次。|if the switch is on but MemoraX Work still reports that protected folders cannot be read, check the path to your current copy. Select the old MemoraX Work entry, click minus, then click plus and add the copy you use. Reopen the app as prompted and check again."),
]
SCOPE = app("点「保存并同步」，核对新增和移除的数量，再点「确认」。以后更改范围时，仍要保留的项目也要勾上。移出范围的本地副本可能会被清理。|click Save & sync. Check the numbers added and removed, then click Confirm. When you change the selection later, keep all the items you still want checked. MemoraX Work may clear local copies of excluded items.")
SYNC = app("点「立即同步」。读完弹窗里列出的内容和时间范围，点「同步」，等卡片上的时间更新。|click Sync now. Check what MemoraX Work will read and the period covered, then click Sync and wait for the time on the card to update.")
CLOUD = app("点「同步」，核对范围后点「确认」。完成后点「检查后台授权」，检查下次同步时 MemoraX Work 能否从这台 Mac 的钥匙串取到授权。|click Sync, review the scope and click Confirm. When it finishes, click Check background access to see whether MemoraX Work can retrieve the saved sign-in from Keychain next time.")
STATUS = "在 MemoraX Work 里，点「完成」回到列表，再打开这项连接。查看「最近成功同步」的时间是否与刚才的操作相符。|In MemoraX Work, click Done to return to the list and reopen the source. Its Last successful sync should now show the time of your test."
SAVED = "在 MemoraX Work 里，关闭「用于 MemoraX Work」可以暂停更新。点「设置连接 → 移除本机凭据」可删除这台 Mac 保存的登录信息，已有副本会保留。要结束服务商的授权，请在账号安全页面撤销对应的连接或专用密码。|In MemoraX Work, turn off Use in MemoraX Work to pause updates. Set up → Remove saved credential removes the saved sign-in on this Mac and leaves existing copies in place. To end the grant at the provider, revoke the connection or app password in your account’s security settings."
SCHEDULE = "在 MemoraX Work 里，默认每 20 分钟同步一次。点卡片上的间隔可调整时间。想自己决定何时更新，可以改选「按需同步」。已有设置会保留。|In MemoraX Work, scheduled sync defaults to every 20 minutes. Click the interval on the card to change it, or choose On demand to refresh manually. Existing settings are kept."
DOCS = [
    at(" Mac 的授权弹窗里", "In the macOS prompt", "确认请求来自 MemoraX Work，核对所选文件夹，再点「允许」。|check that MemoraX Work is asking to read the folder you selected and click Allow."),
    settings("若之前拒绝过访问「文稿」，打开「隐私与安全性 → 文件与文件夹」，展开 MemoraX Work，打开「文稿文件夹」，然后回到原卡片重试。|if you previously denied access to Documents, open Privacy & Security → Files & Folders, expand MemoraX Work and enable Documents Folder. Return to the card and try again."),
]

PAGES = {
    "jarvis": page(
        "这里可以查看各个来源的授权，选择退出 MemoraX Work 后仍要更新的资料。第一次使用时，建议先接一个熟悉的来源，核对几条记录，再决定还要接哪些。|Use these settings to review access and choose what keeps updating after you quit MemoraX Work. Start with one familiar source so you can check a few records before adding more.",
        [
            app("点侧边栏的「连接器」，搜索一个应用名。点名称打开详情，先看「用户指南」里的读取范围和准备事项。|choose Connectors in the sidebar and search for an app. Click its name and read the User guide to see which records it can use and what you need."),
            app("先打开「设置 → 通用 → 系统权限」，点「刷新检查」。按下面的授权步骤开启这个来源用到的权限。回到来源卡片，点「设置连接」登录或勾选范围。卡片上只有「立即同步」时，点它核对资料。|open Settings → General → System permissions and click Refresh. Follow the steps below for the permissions the source needs. Return to the card and click Set up to sign in or select items. For a Sync now button, click it to review the data."),
            app("回到「连接器」列表，点右上角的刷新按钮。找到刚才的来源，确认最近同步时间和开关状态。|go back to Connectors and click the refresh icon at the top right. Find the source and check its sync time and switch."),
            app("点已连接来源的同步方式。定时同步默认每 20 分钟一次，可点间隔菜单另选时间，或用「自定义…」填写分钟数。选「按需同步」后，由你手动更新。|click the sync mode for the connected source. Scheduled sync defaults to every 20 minutes. Choose another interval or select Custom… and enter minutes. Choose On demand for manual updates."),
            app("希望退出应用后也能同步时，点「同步与权限 → 后台同步 → 读取范围」。从可选列表中勾选所有想保留的后台来源。|to sync after quitting the app, open Sync & permissions → Background sync → Load choices. Select every eligible source you want to keep running in the background."),
            app("点「保存计划」，核对清单后点「确认」。列表里已暂停或设为按需同步的来源仍按各自设置运行。|click Save schedule, review the list and click Confirm. Each source keeps its own pause and on-demand settings."),
        ],
        DISK + [
            settings("需要回复提醒时，打开「通知 → MemoraX Work」，开启「允许通知」。首次设置窗口中还可以把 MemoraX Work 图标拖进对应权限列表，再点「刷新检查」。|for reply alerts, open Notifications → MemoraX Work and enable Allow Notifications. During first setup you can drag the MemoraX Work icon into the appropriate permissions list, then click Recheck in MemoraX Work."),
            settings("需要控制原应用窗口时，打开「隐私与安全性 → 辅助功能」，添加 MemoraX Work 并打开开关。日历读取请从 MemoraX Work 的「日历」卡片点「日历授权」单独申请。|to let MemoraX Work control another app’s window, open Privacy & Security → Accessibility, add MemoraX Work and turn it on. Calendar access has its own Allow Calendar button on the Calendar card in MemoraX Work."),
        ],
        "每个来源的账号和读取范围由它自己的卡片管理。后台计划决定退出后哪些来源继续运行，录音听取需要保持 MemoraX Work 打开。|Each source has its own account and selection. The background schedule controls which sources run after you quit. Keep MemoraX Work open for audio processing.",
        "在 MemoraX Work 里，等一个同步间隔后再看各来源的成功时间。已有旧计划时，打开「迁移旧任务」，核对来源后点「迁移」，再检查一次。|In MemoraX Work, check each source’s last successful sync after one interval. If Migrate jobs appears, review the sources, choose Migrate and check the times again.",
    ),
    "browser": page(
        "把这台 Mac 上 Safari、Chrome、Edge 或 Brave 的浏览历史加入时间线，帮你随时找回看过的网页。Chrome 系浏览器可按个人资料自由选择。|Add browsing history from Safari, Chrome, Edge or Brave on this Mac to your timeline so you can quickly find pages you visited. Chromium browsers can be selected per profile.",
        [
            at("浏览器里", "In your browser", "切到准备接入的个人资料，访问一个容易辨认的网页。打开「历史记录」，确认能看到这个网页和访问时间。|switch to the profile you want to connect and visit a recognizable page. Open History and check that the page and visit time appear."),
            app("打开「连接器 → 浏览器」，点「设置连接」和「读取范围」。遇到访问提示或看不到 Safari 时，按下方步骤开通完全磁盘访问，再点「重新读取」。|open Connectors → Browsers, then Set up → Load choices. If access is denied or Safari is missing, follow the Full Disk Access steps below and click Reload."),
            app("按名称核对每个 Chrome、Edge 或 Brave 个人资料，只勾选你要接入的账号。需要 Safari 时单独勾上 Safari。|check each Chrome, Edge or Brave profile name and select the ones you use. Select Safari separately if you want its history too."),
            SCOPE,
        ],
        DISK,
        "读取的是本机历史中保存的网页信息和访问时间（支持 Safari、Chrome、Edge、Brave）。浏览器开了跨设备同步时，这里也可能有手机上的访问记录。已有的排除域名会保留。|MemoraX Work reads page details and visit times from local history (Safari, Chrome, Edge, Brave). If your browser syncs across devices, that can include visits from your phone. Existing domain exclusions remain in place.",
        "在浏览器里，核对那条访问记录属于哪个个人资料。若同步时提示历史记录正被占用，请先完全退出对应浏览器，再回 MemoraX Work 点「立即同步」。若用的是隐私窗口，请换普通窗口访问一次。|In your browser, check which profile contains the visit. If history is locked or busy, quit the browser completely and retry Sync now in MemoraX Work. Private windows are not recorded.",
    ),
    "messages": page(
        "选择需要回顾的「信息」对话，方便按日期查找约定。可选范围取决于这台 Mac 已经收到的 iMessage、短信和 RCS 记录。|Choose conversations from Messages to look up plans by date. The available iMessage, SMS and RCS history depends on what this Mac has received.",
        [
            at(" Mac 的「信息」里", "In Messages on your Mac", "用自己的 Apple 账号登录。打开「信息 → 设置 → iMessage」，确认账号和你平时收消息的地址。|sign in with your Apple Account. Open Messages → Settings → iMessage and check your account and receiving addresses."),
            at("「信息」里", "In Messages", "打开要接入的对话，等最近的消息加载出来。若你已开启 iCloud 云端信息，可在 iMessage 设置里点「立即同步」。|open the conversation and wait for recent messages. If Messages in iCloud is enabled, click Sync Now in iMessage settings."),
            app("先按下方步骤完成完全磁盘访问授权，再打开「连接器 → 信息 → 设置连接」，点「读取范围」。|follow the Full Disk Access steps below, then open Connectors → Messages → Set up and click Load choices."),
            app("用姓名、号码或群名搜索，核对后逐个勾选。同名会话可把鼠标停在名称上查看标识。点「全选结果」会同时勾选当前搜索结果。|search by name, phone number or group. Hover over a name to check its ID before selecting. Select results checks all current search matches."),
            SCOPE,
        ],
        DISK,
        "MemoraX Work 读取你选定的会话文字。群聊也包含其他成员的发言，请先确认这些内容适合用于个人整理。|MemoraX Work reads text from the conversations you select. Group conversations include other people’s messages, so check what you want to include in personal reviews.",
        "在 MemoraX Work 里，找不到某个号码时，先核对它是否出现在 Mac 的「信息」中，再回「设置连接」点「重新读取」。|In MemoraX Work, if a number is missing, check that it appears in Messages on this Mac, then choose Set up → Reload.",
    ),
    "whatsapp": page(
        "从这台 Mac 已下载的 WhatsApp 聊天中选择联系人或群组。MemoraX Work 可以据此整理文字里的约定和后续事项。|Choose contacts or groups from WhatsApp chats downloaded to this Mac. MemoraX Work can use their messages to summarize plans and follow-ups.",
        [
            at(" Mac 的 WhatsApp 里", "In WhatsApp on your Mac", "首次使用时打开设备关联页面，等二维码出现。若已经能看到聊天列表，直接从第 3 步开始。|open the device linking screen and wait for the QR code. If your chat list is already visible, go to step 3."),
            at("手机的 WhatsApp 里", "In WhatsApp on your phone", "从「设置」或右上角菜单进入「已关联设备」，点「关联设备」，按手机提示验证身份，再扫描自己 Mac 上的二维码。|open Linked devices from Settings or the top-right menu. Tap Link a device, verify your identity and scan the code on your own Mac."),
            at(" Mac 的 WhatsApp 里", "In WhatsApp on your Mac", "打开一个熟悉的会话，等最近几条消息下载完成。|open a familiar conversation and wait for the latest messages to download."),
            app("打开「连接器 → WhatsApp → 设置连接」，点「读取范围」。若提示读取受限，请先按下方说明授权，再点「重新读取」。|open Connectors → WhatsApp → Set up and click Load choices. If access is restricted, follow the steps below and click Reload."),
            app("按联系人或群名搜索并勾选。点「全选结果」之前先浏览一遍匹配的会话。|search by contact or group name and select chats. Review the matches before clicking Select results."),
            SCOPE,
        ],
        DISK,
        "同步范围由当前关联账号、Mac 上已有的聊天和勾选的会话共同决定。群聊会带入其他成员的文字。|The linked account, local history and selected chats determine what syncs. Group chats include messages from other members.",
        "在 WhatsApp 里，换过账号或重新关联过设备后，先等聊天加载完成，再回 MemoraX Work 重新勾选会话。|In WhatsApp, after switching accounts or relinking a device, wait for chats to finish loading. Then review your selection again in MemoraX Work.",
    ),
    "usage": page(
        "想回忆某天下午先开了哪些应用，可以查看这台 Mac 最近七个自然日的前台使用时段。应用留在前台时，人也可能已经离开电脑。|Review which apps were in front on this Mac during the last seven calendar days. This can help reconstruct an afternoon, though an app can stay in front while you’re away.",
        [
            app("打开「连接器 → 应用使用」。这项数据来自 macOS，先按下方说明完成完全磁盘访问授权。|open Connectors → App Usage. These records come from macOS. Follow the Full Disk Access steps below first."),
            app("重新打开「应用使用」，查看同步间隔。想回顾的日期应在最近七天内。|reopen App Usage and check the sync interval. Choose a day within the last seven days to review."),
            SYNC,
            app("同步完成后，核对「应用使用」卡片上的最近同步时间。|check the last sync time on the App Usage card."),
        ],
        DISK,
        "记录按应用切换时间划分，已有的排除项继续生效。可用时段记录回想先后顺序。|Intervals follow changes in the foreground app. Existing exclusions still apply. Use the durations as a guide to the sequence of events.",
        "在 MemoraX Work 里，如果缺少记录，请核对日期、排除项和最近一次同步时间。|In MemoraX Work, check the date, exclusions and last sync time if records are missing.",
    ),
    "calendar": page(
        "把上课、开会或家里的安排放进复盘。你可以按账号选择其中几个日历，MemoraX Work 只读取日程，原来的邀请和提醒保持原样。|Include classes, meetings or family plans in reviews. You can choose individual calendars by account. MemoraX Work reads events and leaves invitations and alerts as they were.",
        [
            at(" Mac 的「日历」里", "In Calendar on your Mac", "查看左侧日历列表。若缺少账号，选菜单栏「日历 → 添加账户」，选服务商并登录，按提示开启日历同步。|check the calendar list on the left. To add an account, choose Calendar → Add Account in the menu bar, select the provider, sign in and enable calendars."),
            at("「日历」里", "In Calendar", "找到最近的一项日程，记住它的日期和所属日历。工作和私人账号下可能都有名为「日历」的项目。|find a recent event and note its date and calendar. Two different accounts can have calendars with the same name."),
            app("打开「连接器 → 日历」，点「日历授权」。已有权限时可以直接点「设置连接」。|open Connectors → Calendar and click Allow Calendar. If access has already been granted, click Set up."),
            at(" Mac 的日历授权弹窗里", "In the macOS Calendar prompt", "选「允许完全访问」。这是 macOS 用于查看已有日程的选项。|choose Allow Full Access so MemoraX Work can read existing events."),
            app("点「设置连接 → 读取范围」，按账号勾选日历。想限定范围时请先保存选择，首次直接点「立即同步」会读取所有可见日历。|click Set up → Load choices and select calendars by account. Save your selection first to limit access. Using Sync now before saving a selection reads all visible calendars."),
            SCOPE,
        ],
        [
            settings("若之前只允许添加日程，打开「隐私与安全性 → 日历」，找到 MemoraX Work，把权限改为「完全访问」。|if you allowed adding events only, open Privacy & Security → Calendars, find MemoraX Work and select Full Access."),
            app("返回「日历」卡片。看到「设置连接」后，打开它并点「读取范围」，核对刚才记下的日历。|return to the Calendar card. Open Set up → Load choices and check for the calendar you noted earlier."),
        ],
        "默认范围是今天前后各 30 天。复盘使用日程安排的时间，实际出席情况还要看参会记录。|The default range covers 30 days before and after today. Reviews use scheduled times. Check attendance records to see who actually joined.",
        "在「日历」里，确认事件所在的账号已同步到 Mac。回到 MemoraX Work 重新读取范围，查看同名日历旁边的账号。|In Calendar, check that the account containing the event has synced to your Mac. Reload the choices in MemoraX Work and compare accounts beside duplicate calendar names.",
    ),
    "feishu": page(
        "从「记忆 → 资料 → 飞书导入」选择文档或近 7 天的会议纪要，授权后返回预览，确认导入即可保存本机副本。单份上限 25 MiB。点「连接飞书」并选择「飞书 CLI」。若未找到兼容版本，点「安装并连接飞书」即可下载并校验官方 CLI，无需 npm。按浏览器提示配置并登录，核对账号后点「完成配置」。只有同步聊天才需要点「选择同步会话」，勾选后点「保存并同步」。以下步骤适用于浏览器授权。|In Memory → Materials → Import from Feishu, select a document or notes from the past seven days. After authorization, preview and confirm to save a local copy up to 25 MiB. Choose Connect Feishu → Feishu CLI. If no compatible version is found, click Install and connect Feishu to download and verify the official CLI without npm. Follow the browser prompts, verify your account and click Finish setup. To sync chats, click Choose chats to sync, select conversations and click Save & sync. The following steps cover Browser OAuth.",
        [
            at("飞书开放平台网页上", "On the Feishu Open Platform", "用工作账号登录「开发者后台」，新建或打开「企业自建应用」。按下方「需要的权限」申请并发布版本。|sign in to the developer console with your work account and open or create an enterprise custom app. Request the permissions below and publish a version."),
            at("飞书应用的「安全设置 → 重定向 URL」", "In the app’s Security Settings → Redirect URLs", "添加 `http://127.0.0.1:56330/feishu/callback` 并保存。|add `http://127.0.0.1:56330/feishu/callback` and save."),
            at("飞书应用的「凭证与基础信息」页", "On the app’s Credentials & Basic Info page", "复制以 `cli_` 开头的 App ID 和 App Secret。|copy the App ID beginning with `cli_` and the App Secret."),
            app("打开「连接器 → 飞书 → 连接飞书」（已连接时点「设置连接」），选择「浏览器授权」，填入 App ID 与 App Secret。|open Connectors → Feishu → Connect Feishu (Set up if already connected). Under Browser OAuth, paste the App ID and App Secret."),
            app("点「在浏览器授权飞书」，在弹出的飞书网页核对权限并同意授权。授权成功后凭据会加密存入本机钥匙串并自动续期。|click Authorize in browser and approve the permissions on Feishu. Credentials are saved in Keychain and renewed automatically."),
            app("点「读取范围」。核对账号和组织后，搜索群名或联系人并勾选想整理的对话。遇到同名群，先核对会话标识。|click Load choices, verify your account and organization, search for groups or people and select conversations."),
            SCOPE,
        ],
        [
            at("飞书应用的「权限管理」页", "On the app’s Permissions page", "选择用户身份，开通 `im:chat:read`、`im:message:readonly`、`im:message.p2p_msg:get_as_user`、`im:message.group_msg:get_as_user`、`im:chat.members:read`、`contact:user.base:readonly` 和 `offline_access`（用于自动续期）。|choose user identity and enable `im:chat:read`, `im:message:readonly`, `im:message.p2p_msg:get_as_user`, `im:message.group_msg:get_as_user`, `im:chat.members:read`, `contact:user.base:readonly` and `offline_access` (for auto-renewal)."),
            at("飞书应用的「权限管理」页", "On the app’s Permissions page", "若只从「资料」导入，无需聊天权限或选择会话。请开通 `offline_access`、`docx:document:readonly`、`docs:permission.member:auth` 和 `docs:document:export`。文档另需 `search:docs:read`、`wiki:node:retrieve`。会议另需 `vc:meeting.search:read`、`vc:meeting.meetingevent:read`、`vc:note:read`、`vc:record:readonly` 和 `minutes:minutes.artifacts:read`。|for Materials, skip chat permissions and selection. Enable `offline_access`, `docx:document:readonly`, `docs:permission.member:auth` and `docs:document:export`. For documents add `search:docs:read` and `wiki:node:retrieve`. For meetings add `vc:meeting.search:read`, `vc:meeting.meetingevent:read`, `vc:note:read`, `vc:record:readonly` and `minutes:minutes.artifacts:read`."),
            at("飞书应用的「版本管理与发布」页", "On the Feishu version and release page", "创建版本，确认可用范围包含自己的账号，提交发布。若组织要求审批，等管理员批准后再授权。|create a version, include your account in its availability range and submit it for release."),
        ],
        "在「飞书 CLI」中选择配置并核对账号。首次使用时在浏览器配置应用并授权。导入只申请当前步骤需要的权限，不读取聊天。补充授权会更新全局配置，MemoraX Work 会一并请求已有权限。断开连接仅解除本机绑定，保留全局登录和已导入的资料。|In Feishu CLI, select a profile and verify the account. Complete any setup and authorization in your browser. Imports request access by step and do not read chats. Granting more access updates the global profile and requests its existing permissions again. Disconnecting keeps the global login and imported files.",
        "若提示权限不足，请确认飞书应用已开通并发布对应权限，然后重新授权。只有使用「浏览器授权」时才需要配置回调地址和 offline_access。授权后回到资料预览，再确认导入。|If access is missing, enable and publish the required permissions in Feishu, then authorize again. Only Browser OAuth needs the redirect URL and offline_access setup. Review the preview and confirm the import after authorization.",
    ),
    "github": page(
        "把指定 GitHub 仓库的提交、议题、拉取请求和评审记录带进复盘。默认使用 Fine-grained 访问令牌即可直接连接。|Bring commits, issues, pull requests and reviews from chosen GitHub repositories into your reviews using a Fine-grained personal access token.",
        [
            app("打开「连接器 → GitHub → 设置连接」。选「访问令牌」，点「前往服务商」。浏览器会打开 GitHub 的令牌设置页面。|open Connectors → GitHub → Set up. Choose Access token and click Open provider to reach the token settings on GitHub."),
            at(" GitHub 网页上", "On GitHub", "登录后点头像，进入 Settings → Developer settings → Personal access tokens → Fine-grained tokens，点 Generate new token。|sign in, open your profile menu and choose Settings → Developer settings → Personal access tokens → Fine-grained tokens. Click Generate new token."),
            at("令牌创建页", "On the token form", "给令牌起一个容易辨认的名称，选择过期时间。Resource owner 选仓库所属的个人或组织。|enter a recognizable token name, choose an expiration date and set Resource owner to the person or organization that owns the repository."),
            at("令牌创建页", "On the token form", "找到 Repository access，选 Only select repositories，逐个添加目标仓库。按下方说明设置只读权限，核对后点 Generate token，复制新生成的令牌。|under Repository access choose Only select repositories and add the repositories. Set the read permissions described below. Review the selection, click Generate token and copy the new token."),
            app("把令牌粘贴到 GitHub personal access token 输入框，点「验证并保存」。令牌和密码一样，请只在专用输入框里使用。|paste the token into GitHub personal access token and click Verify & save. Treat it like a password and use only the designated field."),
            app("点「读取范围」。若已出现列表，直接确认显示的是刚才登录的账号。搜索「所有者/仓库名」，核对后勾选。|click Load choices if needed and verify the account. Search by owner/repository and select the matching entries."),
            SCOPE,
        ],
        [
            at(" GitHub 令牌的 Permissions 区域", "In the token’s Permissions section", "添加 Repository permissions。把 Contents、Issues、Pull requests 和 Discussions 设为 Read-only。保留用于识别仓库的 Metadata 读取权限。|add repository permissions. Set Contents, Issues, Pull requests and Discussions to Read-only. Keep Metadata read access for repository details."),
            at(" GitHub 组织页面", "On the GitHub organization page", "如果组织要求单点登录，按提示登录。令牌显示 Pending 时，请等组织所有者批准，再回 MemoraX Work 点「重新读取」。|complete single sign-on if required. If the token is Pending, wait for the organization owner’s approval, then click Reload in MemoraX Work."),
        ],
        "首次同步可能读取默认分支的历史活动和目前可见的评论、评审及讨论。令牌授予的 Contents 权限能读取仓库内容，请仔细核对仓库清单。|The first sync can include default branch history and visible comments, reviews and discussions. Contents permission grants read access to repository contents, so check the repository list carefully.",
        "在 MemoraX Work 里，若看不到私有仓库，先核对仓库所有者，再检查令牌有效期、所选仓库和组织审批状态。|In MemoraX Work, if a private repository is missing, check its owner, token expiry, repository selection and organization approval.",
    ),
    "notion": page(
        "把指定 Notion 页面的内容交给 MemoraX Work 整理。你在 Notion 里选哪些页面分享给这个连接，就决定了 MemoraX Work 能读到哪些资料。|Use selected Notion pages in your reviews. The pages you share with this connection in Notion determine what MemoraX Work can read.",
        [
            at(" Notion 开发者网页上", "In the Notion developer portal", "用工作区所有者账号登录，先在侧边栏切到目标工作区。打开 Developer connections，点 New connection，填写名称，Authentication method 选 API token，点 Create connection。|sign in as a workspace owner and choose the workspace in the sidebar. Open Developer connections → New connection, enter a name, select API token as the authentication method and click Create connection."),
            at("刚创建的连接页面", "On the new connection page", "打开 Configuration，在 Capabilities 中保留 Read content，保存设置。|open Configuration. Under Capabilities, enable Read content and save your settings."),
            at("同一连接的 Content access 页", "On the connection’s Content access tab", "添加希望 MemoraX Work 读取的页面或数据库，检查它们下面的子页面，再保存。建议先分享一页容易辨认的笔记。|add the pages or databases MemoraX Work should read. Check which subpages are included and save. Start with one recognizable page."),
            at(" Notion 的 Configuration 页", "On Notion’s Configuration tab", "复制这条连接的 API token。请保管好令牌，只在 MemoraX Work 中填写。|copy the connection’s API token. Keep the token private and enter it only in MemoraX Work."),
            app("打开「连接器 → Notion → 设置连接」，把密钥粘贴到 Integration token，点「验证并保存」。|open Connectors → Notion → Set up, paste the token into Integration token and click Verify & save."),
            CLOUD,
        ],
        [
            at(" Notion 工作区里", "In the Notion workspace", "创建连接需要工作区所有者权限。普通成员可以请所有者代为创建，并在自己的 Mac 上通过组织认可的方式配置密钥。|a workspace owner must create the connection. If you’re a member, ask an owner to create it and arrange secure setup on your Mac."),
            at("要共享的 Notion 页面右上角", "At the top right of a Notion page", "也可以从「… → 连接」添加这条连接。核对名称和包含的子页面，再确认共享。|you can also use … → Connections to add the connection. Check its name and the included subpages before confirming."),
        ],
        "首次默认最多同步 20 项。分享父页面后，其子页面也可被读取。只想整理一份笔记时，直接分享那一页。|The default first sync reads up to 20 items. Sharing a parent page also grants access to its children. To include a single note, share that page directly.",
        "在 Notion 里，若有页面缺失，核对连接所在的工作区和 Content access 清单，保存后再回 MemoraX Work 点「同步」。|In Notion, check the workspace and Content access list for a missing page. Save changes, then click Sync in MemoraX Work.",
    ),
    "gmail": page(
        "提供两种接入方式：个人 Gmail 推荐使用 16 位「应用专用密码」，1 分钟就能完成连接；也可以导入 Google 桌面客户端 JSON 使用 OAuth 登录，读取更完整的邮件范围。|Connect Gmail in two ways: personal accounts can sign in in a minute with a 16-character App Password, or import a Google desktop OAuth client JSON for broader mailbox coverage.",
        [
            at(" Google 账号安全页上", "In your Google Account", "使用应用专用密码时，开启两步验证后打开 `https://myaccount.google.com/apppasswords`，为 MemoraX Work 生成 16 位专用密码。若改用 Google OAuth，直接跳到第 4 步。|for an app password, turn on 2-Step Verification and create a 16-character password for MemoraX Work at `https://myaccount.google.com/apppasswords`. Skip to step 4 for OAuth."),
            at(" Google 账号里", "In your Google Account", "个人 Gmail 已默认开启 IMAP，直接进入下一步即可。如果安全页里没有应用专用密码入口（或使用企业/学校账号），请跳到第 4 步使用 Google OAuth。|personal Gmail already has IMAP enabled. If app passwords are unavailable (such as on managed accounts), skip to step 4 and use Google OAuth."),
            app("打开「连接器 → Gmail → 设置连接」，在默认的「应用专用密码」页填入 Gmail 邮箱与 16 位密码（分组空格会自动忽略），点「验证并保存」。|open Connectors → Gmail → Set up. On the default App password tab, enter your Gmail address and 16-character password (spaces are ignored), then click Verify & save."),
            app("使用 OAuth 时，切到「Google OAuth 配置」，点「选择文件」导入桌面客户端 JSON，再点「使用 Google 登录」。还没有 JSON 时，可在 Google Cloud 控制台启用 Gmail API、在「受众」页配置测试用户（点「发布应用」可避免测试态 7 天过期），再创建「桌面应用」OAuth 客户端并下载 JSON。|for OAuth, switch to Google OAuth JSON, click Choose file to pick your desktop client JSON, and click Sign in with Google. To create one, enable Gmail API in Google Cloud, configure Audience (publish the app to avoid 7-day test expiry), and download a Desktop app OAuth client JSON."),
            CLOUD,
        ],
        [
            at(" Google 账号里", "In your Google Account", "应用专用密码基于两步验证生成，可随时在安全页单独撤销；MemoraX Work 通过只读 TLS IMAP（993 端口）读取邮件，保持原邮件状态不变。|app passwords require 2-Step Verification and can be revoked individually at any time. MemoraX Work connects read-only over TLS IMAP (port 993) and leaves mail status unchanged."),
            at(" Google 授权网页上", "On the Google authorization page", "使用 OAuth 时，核对账号与 `gmail.readonly` 只读范围。处于测试态的 OAuth 应用有效期为 7 天，在 Google Cloud「受众」页发布应用即可长期有效。|for OAuth, verify your account and the `gmail.readonly` scope. Test apps expire after 7 days; publish the app under Audience in Google Cloud for ongoing access."),
        ],
        "应用专用密码模式只读收件箱最近邮件；OAuth 模式覆盖收件箱、已发送和归档邮件，并自动跳过草稿、垃圾邮件与回收站。|App password mode reads recent inbox mail; OAuth mode covers inbox, sent and archived mail while skipping drafts, spam and trash.",
        "如遇登录失败，请确认填入的是新生成的 16 位应用专用密码（而非 Google 登录密码）；使用 OAuth 时请确认邮箱已加入测试用户或应用已发布。|If sign-in fails, confirm you used a fresh 16-character app password rather than your regular password. For OAuth, check Audience, test users or organization policy.",
    ),
    "imap": page(
        "适用于支持 IMAP 专用密码登录的个人或单位邮箱。Gmail 请直接用「Gmail」连接。Outlook.com 用户可以把单封邮件导出为 EML，再用「本地邮件」导入。MemoraX Work 通过加密连接读取收件箱，首次默认取最近 3 封，保留邮件原来的已读状态。|Connect mailboxes that support IMAP with an app password. Gmail has its own connector. For Outlook.com, export a message as EML and use Mail Files. MemoraX Work uses an encrypted connection and initially reads the latest three inbox messages, keeping their read status intact.",
        [
            at("邮箱服务商的网页上", "On your mail provider’s website", "登录邮箱，打开「设置」，寻找「邮件客户端」「收发信」或「POP3/IMAP」选项，开启 IMAP 并保存。|sign in and open Settings. Look for Mail clients, Send and receive, or POP3/IMAP. Enable IMAP and save."),
            at("邮箱的「账号安全」页", "On the account security page", "找到「客户端专用密码」或「授权码」，按提示验证身份。为这台 Mac 生成一份专用密码，先保留这个页面。|find App passwords or Authorization codes. Verify your identity, generate an app password for this Mac and keep the page open."),
            at("服务商的帮助页面", "In the provider’s setup instructions", "查找「IMAP 收件服务器」，记下官方域名、登录名格式和端口。这里需支持 TLS 加密的 993 端口。|look up the incoming IMAP server. Note the official hostname and required username format. This connector uses TLS on port 993."),
            app("打开「连接器 → 其他邮箱」，点「连接邮箱」。|open Connectors → Other Mail and click Connect mailbox."),
            app("先填完整邮箱地址或服务商指定的登录名。常用邮箱会自动填入「收件服务器」。请对照服务商官网核对，留空或有出入时可手动修改。点「恢复建议」可以换回建议值。|enter the login your provider specifies in Email address or IMAP username. MemoraX Work suggests an incoming server for common providers. Check it against your provider’s instructions and edit it if needed. Click Use suggestion to restore the suggested value."),
            app("服务器一栏只填域名，例如 `imap.example.org`。把第 2 步的授权码填进「客户端授权码或 App 专用密码」，点「连接并读取」。修改账号或服务器后，请重新输入授权码。|enter only the server hostname, for example `imap.example.org`. Paste the code from step 2 into Authorization code or app password and click Connect and read. Changing the account or server clears the code. Enter it again if needed."),
            app("核对弹窗里的登录名和收件服务器。确认无误后点「确认连接」，需要修改时点「返回核对」。|check the login and incoming server in the dialog. Click Confirm connection to proceed or Go back to make changes."),
            app("首次同步成功后，点「设置连接 → 检查后台授权」，检查下次能否从钥匙串取得授权。|after the first sync, choose Set up → Check background access to test whether MemoraX Work can retrieve the sign-in from Keychain."),
        ],
        [
            at("邮箱服务商的网页上", "On your mail provider’s website", "使用 QQ 邮箱时，在账户或安全设置里开启 IMAP，验证后生成授权码。使用网易邮箱时，点「设置 → POP3/SMTP/IMAP」，开启 IMAP 后点「新增授权密码」。|for QQ Mail, enable IMAP in Account or Security settings and verify your identity to generate a code. In NetEase Mail, choose Settings → POP3/SMTP/IMAP, enable IMAP and generate an app password."),
            at(" Apple 账号网页上", "On the Apple Account website", "使用 iCloud 邮箱时，点「登录和安全 → App 专用密码」，为 MemoraX Work 生成密码。MemoraX Work 默认用 @ 前的名称登录，需要时可勾选「使用完整邮箱地址登录」。|for iCloud Mail, open Sign-In and Security → App-Specific Passwords and generate one for MemoraX Work. MemoraX Work uses the part before @ by default. Choose Use the full address to sign in if needed."),
            at("邮箱服务商的网页上", "On your mail provider’s website", "核对授权码的使用范围。服务商授予的权限可能比收件箱读取更广。若只允许网页登录，可以先导出单封邮件，再用「本地邮件」导入。|review what the app password permits. The provider may grant wider access than reading your inbox. For web-only sign-in, export an individual message and use Mail Files."),
            app("登录信息会发往你填写的服务器。用户名和专用密码可用英文、数字和常用半角符号。复制密码时只去掉服务商为便于阅读添加的分组空格。|your sign-in goes to the server you entered. Use printable ASCII for the username and app password. Remove only spaces the provider added to group the code."),
        ],
        "登录信息保存在 Mac 钥匙串里，邮件副本保存在本机。这个入口只读取收件箱。|The sign-in is saved in Mac Keychain. Synced mail is stored locally. This option reads the inbox only.",
        "在邮箱网页上，登录失败时确认 IMAP 已开启、授权码仍有效，再核对登录名是否需要包含完整的邮箱域名。|On the provider’s website, check that IMAP is enabled and the code is current. Verify whether the login needs the full email address.",
    ),
    "eml": page(
        "只想整理某一封信时，可以把原始邮件保存为 EML 文件交给 MemoraX Work。你可以自己挑选内容，邮箱账号仍由原来的邮件应用管理。|To include just one email, save its original message as an EML file. Choose the exact message while keeping your account in your usual mail app.",
        [
            at("邮件应用里", "In your mail app", "打开目标邮件，在「文件 → 存储为」里选原始邮件格式。使用 Gmail 网页版时，点这封邮件右上角「更多 → 下载邮件」。|open the message. Use File → Save As and choose the raw message format. In Gmail on the web, open More → Download message on the individual message."),
            finder("核对文件名和保存位置。请选以 `.eml` 结尾的原始邮件，打印得到的 PDF 适合阅读，导入时仍需原始邮件。|check the file name and location. Look for the original `.eml` message. If you saved a PDF by printing, use the mail app’s message download instead."),
            app("打开「连接器 → 本地邮件」，点「导入 EML」。|open Connectors → Mail Files and click Import EML."),
            at("文件选择窗口里", "In the file picker", "找到刚保存的邮件，选中后点「导入」，等卡片显示导入结果。|select the saved message, click Import and wait for the import result on the card."),
            app("回到「本地邮件」，检查导入时间。默认每 20 分钟重读这份文件，想保留一次导入的结果可以选「按需同步」。|return to Mail Files and check when the message was imported. MemoraX Work rereads that file every 20 minutes by default. For a single import, select On demand."),
        ],
        DOCS,
        "导入时解析邮件和附件信息，附件仅保留名称。定时同步会重新读取已选的同一份文件。|MemoraX Work parses the message and attachment details. Only attachment names are retained. Scheduled sync rereads the same selected file.",
        "在 MemoraX Work 里，若提示文件位置有变化，请重新选择最初导入的文件。想持续整理多封邮件时，可改用 Gmail 或「其他邮箱」。|In MemoraX Work, select the original file again if asked about a changed location. To keep up with multiple messages, connect Gmail or Other Mail.",
    ),
    "x": page(
        "直接导入 X 官方导出的 ZIP 数据存档，任意浏览器都可使用。|Import your official X data archive ZIP directly from any browser.",
        [
            at(" X 网页上", "On X", "登录账号，打开「设置和隐私 → 你的账号 → 下载你的数据存档」，完成身份验证后提交申请。|sign in and open Settings and privacy → Your account → Download an archive of your data. Verify your identity and request the archive."),
            finder("收到 X 通知后下载原始 ZIP 文件，保持压缩包原样即可。|download the original ZIP file when ready and keep it zipped."),
            app("打开「连接器 → X → 设置连接」（若未显示类别请点「读取范围」），填写归档对应的 X 用户名并勾选想导入的类别（帖子、回复、点赞、书签）。|open Connectors → X → Set up (click Load choices if categories are hidden), enter the archive owner’s handle and select the categories you want (posts, replies, likes, bookmarks)."),
            app("点「选择文件」选中下载的 X 存档 ZIP，核对用户名与类别后点「导入并同步」并确认。|click Choose file, select your X archive ZIP, verify the handle and categories, then click Import & sync and confirm."),
        ],
        [
            app("导入过程只需读取你选中的 ZIP 文件，允许访问后即可完成解析。|MemoraX Work only needs read access to the ZIP file you choose."),
        ],
        "解析所选 ZIP 中的帖子、回复、点赞与书签（具体条目以存档内容为准）。记录保存在本机，开启 AI 整理后按需交给所选模型处理；之后调整勾选类别会保留此前已导入的记录。|Imports posts, replies, likes and bookmarks included in the selected ZIP. Records stay on your Mac and are sent to your chosen model only when AI review is enabled; changing categories keeps previously imported records.",
        "导入完成后回到「连接器 → X」查看已同步条目数与时间。需要更新时，重新从 X 下载最新 ZIP 存档并再次导入即可。|Return to Connectors → X to check the imported count and timestamp. Download a fresh ZIP from X whenever you want to refresh.",
    ),
    "jarvis-pulse": page(
        "MemoraX Work 是运行在 Apple Watch 上的独立抗打断人声录音与待办伴侣。手表端实时分辨环境噪声与人类交流声音，自动丢弃纯噪音，只把完整的人声交流片段按时间命名同步至 iCloud Drive，由 Mac 版 MemoraX Work 经 Astra 6.3 还原精确时间线逐字稿并双向同步待办。|MemoraX Work is the standalone Apple Watch speech-filtered recorder and to-do companion. On the watch it separates human conversation from ambient noise, drops pure noise automatically, syncs complete time-named dialogue clips over iCloud Drive, and syncs to-dos both ways with MemoraX Work on Mac.",
        [
            at("Apple Watch 的 MemoraX Work 里", "In MemoraX Work on Apple Watch", "确认手表与 Mac 登录同一 Apple 账号并开启 iCloud 云盘同步，打开 MemoraX Work 并允许麦克风权限。|check that your Apple Watch and Mac share the same Apple Account with iCloud Drive enabled, then open MemoraX Work and allow microphone access."),
            settings("点 Apple 账号 → iCloud → 云盘，开启「同步此 Mac」，确保 Mac 能读取 MemoraX Work 的共享 iCloud 容器。|select your Apple Account → iCloud → Drive and enable Sync this Mac so macOS syncs the MemoraX Work iCloud container."),
            finder("打开「iCloud 云盘 → MemoraX Work → Recordings」，确认手表完成交流后已自动生成按日期和时间命名的人声片段。|open iCloud Drive → MemoraX Work → Recordings and verify that time-named speech clips appear after a conversation."),
            app("按下方说明检查 Codex 账号，再打开「连接器 → MemoraX Work · Apple Watch 同步」。核对自动发现的 iCloud 目录、人声片段数量与待办双向同步状态。|check Codex sign-in as described below, then open Connectors → MemoraX Work · Apple Watch Sync. Review the detected iCloud folder, clip count, and 2-way to-do sync status."),
            app("核对默认目录无误后点「连接录音」，或在弹窗中选择「连接并听取」；也可点「立即同步待办」立即向手表推送最新非私密待办。|click Connect recordings once the folder looks right, then choose Connect and listen; click Sync to-dos now to push your latest non-private to-dos to the watch."),
            app("点「逐字稿」核对按真实交流时间线还原的对话记录，点「原始录音」可抽查已过滤后的交流音频。|click Transcripts to inspect timeline-accurate dialogue logs, or Originals to audition the kept speech clips."),
        ],
        [
            app("点「设置 → 智能体接入」，确认已登录具备 Astra 6.3 原生音频权限的 Codex 账号。|open Settings → Agent setup and confirm Codex is signed in with Astra 6.3 audio access."),
            at(" macOS 的文件访问弹窗里", "In the macOS file access prompt", "核对 MemoraX Work 申请的 MemoraX Work iCloud 目录并点「允许」。音频发送与记忆读写会分别确认。|review the MemoraX Work iCloud folder requested by MemoraX Work and click Allow. Audio upload and memory access are confirmed separately."),
            app("请确认有权处理这些录音。手表待办双向同步默认排除私密待办，可在「连接器 → MemoraX Work · Apple Watch 同步」或「设置 → 通用」中按需开关。|confirm permission to process these recordings. Watch to-do sync excludes private to-dos by default and can be toggled in Connectors → MemoraX Work · Apple Watch Sync or Settings → General."),
        ],
        "仅读取 MemoraX Work 的 iCloud Drive 共享容器（Recordings 人声交流片段与 Todos 待办快照）。端侧已剔除环境静音与噪音，显著减少音频处理量。关闭「用于 MemoraX Work」会停止继续发送新片段，已保存的本地原件、逐字稿与记忆会保留。|Reads only the MemoraX Work iCloud Drive container (Recordings speech clips and Todos snapshots). On-watch noise filtering trims ambient noise before upload. Turning off Use in MemoraX Work stops new processing while preserving local originals, transcripts and memories.",
        "在连接器卡片查看已听取片段数、端侧噪音过滤节省比例以及待办同步状态；若手表刚录完还在上传，稍后点击「立即同步」即可。|Check processed clips, on-watch noise savings, and to-do sync status on the card; if a clip is still uploading from the watch, click Sync now shortly after.",
    ),
    "just-press-record": page(
        "MemoraX Work 将所选目录中的录音分段交给 Astra 6.3 生成带时间的逐字稿。授权完整记忆访问后，录音服务可以独立核对人名和项目，并根据录音新增或修订记忆。|MemoraX Work sends clips from the selected folder to Astra 6.3 to create timestamped transcripts. With full memory access, the recording service can look up names and projects and add or update memories independently.",
        [
            at("录音设备的 Just Press Record 里", "In Just Press Record on your recording device", "打开设置，把录音的存储位置选为 iCloud Drive。若此前存在设备本地，请在文件列表核对要处理的录音也已存到 iCloud。|open settings and choose iCloud Drive for recordings. If you previously stored recordings locally, check that the files you want are in iCloud too."),
            settings("点 Apple 账号 → iCloud → 云盘，开启「同步此 Mac」。确认 Mac 和录音设备使用同一 Apple 账号。|select your Apple Account → iCloud → Drive and enable Sync this Mac. Check that your recording device and Mac use the same Apple Account."),
            finder("打开「iCloud 云盘 → Just Press Record」。若文件旁有云朵图标，按住 Control 点文件，选「立即下载」。等下载完成，试播一份录音。|open iCloud Drive → Just Press Record. Control-click a file with a cloud icon and choose Download Now. Wait for the download, then play a sample."),
            app("按下方说明检查 Codex 账号，再打开「连接器 → Just Press Record」。核对自动找到的目录和文件数量。|check the Codex account as described below, then open Connectors → Just Press Record. Review the detected folder and file count."),
            app("默认位置正确时点「连接录音」。若只想处理其中几份，先在访达把这些录音单独复制到一个文件夹，再点「修改目录」并选中它。|if the default location is right, click Connect recordings. To process only a few files, first copy them into a separate folder in Finder, then click Change folder and choose it."),
            app("核对「允许 Astra 6.3 听取录音？」中的目录与权限。打开「录音可查询全部记忆并新增、修改」，确认后点「连接并听取」。无需等待首次 Dreaming。关闭记忆读写时，首次整理开始前可选择「连接并等待」。保持 MemoraX Work 打开。|review the folder and permissions in Allow Astra 6.3 to process audio. Enable Let recordings read and update all memories, then choose Connect and listen. This works before First Dreaming. With memory access off, choose Connect and wait if First Dreaming has not begun. Keep MemoraX Work open."),
            app("点「逐字稿」查看带时间的文字。点「原始录音」可以核对声音与文字是否对应。|click Transcripts to read the timestamped text. Click Originals to compare it with the recording."),
        ],
        [
            app("点「设置 → 智能体接入」，查看 Codex 登录状态。若需要登录，在 Codex 打开登录页，用有 Astra 6.3 音频权限的账号完成验证。|open Settings → Agent setup to check Codex sign-in. If needed, open the Codex sign-in page and authenticate with an account that has Astra 6.3 audio access."),
            at(" macOS 的文件访问弹窗里", "In the macOS file access prompt", "核对 MemoraX Work 申请的文件夹后点「允许」。文件读取和音频发送会分别确认。|review the folder requested by MemoraX Work and click Allow. The app asks separately for consent to send recordings."),
            app("请确认有权处理录音。音频、衔接文字和已授权查询的记忆片段会通过 Codex 交给模型，可能消耗额度。完整记忆访问包含私密和冷冻记忆，旧版的术语辅助授权不会自动升级。|confirm you have permission to process the recordings. Codex sends clips, preceding text and authorized memory excerpts to the model. Usage may apply. Full access includes private and frozen memories. Older spelling permissions never expand automatically."),
        ],
        "处理所选目录和下一层日期文件夹的已有和新增录音。新记忆以已保存的逐字稿为依据。关闭记忆开关可撤销完整读写权限。要停止发送新片段，请关闭「用于 MemoraX Work」。已保存在本机的原件、逐字稿和记忆会保留。|Existing and new files in the selected folder and its date subfolders are included. Changes are checked against the saved transcript. Turn off memory access to revoke it. Turn off Use in MemoraX Work to stop sending new clips. Local originals, transcripts and saved memories remain.",
        "核对已听取数量、逐字稿和本次记忆变更计数。无新事实时可以是零。录音不完整时在访达确认已下载且能播放，再点「立即同步」。|Check processed files, transcripts and memory changes. A clip may have no new facts. For incomplete audio, check the file in Finder, then click Sync now.",
    ),
    "tencent-meeting": page(
        "根据这台 Mac 保存的腾讯会议录制文件整理会议时间和时长。请准备一个只保存会议录制的文件夹，方便把它们和其他视频分开。|Use Tencent Meeting recordings saved on this Mac to review meeting times and durations. Choose a folder dedicated to meeting recordings so other videos are kept separate.",
        [
            at("腾讯会议里", "In Tencent Meeting", "点击设置，打开「录制与回顾」中的本地录制设置。记下保存位置，或点打开文件夹。若刚结束录制，先等转码完成。|open Settings and look for local recording under Recording and review. Note the save location or open its folder. For a recent recording, wait for conversion to finish."),
            finder("打开这个文件夹，找到最近的一份 MP4，试播几秒。若使用移动硬盘，先确保硬盘已连接。|find a recent MP4 in that folder and play a few seconds. Connect the external drive first if you use one."),
            app("打开「连接器 → 腾讯会议」，核对目录和文件数。默认查找 `~/Documents/TencentMeeting`。位置正确时点「连接并同步」，核对弹窗后点「同步」。|open Connectors → Tencent Meeting. Check the folder and count. MemoraX Work looks in `~/Documents/TencentMeeting` by default. If correct, click Connect and sync, review the prompt and click Sync."),
            app("位置不同就点「设置连接 → 修改目录」。选腾讯会议的录制文件夹，点「同步此目录」，核对路径后点「确认」。以后会记住这次选择。|for a different location, choose Set up → Change folder. Select the recording folder, click Sync this folder, review the path and click Confirm. MemoraX Work remembers a successful selection."),
            app("下次可点「立即同步」。如需换回默认目录，在「设置连接」点「恢复默认」，再点「同步此目录」。|click Sync now for future updates. To switch back, open Set up, click Use default, then Sync this folder."),
        ],
        DOCS + [
            app("若之前关联过日历或应用使用，先在对应卡片完成同步。更换录制目录时会沿用这些选项。|if you previously linked Calendar or App Usage, sync those cards first. Changing the recording folder preserves those choices."),
        ],
        "MemoraX Work 会检查该目录和子目录中的 MP4 文件。视频时长与实际参会时长可能不同，确认出席情况请核对参会报表。|MemoraX Work checks MP4 files in the selected folder and its subfolders. Recording duration can differ from time attended. Use an attendance report to verify participation.",
        "在 MemoraX Work 里，文件数为零时，请确认文件已转成 MP4，再点目录旁的刷新按钮。|In MemoraX Work, if the count is zero, check that conversion to MP4 has finished and click the refresh icon beside the folder.",
    ),
    "zoom": page(
        "可以直接读取 Mac 上的 Zoom 录制资料，也可以授权查看本人主持的云端会议安排。只用本地文件时，完成第 1 至 3 步即可。只接入云端时，从第 4 步开始。|Review Zoom files on your Mac or connect your account for meetings you host. For local files, use steps 1–3. For the online schedule, start at step 4.",
        [
            at(" Zoom 桌面应用里", "In the Zoom desktop app", "打开设置里的录制选项，查看本地录制的保存位置。等会议文件转换完成，在访达核对需要的聊天、字幕或录制文件。|open recording settings and check the computer recording location. Wait for conversion and check Finder for the meeting chat, captions or recording files."),
            app("打开「连接器 → Zoom」，检查自动找到的 `~/Documents/Zoom` 和文件数。若与实际位置一致，点「连接并同步」并确认。|open Connectors → Zoom. Check the detected `~/Documents/Zoom` folder and file count. If correct, click Connect and sync and confirm."),
            app("录制另存时，点「设置连接 → 录制目录 → 修改目录」。选 Zoom 的专用文件夹，点「同步此目录」，核对后点「确认」。|if files are elsewhere, choose Set up → Recording folder → Change folder. Select the dedicated Zoom folder, click Sync this folder and confirm."),
            at(" Zoom App Marketplace 网页上", "On the Zoom App Marketplace", "按下方权限说明准备公开客户端编号。|prepare the public client ID using the instructions below."),
            app("点「连接器 → Zoom → 设置连接 → 云端」，把公开客户端编号填入 Zoom OAuth Client ID，点「在浏览器授权」。|open Connectors → Zoom → Set up → Cloud. Paste the public client ID into Zoom OAuth Client ID and click Authorize in browser."),
            at(" Zoom 登录网页上", "On the Zoom sign-in page", "登录要使用的账号，核对应用和访问范围后允许授权。浏览器回到本机页面时，返回 MemoraX Work 查看保存结果。|sign in, review the app and access requested and approve. When the browser returns to the local page, check the sign-in result in MemoraX Work."),
            app("选择要同步的最近 1 到 30 天。想读取云端聊天时，再勾选「包含 Team Chat」。|choose a range of 1 to 30 recent days. Select Include Team Chat if you also want chat history."),
            CLOUD,
        ],
        [
            at(" Mac 的文件访问弹窗里", "In the Mac file access dialog", "本地方式只需核对文件夹并允许 MemoraX Work 读取。下面几步供配置云端应用的人使用。|for local files, check the folder and allow MemoraX Work to read it. The remaining steps are for the person configuring the cloud app."),
            at(" Zoom App Marketplace 网页上", "On the Zoom App Marketplace", "从 Develop → Build App 创建 General App，选择用户管理的应用。若账号受到组织限制，请管理员完成配置。|open Develop → Build App, create a General App and choose user-managed access. Ask your administrator to configure it if your account is restricted."),
            at("应用的 OAuth 设置页", "In the app’s OAuth settings", "启用 Use Public Client OAuth 和 PKCE。将回调地址设为 `http://127.0.0.1:56329/zoom/callback`，把同一地址加入允许列表，复制 Public Client ID。|enable Use Public Client OAuth with PKCE. Enter `http://127.0.0.1:56329/zoom/callback` as the redirect URL, add the same URL to the allow list and copy the Public Client ID."),
            at("应用的 Scopes 页", "On the app’s Scopes page", "加入 `user:read:user` 和 `meeting:read:list_meetings`。需要读取聊天时还要申请 `team_chat:read:list_user_sessions` 与 `team_chat:read:list_user_messages`。保存并按组织要求完成审批。|add `user:read:user` and `meeting:read:list_meetings`. For chat, also add `team_chat:read:list_user_sessions` and `team_chat:read:list_user_messages`. Save and complete any required approval."),
        ],
        "本地包括已导出的会议聊天、字幕和录制文件信息。云端范围包括本人主持的会议安排。授权页若列出 Team Chat，卡片开关只控制这次同步的内容。|Local data can include exported meeting chat, captions and recording details. Cloud data includes meetings you host. If Zoom requests Team Chat access, the switch on the card only controls what gets synced.",
        "在 MemoraX Work 里，查看「最近同步 · 本地或云端」，这里显示两种方式中最近一次成功的时间。云端登录失败时，请核对 Public Client ID、回调地址和组织审批状态。|In MemoraX Work, Latest local or cloud sync shows the most recent success from either source. For sign-in errors, check the public client ID, redirect URL and organization approval.",
    ),
    "codex": page(
        "想找回某个项目里讨论过的方案，可以把这台 Mac 保存的 Codex 对话加入检索。同步先记录会话的位置和更新时间，查找或整理时再按授权读取正文。|Find earlier project discussions from Codex history saved on this Mac. Sync records the location and time of each conversation. Search and reviews can then read authorized content.",
        [
            at(" Mac 上的 Codex 里", "In Codex on your Mac", "首次打开时按登录提示选择自己的账号，在浏览器完成验证，再回到 Codex。确认项目列表属于这个账号。|follow the sign-in prompts, verify your account in the browser and return to Codex. Check the project list for the account you intended to use."),
            at(" Codex 里", "In Codex", "打开一个已有项目和一条近期对话。首次使用时，可以先选一个项目文件夹，发一条简短问题并等回复完成。记下项目名和日期。|open a recent project conversation. If you’re new, choose a project folder, ask a short question and wait for the reply. Note the project name and date."),
            app("打开「连接器 → Codex」。当前 Mac 用户保存的对话由 MemoraX Work 自动查找。|open Connectors → Codex. MemoraX Work finds the conversations saved under your Mac account."),
            app("点「连接并同步」，核对读取范围后点「同步」。连接成功后，点「立即同步」可以随时更新。|click Connect and sync, review the scope and click Sync. After connecting, choose Sync now to refresh at any time."),
            app("回到首页，用项目名和日期提问，例如「上周五在这个项目里讨论了哪两种解决办法？」|return to Home and mention the project and date in your question. For example, ask which two options you discussed in the project last Friday."),
        ],
        [
            at(" Codex 里", "In Codex", "确认这台 Mac 能继续打开目标会话。若只在远程机器上用过 Codex，请先核对本机是否有对应历史。|check that the conversation opens on this Mac. If you worked remotely, check whether a local copy of the history exists."),
            app("直接在此卡片同步。读取本机 Codex 索引无需开启辅助功能或完全磁盘访问，也无需重启。|sync directly from this card. The local Codex index does not require Accessibility, Full Disk Access or a restart."),
        ],
        "同步范围以当前用户在本机可读的记录为准，可能包括归档对话和子会话。|Available local history can include archived conversations and subagent sessions for this Mac user.",
        "在 MemoraX Work 里，在「已连接」中核对索引总数和有本机正文索引的主会话数。若缺少新对话，等 Codex 完成回复后再点「立即同步」。整理记忆另按授权范围执行。|In MemoraX Work, check Connected for the total indexed threads and main threads with local history. If recent conversations are missing, click Sync now once Codex has finished replying. Dreaming processes authorized history separately.",
    ),
    "claude": page(
        "按项目和时间查找 Claude 在 Mac 上留下的对话，例如上周调试时讨论的文件。能否读到正文取决于 Claude 在这台 Mac 保存了哪些记录。|Find Claude conversations by project and time, such as the files discussed during last week’s debugging. The available text depends on what Claude saved on this Mac.",
        [
            at(" Mac 的 Claude 应用里", "In the Claude app on your Mac", "按提示登录自己的账号。使用 Claude Code 时打开 Code 页面，选择本地项目。平时在终端使用 Claude Code 的用户，也可以直接打开原来的项目继续。|sign in when prompted. For Claude Code, open Code and select a local project. If you usually use Claude Code in Terminal, open your existing project there instead."),
            at(" Claude Code 里", "In Claude Code", "打开一条最近的对话。首次使用时，完成一次简短问答，确认能在这台 Mac 上重新找到它。|open a recent conversation. For a new setup, complete a short exchange and make sure you can find it again on this Mac."),
            app("打开「连接器 → Claude」。这里查找的是已有历史。自定义 API 的地址和密钥仍在本机 Claude Code 中管理。|open Connectors → Claude. This card finds existing history. Manage any custom API endpoint and key in your local Claude Code setup."),
            SYNC,
            app("核对「最近成功同步」后，回到首页，带上原项目名和日期询问之前讨论过的问题。|check Last successful sync, return to Home and ask about the discussion using the original project name and date."),
        ],
        [
            at(" Mac 上", "On your Mac", "使用保存这些会话的系统账号。若项目在外置磁盘上，先接回磁盘，按系统提示允许访问对应文件夹。|use the Mac account that saved the conversations. Connect any external drive containing the project and grant access to the relevant folder if prompted."),
            app("在 Claude Code 卡片中核对本机记录的同步时间。|check the last sync time on the Claude Code card."),
        ],
        "同步会登记对话位置和更新时间。只在云端保存的对话可能只有标题或摘要，终端里的项目对话以本机保存的记录为准。|Sync records conversation locations and update times. Cloud-only conversations may have just a title or summary. Terminal project history depends on locally saved records.",
        "在 Claude 里，若只找到标题，打开原来的项目核对本地会话是否存在，等记录保存后再回 MemoraX Work 同步。|In Claude, reopen the original project if only a title appears. Check that the session is stored locally and sync again in MemoraX Work after saving.",
    ),
    "antigravity": page(
        "把本机 Antigravity 的工作记录加入检索，方便按项目和日期回顾讨论。若本机只保存了会话摘要，回顾时能读到的也只有摘要。|Find Antigravity work sessions by project and date. If only a summary was saved on this Mac, that summary is what MemoraX Work can use.",
        [
            at(" Mac 的 Antigravity 里", "In Antigravity on your Mac", "首次使用按登录提示选择 Google 账号，确认账号后回到应用，打开常用的工作区。|follow the sign-in prompts to choose and verify your Google account. Return to the app and open the workspace you use."),
            at(" Antigravity 工作区里", "In the Antigravity workspace", "找到一条已完成的对话，记下标题和最后回复时间。新用户可以先完成一次简短问答。|find a finished conversation and note its title and last reply time. If you are new, complete a short exchange first."),
            app("打开「连接器 → Antigravity」。核对「定时同步」右侧的间隔，默认每 20 分钟检查一次本机对话。|open Connectors → Antigravity. Check the interval next to Scheduled sync. MemoraX Work checks local conversations every 20 minutes by default."),
            SYNC,
            app("回到首页，带上工作区名称和日期查找这次讨论。|return to Home and ask about the discussion using the workspace name and date."),
        ],
        [
            at(" Antigravity 里", "In Antigravity", "核对原工作区能否打开目标对话。远程设备上的会话需要先有本机可读取的记录。|check that the original workspace opens the conversation. A session from another device needs a locally readable record."),
            at(" Mac 的访问提示中", "In the macOS prompt", "若资料放在外接磁盘，先接上原磁盘，确认请求的应用和目录后允许访问。|for data stored on an external drive, connect that drive and check the app and folder before granting access."),
        ],
        "同步记录本机对话的位置和更新时间。|Sync records local conversation locations and update times.",
        "在 Antigravity 里，切回原工作区，等会话出现在本机历史中。回 MemoraX Work 点「立即同步」，核对时间。|In Antigravity, switch back to the original workspace and wait for the conversation to appear in local history. Click Sync now in MemoraX Work and check the time.",
    ),
    "codex-remote": page(
        "通过 SSH 增量同步远程服务器上的 Codex 对话纯文本，附件与大文件仅保存远端位置引用，断网后仍可在本机搜索和参与整理。|Incrementally sync plain-text Codex conversations from remote SSH servers while keeping attachments and large files as remote references for offline search and reviews.",
        [
            app("先在「设置 → 远程服务器」导入 SSH 别名或填写主机信息，核对主机指纹并开启「同步远程 Codex」。|open Settings → Remote Servers, import an SSH alias or add a host, verify its fingerprint and enable Sync remote Codex."),
            app("打开「连接器 → 远程 Codex」，选择服务器并确认远端 Codex 数据目录（默认 `~/.codex`，或填写自定义路径如 `/data/dev/codex-profile`）。|open Connectors → Remote Codex, select the server and confirm its Codex data directory (default `~/.codex`, or a custom path such as `/data/dev/codex-profile`)."),
            app("点「探测目录」核对解析出的路径和可读会话数，确认无误后点「立即同步」。启用本地隐私过滤器时，内容会先经过滤再入库。|click Probe folder to verify the resolved directory and readable session count, then click Sync now. When the local privacy filter is enabled, content is filtered before storage."),
            app("回到首页，按项目名、日期或讨论内容检索远程对话。需要查看远端文件时再按需点击获取。|return to Home and search remote discussions by project, date or topic. Fetch referenced remote files only when you explicitly request them."),
        ],
        [
            at("远程服务器上", "On the remote server", "确保当前 SSH 账号具备无交互登录权限和所选 Codex 目录的只读权限，并已安装 Python 3 与 SQLite。|ensure your SSH account supports noninteractive sign-in, can read the selected Codex directory, and has Python 3 and SQLite installed."),
            app("远程历史同步不会上传 Mac 上的登录凭据、密钥或本机记忆。|remote history sync never uploads Mac credentials, keys or local memory."),
        ],
        "只增量拉取用户与助手的可见纯文本对话并保存远端文件地址引用，不自动下载大文件、图片或模型凭据。服务器离线时保留上次同步成功的本机缓存。|Syncs visible user and assistant text incrementally and stores remote file references without downloading large files, images or credentials automatically. Local cache remains readable when the server is offline.",
        "在 MemoraX Work 里，服务器离线或更改目录后会保留上次成功记录并提示复核。确认网络、SSH 别名和远端路径后再点「立即同步」。|In MemoraX Work, previous synced records stay intact if the server goes offline or the path changes. Verify network, SSH alias and remote path, then click Sync now.",
    ),
    "orca": page(
        "把 Orca 的本地会话加入工作记录，用于复盘。|Use Orca’s local session history in reviews.",
        [
            at(" Mac 的 Orca 里", "In Orca on your Mac", "首次使用时，打开一个你有权使用的本地项目，按提示创建工作区。选好智能体，在它的登录页完成授权。|open a local project you have permission to use and follow the prompts to set up a workspace. Choose an agent and complete its sign-in."),
            at(" Orca 的工作区里", "In the Orca workspace", "打开一条已有聊天，或先完成一次简短问答。确认能在会话列表里看到它。|open an existing chat or complete a short exchange. Check that it appears in the conversation list."),
            app("打开「连接器 → Orca」，开启右上角的「连接 Orca」。这项选择只在当前 Mac 生效。|open Connectors → Orca and turn on Connect Orca at the top right. The setting applies to this Mac."),
            SYNC,
            app("同步完成后，核对 Orca 卡片上的最近同步时间。|check the last sync time on the Orca card."),
        ],
        [
            at(" Orca 里", "In Orca", "需要另一台设备时，先用 Orca 自己的配对功能连接可信设备，并确认它在线、目标工作区可用。只用本机时可直接继续。|for remote work, pair the trusted device in Orca and check that it is online and the workspace is available. For local work, use this Mac."),
            app("想暂停这一连接时，回到 Orca 卡片关闭「连接 Orca」。恢复后再核对设备和会话。|to pause access, turn off Connect Orca on the card. Check the device and conversation again when reconnecting."),
        ],
        "本机同步登记会话位置和更新时间。部分记录只有标题。远程工作区的访问范围由设备配对和项目权限决定。|Local sync records session locations and update times. Some entries contain only a title. Device pairing and project permissions determine access to remote workspaces.",
        "在 Orca 里，若设备列表为空，请检查配对和在线状态。回 MemoraX Work 核对「连接 Orca」开关，再刷新会话列表。|In Orca, verify pairing and availability for a missing device. Check Connect Orca in MemoraX Work and refresh the conversation list.",
    ),
}


def render(key, name, locale):
    summary, steps, grants, scope, check = PAGES[key]
    zh = locale == 0

    def text(pair):
        first, second = pair.split("|")
        return first if zh else second

    def numbered(items):
        assert 1 <= len(items) <= 9
        return [f"{i}. {text(item)}" for i, item in enumerate(items, 1)]

    sections = [
        f"# {name}", text(summary),
        "## 用户操作" if zh else "## What to do", *numbered(steps),
        "## 需要的权限" if zh else "## Permissions", *numbered(grants),
        "## 读取范围" if zh else "## Access and limits", text(scope),
        "## 确认结果" if zh else "## Verification",
    ]
    if key not in {"jarvis", "zoom", "just-press-record", "jarvis-pulse", "x", "antigravity"}:
        sections.append(text(STATUS))
    sections.append(text(check))
    if key=="notion":
        sections.append(text("复盘会记录成功同步时看到的页面版本。相同页面和编辑时间只计一次。两次同步之间已被覆盖的版本无法补回。页面移出同步范围后，下一次成功同步会移除其本地版本记录。|Review records the page revisions observed during successful syncs, once per page and edit time. Edits overwritten between syncs are unavailable. When a page leaves the selected scope, the next successful sync removes its local history."))
    if key not in {"jarvis", "x"}:
        sections.append(text(SCHEDULE))
    if key in {"notion", "gmail", "imap"}:
        sections.append(text(SAVED))
    # Use the same trusted, anonymized figures in standalone Markdown and in-app.
    from pathlib import Path
    import re
    swift=(Path(__file__).resolve().parents[1]/"Jarvis/ConnectorWalkthrough.swift").read_text()
    for source,number,file,cn,en in re.findall(r'add\("([^"]+)",(\d+),"([^"]+)","([^"]+)","([^"]+)"\)',swift):
        if key != source:continue
        pos=next(i for i,value in enumerate(sections) if value.startswith(number+". "))
        sections.insert(pos+1,f"![{cn if zh else en}](../../GuideImages/{key}/{file}.png)")
    return "\n\n".join(sections) + "\n"

