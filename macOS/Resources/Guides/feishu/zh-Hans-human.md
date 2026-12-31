# 飞书

从「记忆 → 资料 → 飞书导入」选择文档或近 7 天的会议纪要，授权后返回预览，确认导入即可保存本机副本。单份上限 25 MiB。点「连接飞书」并选择「飞书 CLI」。若未找到兼容版本，点「安装并连接飞书」即可下载并校验官方 CLI，无需 npm。按浏览器提示配置并登录，核对账号后点「完成配置」。只有同步聊天才需要点「选择同步会话」，勾选后点「保存并同步」。以下步骤适用于浏览器授权。

## 用户操作

1. 在飞书开放平台网页上，用工作账号登录「开发者后台」，新建或打开「企业自建应用」。按下方「需要的权限」申请并发布版本。

2. 在飞书应用的「安全设置 → 重定向 URL」，添加 `http://127.0.0.1:56330/feishu/callback` 并保存。

3. 在飞书应用的「凭证与基础信息」页，复制以 `cli_` 开头的 App ID 和 App Secret。

4. 在 MemoraX Work 里，打开「连接器 → 飞书 → 连接飞书」（已连接时点「设置连接」），选择「浏览器授权」，填入 App ID 与 App Secret。

5. 在 MemoraX Work 里，点「在浏览器授权飞书」，在弹出的飞书网页核对权限并同意授权。授权成功后凭据会加密存入本机钥匙串并自动续期。

![填写应用标识并授权登录](../../GuideImages/feishu/authorize.png)

6. 在 MemoraX Work 里，点「读取范围」。核对账号和组织后，搜索群名或联系人并勾选想整理的对话。遇到同名群，先核对会话标识。

![选择飞书会话](../../GuideImages/feishu/chats.png)

7. 在 MemoraX Work 里，点「保存并同步」，核对新增和移除的数量，再点「确认」。以后更改范围时，仍要保留的项目也要勾上。移出范围的本地副本可能会被清理。

## 需要的权限

1. 在飞书应用的「权限管理」页，选择用户身份，开通 `im:chat:read`、`im:message:readonly`、`im:message.p2p_msg:get_as_user`、`im:message.group_msg:get_as_user`、`im:chat.members:read`、`contact:user.base:readonly` 和 `offline_access`（用于自动续期）。

2. 在飞书应用的「权限管理」页，若只从「资料」导入，无需聊天权限或选择会话。请开通 `offline_access`、`docx:document:readonly`、`docs:permission.member:auth` 和 `docs:document:export`。文档另需 `search:docs:read`、`wiki:node:retrieve`。会议另需 `vc:meeting.search:read`、`vc:meeting.meetingevent:read`、`vc:note:read`、`vc:record:readonly` 和 `minutes:minutes.artifacts:read`。

3. 在飞书应用的「版本管理与发布」页，创建版本，确认可用范围包含自己的账号，提交发布。若组织要求审批，等管理员批准后再授权。

## 读取范围

在「飞书 CLI」中选择配置并核对账号。首次使用时在浏览器配置应用并授权。导入只申请当前步骤需要的权限，不读取聊天。补充授权会更新全局配置，MemoraX Work 会一并请求已有权限。断开连接仅解除本机绑定，保留全局登录和已导入的资料。

## 确认结果

在 MemoraX Work 里，点「完成」回到列表，再打开这项连接。查看「最近成功同步」的时间是否与刚才的操作相符。

若提示权限不足，请确认飞书应用已开通并发布对应权限，然后重新授权。只有使用「浏览器授权」时才需要配置回调地址和 offline_access。授权后回到资料预览，再确认导入。

在 MemoraX Work 里，默认每 20 分钟同步一次。点卡片上的间隔可调整时间。想自己决定何时更新，可以改选「按需同步」。已有设置会保留。
