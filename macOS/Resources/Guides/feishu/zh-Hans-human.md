# 飞书

从「资料 → 飞书导入」选择文档或近 7 天的会议纪要，授权后返回预览，确认导入即可保存本机副本。单份上限 25 MiB。以下聊天设置仅用于同步消息。

## 用户操作

1. 在飞书开放平台网页上，用工作账号登录「开发者后台」，新建或打开「企业自建应用」。按下方「需要的权限」申请并发布版本。

2. 在飞书应用的「安全设置 → 重定向 URL」，添加 `http://127.0.0.1:56330/feishu/callback` 并保存。

3. 在飞书应用的「凭证与基础信息」页，复制以 `cli_` 开头的 App ID 和 App Secret。

4. 在 Jarvis 里，打开「连接器 → 飞书 → 设置连接」，默认在「浏览器授权（推荐）」页填入 App ID 与 App Secret。

5. 在 Jarvis 里，点「在浏览器授权飞书」，在弹出的飞书网页核对权限并同意授权。授权成功后凭据会加密存入本机钥匙串并自动续期。

![填写应用标识并授权登录](../../GuideImages/feishu/authorize.png)

6. 在 Jarvis 里，点「读取范围」。核对账号和组织后，搜索群名或联系人并勾选想整理的对话。遇到同名群，先核对会话标识。

![选择飞书会话](../../GuideImages/feishu/chats.png)

7. 在 Jarvis 里，点「保存并同步」，核对新增和移除的数量，再点「确认」。以后更改范围时，仍要保留的项目也要勾上。移出范围的本地副本可能会被清理。

## 需要的权限

1. 在飞书应用的「权限管理」页，选择用户身份，开通 `im:chat:read`、`im:message:readonly`、`im:message.p2p_msg:get_as_user`、`im:message.group_msg:get_as_user`、`im:chat.members:read`、`contact:user.base:readonly` 和 `offline_access`（用于自动续期）。

2. 在飞书应用的「权限管理」页，若只从「资料」导入，无需聊天权限或选择会话。请开通 `offline_access`、`docx:document:readonly`、`docs:permission.member:auth` 和 `docs:document:export`。文档另需 `search:docs:read`、`wiki:node:retrieve`。会议另需 `vc:meeting.search:read`、`vc:meeting.meetingevent:read`、`vc:note:read`、`vc:record:readonly` 和 `minutes:minutes.artifacts:read`。

3. 在飞书应用的「版本管理与发布」页，创建版本，确认可用范围包含自己的账号，提交发布。若组织要求审批，等管理员批准后再授权。

## 读取范围

只同步你勾选且当前账号可见的聊天。「浏览器授权」会通过 refresh_token 自动续期（若在飞书侧撤销授权，重新授权即可）；临时令牌和已有 CLI 仍保留为备选方式。

## 确认结果

在 Jarvis 里，点「完成」回到列表，再打开这项连接。查看「最近成功同步」的时间是否与刚才的操作相符。

在 Jarvis 里，若授权被拒或报令牌错误，请检查飞书后台是否已添加 `http://127.0.0.1:56330/feishu/callback` 并开通 `offline_access`。若会话缺失，请核对应用发布状态。

在「复盘 → 选择来源」中勾选后，按小时统计已同步的收发消息。活动分布只含数量，不含消息正文。

在 Jarvis 里，默认每 20 分钟同步一次。点卡片上的间隔可调整时间。想自己决定何时更新，可以改选「按需同步」。已有设置会保留。
