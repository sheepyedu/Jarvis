<p align="center"><a href="README.md">English</a>　 · 　<strong>简体中文</strong></p>

# 奇异点 · Oddot

在 Mac 上整理信息、维护长期记忆和跟进待办，通过 Work 把任务交给协作智能体。iPhone 可通过本机网络或自托管中继连接 Mac，Apple Watch 通过 iCloud 同步录音和待办。

![奇异点 · Oddot · macOS](docs/assets/zh-cover.png)

<p align="center">
  <a href="docs/UPGRADE.zh-CN.md"><strong>升级与签名</strong></a>　·
  <a href="#103-新功能">1.03 新功能</a>　·
  <a href="#核心亮点">核心亮点</a>　·
  <a href="#全渠道连接器">连接器</a>　·
  <a href="#ai-原生音视频理解">原生音视频</a>　·
  <a href="#dreaming">Dreaming</a>　·
  <a href="#待办与-work">待办与 Work</a>　·
  <a href="#每日复盘与周报">复盘</a>　·
  <a href="#安装奇异点">安装指南</a>　·
  <a href="#从源码构建">源码构建</a>
</p>

> [!IMPORTANT]
> **主机需要 Apple 芯片 Mac 和 macOS 26 或更高版本。** 本项目由 **Codex CLI** 驱动智能体，建议具备 **Codex 订阅**，以获得完整的首页对话、后台 Dreaming 与自动化体验。

## 核心亮点

| 能力 | 为什么不一样 |
| :--- | :--- |
| **先于提问的主动式助手** | 不用手动建提醒。奇异点从往来邮件与聊天里自动识别截止时间，关键事项临期主动弹窗。 |
| **全渠道连接器** | 飞书、Gmail、Notion、GitHub、日历、WhatsApp、信息、会议、浏览器与 Codex / Claude 会话一站打通。 |
| **AI 原生音视频理解** | 基于 **Astra 6.3** 直接听原声里的语气、停顿与灵光一闪，不止于死板文字转写，自动归档到对应项目。 |
| **后台 Dreaming 与活记忆** | 每 2 小时在后台整理人物、项目与口头承诺，沉淀为随时可浏览、可编辑的长期记忆与人物星图。 |
| **待办与 Work 草稿** | 按优先级查看待办，点纸飞机预览要交给 Work 的文字，自行选择是否附上关联信息和来源。 |
| **每日与每周工作复盘** | 24 小时跨来源活跃热力图 + 自动日报 / 周报回顾这一周走了多远，记忆与复盘全部留在你的 Mac 本地。 |

## 1.03 新功能

一台 Mac，两个随身入口。手机可通过远程中继使用聊天、待办、Work 和记忆。手表通过 iCloud 交换待办和录音。配对信息留在自己的设备上。

| 端 | 构建目录 | 使用说明 |
| --- | --- | --- |
| Mac | [macOS/](macOS/) | [安装、配对与权限](macOS/RELEASE-1.03.md) |
| iPhone | [ios/](ios/) | [启动、缓存和实时同步](ios/RELEASE-1.03.md) |
| Apple Watch | [watchOS/](watchOS/) | [小组件、待办与录音](watchOS/RELEASE-1.03.md) |
| Relay | [relay/](relay/) | [部署和推送](relay/RELEASE-1.03.md) |

模拟器产物仅适用于模拟器。真机安装需要配置 Apple 团队及授权。默认中继队列不发送锁屏推送。

## 1.02 新功能

