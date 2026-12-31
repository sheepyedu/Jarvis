# Google Workspace

每次绑定一项服务，支持浏览器一键 OAuth 登录读取云端硬盘、主日历或 Gmail 摘要。

来自第三方的连接器。请核对发布者和读取范围，避免泄露个人信息。

## 操作步骤

![Google Workspace](../../GuideImages/google-workspace/zh-Hans.svg)

1. Google Cloud · 在 https://console.cloud.google.com/ 新建项目，按需开启 Drive API、Google Calendar API 或 Gmail API。

2. Google Auth Platform · 在「受众」页配置品牌与测试用户（点「发布应用」可避免测试态 7 天过期），再创建「桌面应用」OAuth 客户端并下载 JSON。

3. MemoraX Work · 选择服务（Drive / Gmail / Calendar），在「浏览器一键授权」页选择该 JSON（或填写 Client ID），点「在浏览器授权 Google」。

4. Google · 在弹出的浏览器页面完成只读授权，MemoraX Work 会自动接收并保存支持续期的 refresh_token 到本机钥匙串。

5. MemoraX Work · 勾选确认后点「连接并同步」。也可切到「手动粘贴令牌 / JSON」兼容外部令牌。

## 同步与隐私

默认每 20 分钟在 MemoraX Work 运行时更新。开启「用于 MemoraX Work」后，相关记录可用于检索、整理和复盘，可能发送给所选模型。可在详情页暂停或断开。
