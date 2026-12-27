import SwiftUI

struct MobileGuidesView: View {
    @Environment(MobileAppStore.self) private var app
    @State private var query = ""
    @State private var expanded: Set<String> = []
    private struct Guide: Identifiable {
        let icon: String
        let title: String
        let steps: [String]
        var script: String?
        var id: String { icon }
        init(_ icon: String, _ title: String, _ steps: [String], _ script: String? = nil) {
            self.icon = icon
            self.title = title
            self.steps = steps
            self.script = script
        }
    }
    private var guides: [Guide] {
        let t = app.t
        return [
            Guide(
                "qrcode.viewfinder", t("用二维码连接 Mac", "Pair by QR"),
                [
                    t(
                        "在 Mac 的 Jarvis 设置中启用手机连接，生成配对码。手机默认优先连接配对码中的远程中继。",
                        "Enable mobile access on your Mac and generate a pairing code. The phone prefers the relay in the invitation."),
                    t(
                        "手机扫码或粘贴完整配对码。需要查找附近的 Mac 时，展开“局域网备用连接”并允许本地网络访问。",
                        "Scan the QR or paste the pairing link. For nearby Macs, expand Local network fallback and allow local network access."),
                    t(
                        "核对电脑名和身份指纹，再确认连接。配对码单次有效，通常十分钟过期。不要转发或截图分享。",
                        "Verify the Mac name and identity fingerprint before confirming. Codes are single-use and usually expire in ten minutes. Never share one."
                    ),
                ]),
            Guide(
                "cloud", t("Cloudflare Workers · 约 3 分钟", "Cloudflare Workers · 3 min"),
                [
                    t(
                        "准备 Cloudflare 账号和 Node.js，保留完整的 relay 目录。免费套餐的 SQLite Durable Objects 受账号配额限制。",
                        "Keep the entire relay folder. Install Node.js and sign in to Cloudflare. Free SQLite Durable Objects are subject to quotas."
                    ),
                    t(
                        "在 Mac 终端执行下方命令，按提示设置随机令牌。复制部署返回的 HTTPS 地址。",
                        "Run these commands in Terminal on Mac. Set a random token when prompted and copy the deployed HTTPS URL."
                    ),
                    t(
                        "访问 /health，确认 ok 为 true。在 Mac 和手机填写相同地址与令牌。请关闭请求日志。",
                        "Check that /health returns ok. Use the same URL and token on Mac and iPhone. Disable request logging."
                    ),
                ],
                "cd relay/cloudflare\nnpx wrangler login\nnpx wrangler deploy\nnpx wrangler secret put RELAY_ACCESS_TOKEN"
            ),
            Guide(
                "server.rack", t("VPS · Docker 与 Caddy", "VPS · Docker & Caddy"),
                [
                    t(
                        "把域名解析到 VPS，放行 TCP 80 和 443。安装 Docker 和 Compose。",
                        "Point DNS to the VPS, open TCP 80 and 443, and install Docker and Compose."),
                    t(
                        "在 relay/server 复制 .env.example 为 .env，填写 RELAY_DOMAIN 和随机的 RELAY_ACCESS_TOKEN。",
                        "In relay/server copy .env.example to .env. Set RELAY_DOMAIN and a random RELAY_ACCESS_TOKEN."),
                    t(
                        "运行下方命令。等 Caddy 签发证书，再访问 https://你的域名/health。",
                        "Run these commands, wait for Caddy to obtain TLS and open https://your-domain/health."),
                ], "cd relay/server\nchmod 600 .env\ndocker compose up -d\ndocker compose ps"),
            Guide(
                "terminal", t("SSH 一键部署", "Deploy over SSH"),
                [
                    t(
                        "在 Mac 上先核对 SSH 主机指纹和密钥。使用 root 或具有免交互 sudo 权限的账号。",
                        "Verify the SSH host fingerprint and key on Mac. Use root or a user with passwordless sudo."),
                    t(
                        "在 Mac 的部署设置中选择服务器，或替换下方主机和域名后执行脚本。看到 Jarvis Relay ready 后核对 /health。",
                        "Select the server in Mac settings, or replace the host and domain below. Look for Jarvis Relay ready and verify /health."
                    ),
                    t(
                        "没有域名时默认仅监听服务器本机。远程访问仍需要 HTTPS。",
                        "Without a domain the service is loopback-only. Remote access requires HTTPS."),
                ], "cd relay/server\n./deploy-ssh.sh user@host relay.example.com"),
            Guide(
                "waveform", t("高延迟下使用全双工语音", "Duplex voice on slow networks"),
                [
                    t(
                        "清空输入框，点波形并允许麦克风。可在设置选择 Codex 24 kHz 或本地 16 kHz。",
                        "Clear the composer and tap the waveform. Allow the microphone. Choose Codex 24 kHz or Local 16 kHz in Settings."
                    ),
                    t(
                        "RTT 是从手机到电脑并返回的时间。出现高延迟时先等待电脑回复。点手掌会立即停止本机播放。",
                        "RTT is the round trip to your Mac. Wait for its reply on slow networks. Tap the hand to stop playback locally."
                    ),
                    t(
                        "静音会暂停上传。挂断后，已提交的任务可继续在 Mac 完成。",
                        "Mute stops microphone uploads. Submitted tasks can finish on Mac after hangup."),
                ]),
            Guide(
                "arrow.triangle.branch", t("弱网、离线队列与冲突", "Offline queue & conflicts"),
                [
                    t(
                        "短暂掉线会自动重连。点顶部横幅或设置中的发件箱检查队列。",
                        "Short outages reconnect automatically. Open the banner or Settings → Outbox to inspect pending actions."
                    ),
                    t(
                        "不同字段自动合并。同一字段同时修改时，比较两个版本后选择保留手机修改或采用电脑版本。",
                        "Different fields merge automatically. For the same field, compare versions and choose iPhone or Mac."
                    ),
                    t(
                        "离线超过五分钟的高风险操作会暂停。确认内容仍然有效再发送，或丢弃草稿。",
                        "Risky actions older than five minutes wait for review. Send only if still relevant, or discard."
                    ),
                ]),
            Guide(
                "square.stack.3d.up", t("查找和整理记忆", "Find and organize memories"),
                [
                    t("点底部「记忆」，输入关键词，或打开分类查看卡片。",
                      "Open Memory and enter a keyword or browse a category."),
                    t("在「人物」中打开「人物关系」，点姓名查看详情。可切换列表搜索。现在与谁联系更频繁，谁就离中心更近。",
                      "Open People → People map. Tap a name for details or switch to the list to search. Frequent contacts appear closer to you."),
                    t("在分类中点返回可查看总览。再次点底部「记忆」也会清空搜索并返回总览。",
                      "Go back to see the overview. Tap the selected Memory tab again to clear search and return to the overview."),
                    t("点加号添加一条记忆，或打开已有卡片修改。私密记忆只在 Mac 上查看。",
                      "Use + to add a memory, or open a card to edit. Private memories stay on your Mac.")
                ]),
            Guide(
                "bell.badge", t("配置 Apple 推送证书", "Apple push setup"),
                [
                    t(
                        "在 Apple Developer 启用 App ID 的推送能力。为主应用和扩展配置同一个 App Group 并签名。",
                        "Enable Push Notifications on the App ID. Sign the app and extension with the same App Group."),
                    t(
                        "创建 APNs 密钥并安全保存一次性下载的 .p8。仅在中继上设置 APNS_KEY_ID、APNS_TEAM_ID、APNS_BUNDLE_ID 和 APNS_KEY_PATH，Worker 改用 APNS_KEY_PEM 密钥。",
                        "Create an APNs key and store the one-time .p8 safely. Set APNS_KEY_ID, APNS_TEAM_ID, APNS_BUNDLE_ID and APNS_KEY_PATH on the relay. Workers use the APNS_KEY_PEM secret."
                    ),
                    t(
                        "启用 APNS_MODE=apns，检查 /health。开发版选沙盒，正式版选生产。用真机允许通知并测试。缺少证书时使用 queue，仅保存密文。",
                        "Set APNS_MODE=apns, verify /health and match sandbox or production. Enable notifications on a physical phone. Use queue for encrypted delivery without credentials."
                    ),
                ]),
        ]
    }
    var body: some View {
        VStack(spacing: 0) {
            SheetHeader(app.t("操作指南", "Operational guides"))
            HStack {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField(app.t("搜索配对、语音、中继…", "Find pairing, voice, relay…"), text: $query)
            }.field().padding(.horizontal, 18).padding(.vertical, 10)
            ScrollPage {
                let matches = guides.filter { guide in
                    query.clean.isEmpty
                        || ([guide.title] + guide.steps + [guide.script ?? ""]).joined()
                            .localizedCaseInsensitiveContains(query.clean)
                }
                if matches.isEmpty { EmptyHint(app.t("未找到匹配的指南。", "No guides match.")) }
                ForEach(matches) { guide in
                    DisclosureGroup(
                        isExpanded: Binding(
                            get: { expanded.contains(guide.id) },
                            set: { on in
                                if on { expanded.insert(guide.id) } else { expanded.remove(guide.id) }
                            })
                    ) {
                        VStack(alignment: .leading, spacing: 15) {
                            ForEach(guide.steps.indices, id: \.self) { i in
                                HStack(alignment: .top, spacing: 8) {
                                    Text("\(i+1)").font(.caption.bold()).frame(width: 22, height: 22).background(
                                        app.accent.opacity(0.13), in: Circle())
                                    Text(guide.steps[i]).font(.subheadline).lineSpacing(4)
                                }
                            }
                            if let code = guide.script {
                                Text(code).font(.caption.monospaced()).textSelection(.enabled).padding(10).background(
                                    .secondary.opacity(0.1), in: .rect(cornerRadius: 10))
                                Button(app.t("复制命令", "Copy commands")) {
                                    UIPasteboard.general.string = code
                                    app.notify(app.t("已复制", "Copied"))
                                }.hitArea()
                            }
                        }.padding(.top, 9)
                    } label: {
                        HStack(spacing: 10) {
                            BriefingGlyph(symbol: guide.icon, color: .indigo)
                            Text(guide.title).font(.subheadline.bold()).foregroundStyle(.primary)
                        }.frame(minHeight: 44)
                    }.tile(padding: 13)
                }
            }
        }
    }
}