| 想做什么 | 从这里开始 |
| :--- | :--- |
| **在服务器上工作** | 到「设置 → 远程服务器」添加 SSH 主机。在 Work 的聊天或终端选择主机和项目目录。远端会话不使用本机记忆，可以通过协作组和公告板交换任务进展。 |
| **查找服务器上的讨论** | 单独连接[远程 Codex](macOS/Resources/Guides/codex-remote/zh-Hans-human.md)，指定远端的 `~/.codex` 或自定义目录。增量同步对话文本，附件只保留远端引用。 |
| **接入企业微信** | 在手机上[扫码授权企业微信机器人](macOS/Resources/SourceGuides/wecom/zh-Hans-human.md)。初始只选待办，也可按权限同步日历、会议安排、文档索引和机器人会话信息。员工聊天正文不在读取范围内。 |
| **用语音继续聊天** | 到「设置 → 语音」选择 Codex 实时语音或本地语音，再从首页开始对话。你可以在播报时打断并追问。本地方案在 Mac 上识别和合成语音，回答仍由所选模型生成。 |
| **管理隐私与测试 Hook** | 打开「连接器 → Hook」。在「隐私过滤」中配对可信的本机程序，对所选来源先过滤再保存。「Hook 测试」可分项观察事件或运行模型输入样例，默认关闭，退出应用后自动重置。 |

## 未开口，已理清

你不需要先复制粘贴半天背景。问一句「移动端改版明天评审，谁还有东西没交」，奇异点跨飞书、Gmail、Notion、GitHub 与日历直接汇总阻塞项与截止时间，同时主动提醒你今天五点截止的供应商合同。

[![开幕前核对展板和导览安排](docs/assets/zh-chat.png)](docs/assets/zh-chat.png)

| 场景 | 可以这样问 |
| :--- | :--- |
| **跨来源追进度** | 「移动端改版明天评审，谁还有东西没交？还没确认的单独标出来。」 |
| **记忆核对** | 「这两条关于采购预算的记录有冲突吗？先告诉我哪里不同再合并。」 |
| **周期简报** | 「每个工作日上午九点，把今天等别人回复的事按优先级发给我。」 |
| **直接派活** | 「把本周订单明细做成 HTML 看板，再开一个智能体独立核对总单量。」 |

## 全渠道连接器

散落在各处的日常，连进来就够了。所有连接器按来源精细控制同步范围，支持多账号独立配置。

[![深色模式下可使用的连接器](docs/assets/zh-connectors.png)](docs/assets/zh-connectors.png)

| 类别 | 支持来源举例 |
| :--- | :--- |
| 邮件与日程 | Gmail、IMAP 邮箱、EML 文件、日历、提醒事项 |
| 笔记与协作 | Apple 备忘录、Notion、飞书、企业微信、GitHub |
| 消息与会议 | 信息、WhatsApp、Just Press Record、Zoom、腾讯会议 |
| 本地活动 | 浏览器历史、应用使用记录、X 导出文件 |
| 智能体会话 | Codex、远程 Codex、Claude、Antigravity、Orca |
| 天气 | 通过快捷指令接入 Apple 天气，或配置预报源 |

[查看全部中英文接入指南 →](connectors/CONNECTORS.md)　·　[阅读清单模板示例](macOS/Examples/reading-log.json)

## AI 原生音视频理解

很多好主意，从来不写在文档里。奇异点接入 **Astra 6.3** 原生音视频理解，直接听原声——连午休闲聊里那半拍犹豫和灵光一闪都不会漏掉，并顺着历史记忆自动归档进对应项目。

[![深色模式下的语音对话](docs/assets/zh-audio.png)](docs/assets/zh-audio.png)

- **听原声，不止读逐字稿**：捕捉语气、停顿、情绪与潜台词，准确分辨随口吐槽和真正要落地的点子。
- **跨场景自动归档**：听完一段录音或会议音视频，自动匹配已有项目卡片（例如「预报有雨时多备热汤」自动落入「门店备货」）。
- **多来源音视频覆盖**：支持 Just Press Record 录音、Zoom 与腾讯会议音视频资料。

## Dreaming

你忙着推进工作，奇异点在后台悄悄「做梦」——把零散消息、邮件、录音与代码提交消化成有脉络的长期记忆。

![奇异点工作流：多源连接器 → 本机统一索引 → 后台 Dreaming → 记忆、待办与 Work 多智能体交付](docs/assets/zh-architecture.png)

