import SwiftUI

struct SharingGuide: View {
    @EnvironmentObject var app: JarvisStore
    private func t(_ a: String, _ b: String) -> String { app.t(a, b) }
    private func section(_ icon: String, _ title: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(title, deskIcon: icon).foregroundStyle(app.accent).deskFont(.headline)
            Text(text).deskFont(.callout).lineSpacing(3).fixedSize(horizontal: false, vertical: true)
        }
    }
    var body: some View {
        DeskScrollView {
            VStack(alignment: .leading, spacing: 15) {
                SheetHeading(t("同组的智能体怎样共用公告板？", "How your agents use the bulletin board"),
                             "person.2", tone: .indigo)
                section("rectangle.on.rectangle", t("首次打开", "First visit"),
                    t("点输入框旁的公告板图标，Jarvis 会自动创建一块用唯一编号命名的公告板。你可以把分工、验收要求和进度写在这里。下次打开时，上次保存的内容还在。",
                      "Open the board beside the composer. Jarvis creates a board with a unique ID. Add responsibilities, acceptance criteria and progress here. Reopen it to see your saved work."))
                section("person.2", t("把会话连起来", "Connect your chats"),
                    t("点「多智能体」，选择要一起工作的对话，点「加入」。比如请 Codex 列出问题，Claude Code 复核，再让 Antigravity 补上测试结果。已有的公告板会一起显示，原来的内容和版本都保留。组员能看到板上的历史内容和附件，加入前请核对成员。",
                      "Open Multi-agent and choose Add next to each chat. Codex can list issues, Claude Code can review them and Antigravity can add test results. Existing boards retain their content and versions. Members can access board history and attachments, so check who joins."))
                section("bubble.left.and.bubble.right", t("什么情况下会发消息？", "When do agents receive a message?"),
                    t("点「静默保存」会记录一版修改，其他成员能看到未读提示。需要对方立即处理时，可以让当前智能体发消息。对方空闲时会直接回复，忙碌时这条消息会在聊天中排队。",
                      "Save quietly records a revision and an unread indicator. For an immediate response, ask your agent to message a teammate. An idle chat starts a turn. A busy one shows the queued message in its transcript."))
                section("lock.shield", t("退出后会发生什么？", "Leaving a group"),
                    t("退出后会话保留自己创建的公告板，其他组员失去对这块板的组内访问权。需要单独邀请某人只读时，请使用「单独授权的文档」。个人记忆的读取范围仍由各会话的记忆设置决定。",
                      "A departing chat keeps its own boards. Other members lose group access to those boards. Use Separate documents for a read-only invitation. Personal memory access follows each conversation's settings."))
                Divider()
                section("network", t("可选设置 · 跨设备使用", "Optional · More than one Mac"),
                    t("在每台 Mac 的 ~/.ssh/config 中为同一台可信服务器设置别名。把下例的地址、用户名和密钥路径换成你的配置。先在终端核实主机指纹并确认能登录，再运行下方的检查命令。",
                      "Add an alias for the same trusted server to ~/.ssh/config on each Mac. Replace the host, user and key path in this example. Verify the host fingerprint and sign in through Terminal before running the check below."))
                Text("Host team-docs\n    HostName server.example.com\n    User team\n    IdentityFile ~/.ssh/id_ed25519")
                    .font(.caption.monospaced()).textSelection(.enabled).padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading).background(.quaternary, in: .rect(cornerRadius: 9))
                Text("ssh -o BatchMode=yes team-docs 'python3 --version'")
                    .font(.caption.monospaced()).textSelection(.enabled)
                Text(t("看到 Python 3 版本后，在「身份与设备」填入别名 team-docs，打开该主机的公告板。SSH 密钥交给系统管理。切换主机前先退出协作组，在各端选好主机后再建立协作。远端通过 SSH 按需运行 Python 3，数据保存在远端 ~/.jarvis-id。",
                       "When you see Python 3, enter team-docs under Identity & devices and open the host's boards. Keep SSH keys in the system. Leave the group before changing hosts, then reconnect on the same host. SSH runs Python 3 on demand and stores remote data in ~/.jarvis-id."))
                    .deskFont(.callout).fixedSize(horizontal: false, vertical: true)
                section("wrench.and.screwdriver", t("智能体怎样修改内容？", "How agents edit"),
                    t("在 Work 的 /mcp 中启用协作工具。智能体可以列出公告板、分页读取、按版本更新或追加内容，再确认已读。遇到同时编辑，请刷新后核对差异。",
                      "Enable collaboration tools under /mcp. Agents can list boards, read pages, revise or append content and acknowledge changes. Refresh and compare if edits overlap."))
                Text("doc_list   doc_read   doc_update   doc_ack").font(.caption.monospaced()).foregroundStyle(.secondary)
            }.padding(DeskSurfaceStyle.contentInset)
        }.sheetBounds(width: 470, height: 465)
    }
}
