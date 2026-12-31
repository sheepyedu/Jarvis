# Microsoft Teams

读取指定聊天或团队频道内的文字和频道回复，支持浏览器一键 OAuth 授权。

来自第三方的连接器。请核对发布者和读取范围，避免泄露个人信息。

## 操作步骤

![Microsoft Teams](../../GuideImages/ms-teams/zh-Hans.svg)

1. Microsoft Entra · 在 https://entra.microsoft.com/ 注册桌面应用，启用公共客户端，重定向 URI 添加 http://localhost。

2. Microsoft Graph · 添加委托权限 Chat.Read（聊天）或 ChannelMessage.Read.All（频道）及 offline_access。组织要求时由管理员同意。

3. Teams · 复制频道或聊天链接，粘贴到 MemoraX Work 范围框（支持含 groupId 的频道链接、聊天链接或「团队ID/频道ID」）。

4. MemoraX Work · 在「浏览器一键授权」页填入 Client ID，点「在浏览器授权 Microsoft」，MemoraX Work 会自动保存可续期授权到本机钥匙串。

5. MemoraX Work · 勾选确认后点「连接并同步」。403 请核对管理员同意，404 请核对频道 ID。也支持切换手动粘贴令牌/JSON。

## 同步与隐私

默认每 20 分钟在 MemoraX Work 运行时更新。开启「用于 MemoraX Work」后，相关记录可用于检索、整理和复盘，可能发送给所选模型。可在详情页暂停或断开。