| 阶段 | 发生了什么 |
| :--- | :--- |
| **首次整理** | 按时间线索引已授权范围内的记录，自动标出近期活动，沿着人物、项目与事件建立关联。 |
| **初稿与复核** | 分批生成记忆卡片，随后自动核对依据、去重合并、补正冲突细节。 |
| **日常整理** | 默认每两小时检查新增和修订的记录，可在「整理」中调整间隔。长时间离线后优先整理最近 48 小时。 |
| **日报与周报** | 自动汇总今天推进了什么、完成了什么、还有哪些需要跟进，随时回看历史周报。 |

侧边栏的 **Dreaming** 入口一直保留。首次使用或曾经跳过时，先核对并确认来源。之后点右侧的 ▶ 可以立即整理，收起侧边栏后也可以从标题栏的月亮图标进入。整理期间可继续浏览、搜索和使用 Work，记忆和待办暂时只读。需要编辑时可先暂停。

已授权来源成功导入新记录后会自动检查。微信快照、微信导出、EML 和 X 存档还会补查早于首次整理的记录。只有新增或修订的记录会进入补录。微信快照需先在连接器中核对会话范围，并打开「加入整理与首页检索」。[微信导入与补录说明](connectors/docs/WECHAT_LOCAL.md)

### 人物与项目

在 **记忆 → 人物** 中，可以从关系图找人，也可以按项目查看成员。人物直接关联某个项目，或通过同一条任务与项目关联时，都会计入该项目。私密记忆默认隐藏。若关联来自私密人物、任务或项目，勾选 **包含私密记忆** 即可在本机临时查看，离开项目视图后自动关闭。已冻结的记忆始终不参与统计。

选两个或三个项目，点维恩图的交叠区域就能查看共同成员。每个人在图中只出现一次。例如同时选择 A、B、C 时，AB 区域只显示参与 A 和 B、未参与 C 的人。选择更多项目时，可以按实际出现的组合展开名单。点成员可在右侧查看人物资料。

<table>
<tr>
<td width="50%"><a href="docs/assets/zh-people.png"><img src="docs/assets/zh-people.png" alt="人物关系图"></a></td>
<td width="50%"><a href="docs/assets/zh-projects.png"><img src="docs/assets/zh-projects.png" alt="项目及成员"></a></td>
</tr>
<tr><td><strong>人物关系</strong> · 从某个人找回全部线索</td><td><strong>项目脉络</strong> · 谁负责、卡在哪一目了然</td></tr>
</table>

## 待办与 Work

点待办行，在右侧核对任务和来源。点高亮的时间、人物或项目，可以直接查看对应信息。仅凭名称匹配到的卡片只供本机查看，不会附到草稿。文中提到的时间也不会改动截止日期。

**点纸飞机预览 Work 草稿**。默认只带待办本身，可以勾选关联信息或来源，预览会随选择更新。确认后，奇异点在本机的全新 Work 对话中填入预览文字，保留原有草稿和附件。新对话默认关闭奇异点记忆读取，在 Work 中点发送才会提交。要把待办附到奇异点聊天中，请使用该行的更多操作。

<table>
<tr>
<td width="50%"><a href="docs/assets/zh-tasks.png"><img src="docs/assets/zh-tasks.png" alt="待办清单"></a></td>
<td width="50%"><a href="docs/assets/zh-handoff.png"><img src="docs/assets/zh-handoff.png" alt="将任务带入对话"></a></td>
</tr>
<tr><td><strong>待办清单</strong> · 按优先级查看任务</td><td><strong>奇异点聊天</strong> · 也可将待办附到聊天草稿</td></tr>
</table>

### Work 分屏协作

一个会话复核展览入口的版式，另一个会话清点展板和标牌。也可以让不同智能体分别实现和复核同一个任务。

