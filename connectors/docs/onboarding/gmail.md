# Gmail · MemoraX Work 0.995

[总览](../../CONNECTORS.md) · [实现](../../jarvis_connectors/gmail.py) · [身份授权](../../jarvis_connectors/auth.py) · [应用内指南](../../../macOS/Resources/Guides/gmail/zh-Hans-human.md)

提供两种接入方式：个人 Gmail 推荐使用 16 位「应用专用密码」，1 分钟就能完成连接；也可以导入 Google 桌面客户端 JSON 使用 OAuth 登录，读取更完整的邮件范围。

## 用户操作

1. 在 Google 账号安全页上，使用应用专用密码时，开启两步验证后打开 `https://myaccount.google.com/apppasswords`，为 MemoraX Work 生成 16 位专用密码。若改用 Google OAuth，直接跳到第 4 步。

2. 在 Google 账号里，个人 Gmail 已默认开启 IMAP，直接进入下一步即可。如果安全页里没有应用专用密码入口（或使用企业/学校账号），请跳到第 4 步使用 Google OAuth。

3. 在 MemoraX Work 里，打开「连接器 → Gmail → 设置连接」，在默认的「应用专用密码」页填入 Gmail 邮箱与 16 位密码（分组空格会自动忽略），点「验证并保存」。

![连接 Gmail 账号](../../../macOS/Resources/GuideImages/gmail/oauth.png)

4. 在 MemoraX Work 里，使用 OAuth 时，切到「Google OAuth 配置」，点「选择文件」导入桌面客户端 JSON，再点「使用 Google 登录」。还没有 JSON 时，可在 Google Cloud 控制台启用 Gmail API、在「受众」页配置测试用户（点「发布应用」可避免测试态 7 天过期），再创建「桌面应用」OAuth 客户端并下载 JSON。

5. 在 MemoraX Work 里，点「同步」，核对范围后点「确认」。完成后点「检查后台授权」，检查下次同步时 MemoraX Work 能否从这台 Mac 的钥匙串取到授权。

## 需要的权限

1. 在 Google 账号里，应用专用密码基于两步验证生成，可随时在安全页单独撤销；MemoraX Work 通过只读 TLS IMAP（993 端口）读取邮件，保持原邮件状态不变。

2. 在 Google 授权网页上，使用 OAuth 时，核对账号与 `gmail.readonly` 只读范围。处于测试态的 OAuth 应用有效期为 7 天，在 Google Cloud「受众」页发布应用即可长期有效。

## 读取范围

应用专用密码模式只读收件箱最近邮件；OAuth 模式覆盖收件箱、已发送和归档邮件，并自动跳过草稿、垃圾邮件与回收站。

## 确认结果

在 MemoraX Work 里，点「完成」回到列表，再打开这项连接。查看「最近成功同步」的时间是否与刚才的操作相符。

如遇登录失败，请确认填入的是新生成的 16 位应用专用密码（而非 Google 登录密码）；使用 OAuth 时请确认邮箱已加入测试用户或应用已发布。

在 MemoraX Work 里，默认每 20 分钟同步一次。点卡片上的间隔可调整时间。想自己决定何时更新，可以改选「按需同步」。已有设置会保留。

在 MemoraX Work 里，关闭「用于 MemoraX Work」可以暂停更新。点「设置连接 → 移除本机凭据」可删除这台 Mac 保存的登录信息，已有副本会保留。要结束服务商的授权，请在账号安全页面撤销对应的连接或专用密码。

## 仅供开发者参考的旧版独立命令行流程

以下为独立命令行的历史用法。应用接入请使用上面的步骤，无需配置开发环境。


1. 在 [Google Cloud 控制台](https://console.cloud.google.com/) 建专用项目，启用 Gmail API。配置 Google Auth Platform 品牌、支持邮箱、联系邮箱和受众。个人开发用 External + Testing 并添加指定测试账号。创建“桌面应用”客户端，下载 installed 配置放在受限目录。当前默认路径是 `~/Library/Application Support/Jarvis/connectors/google.json`。不能分发任何人的刷新令牌。
2. 发行方在桌面端提供自己的客户端配置。采用[系统浏览器、随机回环端口](https://developers.google.com/identity/protocols/oauth2/native-app)和 PKCE，仅请求 gmail.readonly。核对返回 scope、刷新令牌和账号。取消时关闭本机监听，提示“尚未连接”，不展示完整回调地址。原型的监听最多等 480 秒。
3. 授权页写清“可读取整个邮箱，本次仅导入最近 N 封”。排除草稿、垃圾邮件与回收站。Gmail raw 包含附件字节，解析后仅保存名称。使用 [messages.list](https://developers.google.com/workspace/gmail/api/reference/rest/v1/users.messages/list) 翻页和 [messages.get](https://developers.google.com/workspace/gmail/api/reference/rest/v1/users.messages/get) 取信。向用户提供[撤销 Google 授权](https://myaccount.google.com/connections)入口。
4. 如果你的 Google 项目处于外部测试状态，此权限的[刷新令牌通常只有效 7 天](https://developers.google.com/identity/protocols/oauth2#expiration)。失效后用相同的 profile 再次运行 login，完成同一账号的授权。正式发布前需处理 [Gmail 受限权限审核](https://developers.google.com/workspace/gmail/api/auth/scopes)、隐私披露、数据删除和[Workspace 用户数据政策](https://developers.google.com/workspace/workspace-api-user-data-developer-policy)。如果经服务器传输或保存受限数据，还需评估并完成适用的安全评估。当前程序不发送邮件给模型。

宿主接口与错误处理
