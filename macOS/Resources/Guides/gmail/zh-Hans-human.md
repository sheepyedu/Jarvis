# Gmail

提供两种接入方式：个人 Gmail 推荐使用 16 位「应用专用密码」，1 分钟就能完成连接；也可以导入 Google 桌面客户端 JSON 使用 OAuth 登录，读取更完整的邮件范围。

## 用户操作

1. 在 Google 账号安全页上，使用应用专用密码时，开启两步验证后打开 `https://myaccount.google.com/apppasswords`，为 MemoraX Work 生成 16 位专用密码。若改用 Google OAuth，直接跳到第 4 步。

2. 在 Google 账号里，个人 Gmail 已默认开启 IMAP，直接进入下一步即可。如果安全页里没有应用专用密码入口（或使用企业/学校账号），请跳到第 4 步使用 Google OAuth。

3. 在 MemoraX Work 里，打开「连接器 → Gmail → 设置连接」，在默认的「应用专用密码」页填入 Gmail 邮箱与 16 位密码（分组空格会自动忽略），点「验证并保存」。

![连接 Gmail 账号](../../GuideImages/gmail/oauth.png)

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