[![两个 Work 会话分屏核对展板与标牌](docs/assets/zh-work.png)](docs/assets/zh-work.png)

- **聊天、终端与 Desktop 三种视图**：既能对话推进，也能实时看终端或衔接桌面应用。
- **双栏 / 三栏分屏**：并排运行多个智能体与终端，拖动分隔线自由调整比例。
- **协作组与公告板**：多个会话互发消息、实时同步进度与核验结果，避免单模型自说自话。
- **按会话隔离记忆范围**：支持自由切换「工作」「工作与生活」「指定连接器」或「不使用记忆」，文件与终端权限独立控制。
- **远端协作** · 可以在首页请奇异点创建协作组、命名成员，并通过公告板分工。仅将允许共享的内容写入公告板。
- **本机客户端** · Work 也可以使用已配置的 DeepSeek Harness（DSH）。

## 每日复盘与周报

每晚回看今天推进了什么，周末看见这一周走了多远——跨来源活动分布、完成记录、每日手记与自动周报，全部安静地留在你的 Mac 本地。

<table>
<tr>
<td width="50%"><a href="docs/assets/zh-review.png"><img src="docs/assets/zh-review.png" alt="按小时统计各来源的活动"></a></td>
<td width="50%"><a href="docs/assets/zh-brief.png"><img src="docs/assets/zh-brief.png" alt="周报示例"></a></td>
</tr>
<tr><td><strong>每日节奏</strong> · 24 小时跨来源活动分布</td><td><strong>日报与周报</strong> · 每晚 22:00 / 每周日自动总结</td></tr>
</table>

### 本地优先与隐私

- **记忆库与索引保存在你的 Mac 本机**，随时查阅、编辑或移除。
- **按来源精细控制范围**，自由决定每个连接器读取哪些账号、文件夹或记录。
- **Work 记忆默认隔离**，私密与冷冻卡片不会出现在 Work 的记忆检索工具中。
- **权限透明可控**，文件、终端与连接器授权彼此独立，随用随开、随时断开。
- **模型与过滤程序** · 任务所需内容可能发送给所选模型。配对的过滤程序能读取所选来源的待处理原文。模型输入 Hook 只处理支持路径的文本，图片、文件直读和实时音频不在覆盖范围内。

## 安装奇异点

首次升级请先阅读[升级、签名与回退清单](docs/UPGRADE.zh-CN.md)。Mac 内部构建为 1.03（74）。请使用本分支的构建产物，或按下方说明从源码构建。

1. 保存草稿，等所有工作结束，暂停旧版后台任务并退出。备份旧版资料目录。
2. 核对分发方提供的 ZIP 校验值和应用签名，将 `Oddot.app` 放入「应用程序」。对外发布前须由发布者完成签名和公证。
3. 首次打开时会迁移同一账户的本机历史。旧目录保留，偏好和侧边栏使用默认值。先核对记忆、聊天和 Work，再重新确认同步与权限。

### 首次使用

1. 确保本机已安装并登录 **Codex CLI**（建议搭配 **Codex 订阅**）。
2. 打开奇异点，前往 **连接器 → 可使用**，先接入你最常用的一个来源（例如 Codex、飞书、Gmail 或 Notion）。
3. 启动首次 **Dreaming**。完成后，你就可以在「记忆」里浏览卡片，并随时用自然语言补充或修正。

## 从源码构建

需要 Apple 芯片 Mac、macOS 26 及以上、包含 macOS 26 SDK 的 Xcode、Homebrew 和 Git。构建脚本会按依赖锁文件自动打包独立的 Python 3.12 运行环境。

```sh
# 在本仓库根目录执行
brew install uv zstd
cd connectors
uv sync --locked --python 3.12 --managed-python
cd ../macOS
CONFIGURATION=Release ./build.sh
```

构建产物位于 `macOS/.build/Derived/Build/Products/Release/Oddot.app`。建议先执行一次 `./build.sh` 生成嵌入式连接器运行环境，再用 Xcode 打开工程。

