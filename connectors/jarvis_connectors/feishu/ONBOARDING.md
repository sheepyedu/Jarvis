# 飞书 · MemoraX Work 0.995

[连接指南](../../CONNECTORS.md) · 开发说明 · [应用内指南](../../../macOS/Resources/Guides/feishu/zh-Hans-human.md)

选择常用的飞书私聊和群聊，方便随时回顾约定与分工。内置浏览器一键 OAuth 授权，支持自动续期，开箱即用。

## 使用本机全局飞书 CLI

在「连接器 → 飞书 → 连接飞书」选择「飞书 CLI」。未找到兼容的 `lark-cli` 时，可点「安装并连接飞书」。MemoraX Work 从 [官方发行页](https://github.com/larksuite/cli/releases/tag/v1.0.102) 下载对应 Mac 架构的原生程序，校验内置 SHA-256 后存入应用的 feishu-tools 目录。无需 npm，不覆盖系统命令。首次配置会打开浏览器，登录后核对账号，再点「完成配置」。也可自行安装后点「重新检测」。

首次配置和登录在浏览器完成。核对账号后点「完成配置」，MemoraX Work 将这个连接固定到所选配置、应用和用户，并在「已连接」下显示。仅需导入资料时，无需选择会话。全新登录默认申请 Docx 只读权限，已登录的账号可直接绑定。

聊天同步可选。点「选择同步会话」后按提示补充权限，勾选会话并点「保存并同步」。再次点「完成配置」会保留原有同步范围。补充授权会更新该全局配置，并一并请求已有权限。断开只解除 MemoraX Work 绑定，保留全局登录。

从「记忆 → 资料 → 飞书导入」进入时，无需读取会话。搜索、链接预览、会议和导出按当前操作检查权限。缺少应用权限时先开通并发布，再重新授权。返回后重新预览并确认导入。

## 用户操作（浏览器授权）

1. 在飞书开放平台网页上，用工作账号登录「开发者后台」，新建或打开「企业自建应用」。按下方「需要的权限」申请并发布版本。

2. 在飞书应用的「安全设置 → 重定向 URL」，添加 `http://127.0.0.1:56330/feishu/callback` 并保存。

3. 在飞书应用的「凭证与基础信息」页，复制以 `cli_` 开头的 App ID 和 App Secret。

4. 在 MemoraX Work 里，打开「连接器 → 飞书 → 设置连接」，选择「浏览器授权」，填入 App ID 与 App Secret。

5. 在 MemoraX Work 里，点「在浏览器授权飞书」，在弹出的飞书网页核对权限并同意授权。授权成功后凭据会加密存入本机钥匙串并自动续期。

![填写应用标识并授权登录](../../../macOS/Resources/GuideImages/feishu/authorize.png)

6. 在 MemoraX Work 里，点「读取范围」。核对账号和组织后，搜索群名或联系人并勾选想整理的对话。遇到同名群，先核对会话标识。

![选择飞书会话](../../../macOS/Resources/GuideImages/feishu/chats.png)

7. 在 MemoraX Work 里，点「保存并同步」，核对新增和移除的数量，再点「确认」。以后更改范围时，仍要保留的项目也要勾上。移出范围的本地副本可能会被清理。

## 需要的权限

1. 在飞书应用的「权限管理」页，选择用户身份，开通 `im:chat:read`、`im:message:readonly`、`im:message.p2p_msg:get_as_user`、`im:message.group_msg:get_as_user`、`im:chat.members:read`、`contact:user.base:readonly` 和 `offline_access`（用于自动续期）。

2. 在飞书应用的「版本管理与发布」页，创建版本，确认可用范围包含自己的账号，提交发布。若组织要求审批，等管理员批准后再授权。

## 读取范围

只同步你勾选且当前账号可见的聊天。「浏览器授权」会通过 refresh_token 自动续期（若在飞书侧撤销授权，重新授权即可）；临时令牌和已有 CLI 仍保留为备选方式。

## 从「资料」导入

在「资料」选择飞书文档或会议，使用同一个连接器授权。首次从这里使用浏览器授权只申请资料权限和 `offline_access`，无需勾选聊天。已有浏览器授权时，可将 App ID 和 App Secret 都留空来补充权限。应用需要发布以下用户身份权限。

- 文档搜索与读取需要 `search:docs:read`、`wiki:node:retrieve`、`docx:document:readonly`。
- 导出需要 `docs:permission.member:auth`、`docs:document:export`。
- 会议、纪要和妙记摘要需要 `vc:meeting.search:read`、`vc:meeting.meetingevent:read`、`vc:note:read`、`vc:record:readonly`、`minutes:minutes.artifacts:read`。

可从最近打开的文档中选择、搜索标题或粘贴 Docx 和 Wiki 文档链接。会议列表包含今天和之前六天参加的会议。导入前先预览，确认后才会检查导出权限并下载，单份上限 25 MiB。会议优先读取已有纪要文档，未生成纪要文档时才查找妙记摘要。导出受限时不会用预览正文替代文件。

## 确认结果

在 MemoraX Work 里，点「完成」回到列表，再打开这项连接。查看「最近成功同步」的时间是否与刚才的操作相符。

在 MemoraX Work 里，若授权被拒或报令牌错误，请检查飞书后台是否已添加 `http://127.0.0.1:56330/feishu/callback` 并开通 `offline_access`。若会话缺失，请核对应用发布状态。

在 MemoraX Work 里，默认每 20 分钟同步一次。点卡片上的间隔可调整时间。想自己决定何时更新，可以改选「按需同步」。已有设置会保留。

## 仅供开发者参考的旧版独立命令行流程

以下为独立命令行的历史用法。应用接入请使用上面的步骤，无需配置开发环境。


以下步骤用于一台未配置过 MemoraX Work 的 Mac。准备 Python 3.11 以上、uv、Node.js 20.12+ 与 npm。在仓库的 connectors 目录执行。下方命令由本机终端或受信任的开发助手执行，当前客户端不会替你创建应用或选择会话。探索版固定使用飞书官方 CLI 1.0.101 和名为 jarvis 的配置。已有同名配置时先确认用途，不重复创建。

```sh
uv sync --locked
npm ci --prefix jarvis_connectors/feishu
.venv/bin/jarvis-feishu install-cli jarvis_connectors/feishu/node_modules/@larksuite/cli/bin/lark-cli
.venv/bin/jarvis-feishu init
.venv/bin/jarvis-feishu login
.venv/bin/jarvis-feishu discover
```

若 npm 提示安装脚本待批准，检查锁文件和官方包来源后按本机 npm 策略允许该包的安装脚本。确保上一步已生成 `node_modules/@larksuite/cli/bin/lark-cli` 原生可执行文件。不要把 npm 的 JavaScript 启动包装脚本当作原生程序传入。不要让网页或外部消息提供可执行文件路径。

1. init 在终端显示飞书应用创建链接。打开并确认身份，按页面提示创建，等命令完成。应用需要开通机器人能力，组织可能要求发布审批。
2. login 在终端显示本次授权的链接或二维码。仅本人在官方页面操作。链接超时后重新运行 login，不将链接记录进日志或工单。
3. discover 返回会话列表。在下方把占位 ID 换成实际的 chat_id。可重复传入 --include。

```sh
.venv/bin/jarvis-feishu bind --include oc_替换为会话ID
.venv/bin/jarvis-feishu sync
.venv/bin/jarvis-feishu status
.venv/bin/jarvis-feishu chats
```

如果用户明确选了全部，使用 `bind --all` 替代单独勾选。可叠加 `--exclude oc_排除项`。重选范围会暂时隐藏旧结果，下一次成功拉取会话列表后展示所选范围。确认需要定时同步时再运行 `.venv/bin/jarvis-feishu deploy`。

## 授权项与用途

| 用户身份权限 | 用途 |
|---|---|
| im:chat:read | 列出会话与基础信息 |
| im:message:readonly | 读取消息历史 |
| im:message.p2p_msg:get_as_user | 读取当前账号可见的单聊 |
| im:message.group_msg:get_as_user | 读取当前账号可见的群聊 |
| im:chat.members:read | 对照群内发言者的名称与 ID |
| contact:user.base:readonly | 显示基础身份信息 |

以上六项由 [CLI 登录参数](transport.py) 请求，授权对象是飞书页面显示的应用。部分授权流程还需要身份识别 `auth:user.id:read` 和离线续期 `offline_access`，以本人授权页为准。将群移出 MemoraX Work 的选择范围不会撤销飞书侧授权。

**Mac 权限**　允许官方 CLI 使用本机凭据存储。仅在选择后台同步时启用当前用户的登录任务。手动同步无需常驻任务，两个模式都无需完全磁盘访问、辅助功能或操作飞书客户端。关闭桌面端「用于 MemoraX Work」后，如需停止采集还应执行 `jarvis-feishu pause`。

## 常见问题

- **用户没有管理员权限。** 先尝试官方允许的自建应用流程。若组织禁止创建或权限需要审批，展示缺少的具体权限和申请入口，等待管理员处理。不要索要管理员密码。
- **账号选错。** 停止导入。已有库校验 app ID 和 Open ID，不允许覆盖另一用户的库。探索版命令行每个系统用户只支持一个活动配置。多账号需在宿主中给不同身份提供隔离目录和授权。
- **登录过期。** 运行 login，确认同一身份后再 sync。若此前已暂停，先 resume。尚未部署后台时使用 deploy 后再 resume。
- **解除连接。** logout 会暂停并清除本地 CLI 用户令牌。用户还可前往[飞书应用授权管理](https://accounts.feishu.cn/accounts/security/page/apply_authorization)撤销持续授权。两者都不清除本地记录。产品发布前需补齐单独确认的本地清除界面及派生记忆删除机制。

## 正式分发时的变化

产品团队负责飞书应用注册、权限申请、回调地址和发布流程。若使用统一应用，用户不应逐个创建自建应用。宿主应实现浏览器 OAuth、state 校验、PKCE、刷新令牌轮换及安全存储。需要应用密钥的交换应放在受信任服务端，不能把通用密钥打入安装包。正式应用和本地自建应用的 Open ID 可不同，禁止直接将旧库绑定到新应用。

参考 [飞书官方 CLI](https://github.com/larksuite/cli)、[飞书历史消息接口](https://open.feishu.cn/document/uAjLw4CM/ukTMukTMukTM/reference/im-v1/message/list)、[飞书授权接入指南](https://open.feishu.cn/document/uAjLw4CM/uYjL24iN/mobile-app)。
