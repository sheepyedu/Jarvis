# 其他邮箱 · IMAP

[连接器总览](../../CONNECTORS.md) · [收件实现](../../jarvis_connectors/mail.py) · 旧版独立邮箱迁移

## 用户操作与权限

1. 在服务商或单位的邮箱设置中确认已启用 IMAP。若有「客户端收取范围」，检查允许访问的邮件日期。用服务商的官方说明核对收件主机、端口和登录名。只填主机域名，如 `imap.example.org`，不要填网页地址、端口或发件服务器。
2. 在安全设置中为 MemoraX Work 生成客户端专用密码、应用密码或授权码。用户名通常为完整邮箱地址，部分服务商使用独立 IMAP 登录名。若服务商明确说明空格仅用于分组，输入前去除这些显示用分隔符。MemoraX Work 会原样提交密码。无需提供统一登录密码、短信验证码、Cookie 或 SMTP 配置。
3. 在 Mac 上打开「连接器 → 其他邮箱 → 连接邮箱」，输入以上三项并核对服务器。点击确认后，客户端通过 TLS 993 登录，仅读取 INBOX，首次最多同步 3 封。成功后将凭据保存到当前用户的系统钥匙串。检查服务商地址后再确认，凭据会发送至所填的主机。
4. 打开该来源核对最近成功时间。下次点「立即同步」会更新已选窗口。若无记录，检查服务商是否允许客户端查看此时段、收件箱是否为空及邮件是否在其他文件夹。首次绑定和手动同步均不自动开启后台采集。

**权限范围。** 需网络访问、服务商 IMAP 登录授权和本机钥匙串访问。无需完全磁盘访问权限、Apple 邮件自动化或 SMTP。服务商颁发的密码可能另有其他权限。MemoraX Work 使用只读收件命令，不发信、不改已读标志，应用内的筛选不会收窄服务商发放的凭据权限。

**兼容范围。** 当前支持隐式 TLS 上的 IMAP LOGIN。只允许 OAuth、需要专有客户端识别、交互验证或仅支持 STARTTLS 的服务商不能通过此流程接入。可改用受支持的官方授权入口，例如 [Gmail](gmail.md)，或导入 [EML](eml.md)。请勿关闭证书校验或降低账号安全设置。账号、密码和文件夹参数需使用可打印 ASCII 字符，暂不自动转换非 ASCII 文件夹名。

## 命令行配置与验收

在项目的 `connectors` 目录使用已准备好的开发环境。桌面入口使用 `default` 配置和 INBOX。命令行可指定其他隐式 TLS 端口、文件夹及独立配置名。以下使用 `work`，**不会出现在桌面默认卡片**。将主机和登录名替换为服务商给出的实际值。连接时按隐藏输入提示提供专用密码，切勿写进命令、文档或聊天。

```sh
.venv/bin/jarvis-connect login imap --profile work --host imap.example.org --port 993 --user user@example.org --folder INBOX
.venv/bin/jarvis-connect probe imap --profile work
.venv/bin/jarvis-connect sync imap --profile work --limit 3
.venv/bin/jarvis-connect status
```

- `login` 只读验证并至多试读一封，成功后保存凭据。只有 Notion 支持登录参数 `--form`。连接不同邮箱或文件夹要另选 profile，避免覆盖凭据或混合缓存。
- `probe` 返回 `accessible` 和 `sample_count` 等信息，空收件箱可返回成功且数量为 0。
- 命令行首次 `sync` 省略数量时默认 20 封，此后省略时沿用上次成功窗口。成功会用最新窗口替换旧快照，缩小窗口会清除窗口外的本机缓存。失败保留旧快照，核对 `last_ok` 和 `last_error`。不要把缓存存在当作当前授权有效。
- 连接器按 UID 顺序取最新 N 封。用 `EXAMINE` 选择文件夹，用 `BODY.PEEK[]` 读取邮件，依据 UIDVALIDITY 与 UID 复用数据。服务端证书/主机名校验保持开启。解析会接触整封邮件和附件字节，本机共享快照保留正文、头字段和附件名，不单独归档附件。快照未额外加密。详见[协议说明](https://www.rfc-editor.org/rfc/rfc9051.html)和宿主接口。

## 停用或排错

- 登录失败先核对是否允许 IMAP、服务商指定的登录名和客户端密码、组织限制及服务商是否要求 OAuth。证书错误先核对域名、时间、端口及网络。遇到 `account_changed` 请改用独立 profile。
- 「用于 MemoraX Work」仅控制桌面端访问。执行 `.venv/bin/jarvis-connect disconnect imap --profile work` 只移除该配置的本机凭据。要撤销访问，请在服务商处删除对应的专用密码。
- 只有在确认不需要本地快照时才运行 `.venv/bin/jarvis-connect purge imap --profile work --confirm`。此操作不删服务器邮件，不清除已经另行生成的记忆。按实际情况将 `work` 改为相应配置名。