<details>
<summary><strong>运行检查，按模块阅读源码</strong></summary>

在仓库根目录准备一次 Python 依赖，之后用 `./check` 跑离线回归。无需登录账号或先构建应用。

```sh
(cd connectors && uv sync --locked --python 3.12 --managed-python)
./check
```

| 命令 | 检查内容 |
|---|---|
| `./check python` | 连接器、写库中断与重试、指南示例及远程协议检查。每次从源码生成临时微信样本 ZIP 并核对 Swift 索引，不依赖本地发布包。 |
| `./check swift` | 更新包、消息操作、原生连接器、多账号隔离、任务关联、事务恢复、Dreaming 2.0 和本地过滤。 |
| `./check gui` | 在已登录的 macOS 桌面上检查聊天查找和首次引导布局，分三个进程新建、完成并重新打开待办。 |
| `./check build` | 用完整 Xcode 和 zstd 在临时目录构建 Debug 版，验证签名和内嵌 Python 环境，同时检查远程协作、媒体与语音。 |

默认执行 `python swift`。可组合运行，如 `./check python swift gui`。用 `./check all` 运行 [PR 自动检查](.github/workflows/checks.yml)的全部四组。每项标明通过、失败或未选择，任何选中项失败都会返回非零退出码。当系统选择 Command Line Tools 时，检查会自动使用 /Applications 中的完整 Xcode。其他安装路径可通过 `DEVELOPER_DIR` 指定。

检查使用临时用户目录和合成数据。Swift 和 GUI 测试程序隔离用户偏好设置。助手回归只运行多账号、事务、恢复和调度检查，完整助手套件可单独运行 `bash macOS/Tools/check-assistant.sh`。待办测试在断网沙箱内预填标题，只向测试窗口发送点击，重启后检查待办及关联任务的 ID、数量和状态。它不测试键盘输入、真实服务或正式应用启动。手动聊天窗口测试涉及系统剪贴板，未纳入上述命令。

| 模块 | 源码入口 |
| :--- | :--- |
| 原生应用 | [SwiftUI 窗口](macOS/Oddot/OddotApp.swift) · [状态管理](macOS/Oddot/OddotStore.swift) |
| Dreaming | [运行调度](macOS/Oddot/DreamRuntime.swift) · [首次索引](macOS/Oddot/FirstDreamIndex.swift) · [批次回执](macOS/Oddot/FirstDreamBatches.swift) |
| 智能体工具 | [MCP](macOS/Oddot/OddotMCP.swift) · [记忆工具](macOS/Oddot/MemoryTools.swift) · [Work 权限](macOS/Oddot/WorkMemory.swift) |
| 数据来源 | [Python 适配器](connectors/oddot_connectors/) · [扩展来源](macOS/Resources/OddotID/connector_sources.py) · [目录服务](macOS/Tools/Exchange/) |
| 远端与 Hook | [远端运行服务](macOS/Resources/OddotRemote/) · [Hook 注册](macOS/Oddot/OddotHooks.swift) · [隐私过滤](connectors/oddot_connectors/filter_gate.py) |
| 自动化检查 | [连接器测试](connectors/tests/) · [macOS 工具](macOS/Tools/) |

</details>

## 端到端测试

[查看 E2E 沙盒使用说明](e2e-sandbox/README.md)。测试应用使用独立的应用标识、合成数据、虚拟权限和本机模拟服务。十个场景覆盖 Dreaming、聊天、全双工语音、连接器隐私、远程协作和发布包检查。正式构建不包含沙盒控制接口。

## 开源许可

奇异点基于 [MIT 许可证](LICENSE) 开源。随附的第三方软件保留各自许可条款，详见[第三方声明](THIRD_PARTY_NOTICES.md)。

[Mac 版本说明](macOS/RELEASE-1.03.md) · [升级清单](docs/UPGRADE.zh-CN.md) · [English](README.md)
