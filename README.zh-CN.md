<p align="center"><a href="README.md">English</a>　 · 　<strong>简体中文</strong></p>

![MemoraX Work for Mac](docs/assets/zh-cover.png)

<!-- DEMO_VIDEO_START -->
<p align="center"><strong>MemoraX Work 产品演示</strong>　·　1 分 44 秒　·　1080p60　·　英文配音，中文字幕</p>

https://github.com/user-attachments/assets/f80afb1f-4b67-45ee-ad78-ba387cb43147

<!-- DEMO_VIDEO_END -->

<p align="center">
  <strong>未开口，已着手。</strong> 大多数 AI 都在等你先提问；MemoraX Work 是一款本地优先的个人 AI 助手，在你忙起来之前，已经替你连好上下文、沉淀深度个人知识、生成每日简报、排好今日待办，并可在首页对话内直接派发后台智能体完成深入研究与核验。
</p>

<p align="center">
  <a href="https://github.com/sheepyedu/Jarvis/releases/tag/v1.08"><strong>下载 1.08 ↗</strong></a>　·　
  <a href="#macos-108">1.08 新功能</a>　·　
  <a href="#核心亮点">核心亮点</a>　·　
  <a href="#全渠道连接器">连接器</a>　·　
  <a href="#ai-原生音视频理解">原生音视频</a>　·　
  <a href="#dreaming">Dreaming</a>　·　
  <a href="#待办与后台智能体">待办与后台智能体</a>　·　
  <a href="#每日复盘与周报">复盘</a>　·　
  <a href="#如何安装-jarvis">安装指南</a>　·　
  <a href="#从源码构建">源码构建</a>
</p>

> [!IMPORTANT]
> **主机需要 Apple 芯片 Mac 和 macOS 26 或更高版本。** 本项目由 **Codex CLI** 驱动智能体，建议具备 **Codex 订阅**，以获得完整的首页对话、后台 Dreaming 与自动化体验。

## 核心亮点

| 能力 | 为什么不一样 |
| :--- | :--- |
| **先于提问的主动式助手** | 不用手动建提醒。MemoraX Work 从往来邮件与聊天里自动识别截止时间，关键事项临期主动弹窗。 |
| **全渠道连接器** | 飞书、Gmail、Notion、GitHub、日历、WhatsApp、信息、会议、浏览器与 Codex / Claude 会话一站打通。 |
| **AI 原生音视频理解** | 基于 **Astra 6.3** 直接听原声里的语气、停顿与灵光一闪，不止于死板文字转写，自动归档到对应项目。 |
| **后台 Dreaming 与深度个人知识库** | 每 2 小时在后台整理人物、项目与口头承诺，沉淀为随时可浏览、可编辑的长期记忆与人物星图。 |
| **AI 规划待办 + 首页后台智能体** | 自动按轻重缓急排好今日清单、基于证据提议完工，并可在首页对话内直接调用后台智能体并行检索、核验与汇总。 |
| **每日简报与每周复盘** | 24 小时跨来源活跃热力图 + 自动日报 / 周报回顾这一周走了多远，记忆与复盘全部留在你的 Mac 本地。 |

## macOS 1.08

[下载 macOS arm64 正式版](https://github.com/sheepyedu/Jarvis/releases/tag/v1.08) · [升级说明与校验和](macOS/RELEASE-1.08.md)

在**记忆 → 总览 → 体验测试库**打开独立的临时库，使用 123 条虚构记忆和 274 份资料试用项目编辑、待办联动和原文回查。可随时重置，退出后清空本次改动。

项目变更记录显示实际修改的字段，自动待办可关联所属项目。批量提炼前会提示并跳过空白资料，未判定属性的关键事件不再默认标为「事实」。

## macOS 1.07

[1.07 发行版](https://github.com/sheepyedu/Jarvis/releases/tag/v1.07) · [升级说明与校验和](macOS/RELEASE-1.07.md) · [2,476 份原件全量报告](docs/SWIFT_V4_POOL_REPORT.md)

在**记忆**中查看今日综述、跨日时间线和重点待办，编辑项目分类规则，按关联项目筛选人物与知识。只有本地编辑时，定时或手动整理都在本机完成。也可选择「仅手动整理」。删除记忆先移入归档库，可随时恢复。

在**记忆 → 资料**导入本地文件或飞书导出件后，可离线预览。核对版本后再确认本轮发送。首页开启完整访问后可回查获准且读过的原文。撤下资料会清理本机受管副本和相关记忆，包括已归档的卡片。其他受影响资料需重新确认才能整理。

桌面沿用 Flow 推理通路和 Swift V4 记忆库。旧项目研究宿主、方舟直连和研究共享入口已退役，旧研究文件不会自动迁移或授权。[查看界面、撤权恢复和验证记录](docs/SWIFT_V4_MERGE.md)。

## 1.03 新功能

一台 Mac，两个随身入口。手机可通过远程中继使用聊天、待办、复盘和记忆。手表通过 iCloud 交换待办和录音。配对信息留在自己的设备上。

| 端 | 下载 | 使用说明 |
| --- | --- | --- |
| Mac | [Apple 芯片安装包](https://github.com/sheepyedu/Jarvis/releases/tag/v1.03) | [安装、配对与权限](macOS/RELEASE-1.03.md) |
| iPhone | [模拟器包和源码](https://github.com/sheepyedu/Jarvis/releases/tag/v1.03) | [启动、缓存和实时同步](ios/RELEASE-1.03.md) |
| Apple Watch | [模拟器包和源码](https://github.com/sheepyedu/Jarvis/releases/tag/v1.03) | [小组件、待办与录音](watchOS/RELEASE-1.03.md) |
| Relay | [自托管中继](https://github.com/sheepyedu/Jarvis/releases/tag/v1.03) | [部署和推送](relay/RELEASE-1.03.md) |

iPhone 和 Apple Watch 的模拟器包供 Mac 上的 Xcode 使用。安装到实体设备需用自己的 Apple 开发团队签名。默认队列模式与 Apple 锁屏推送分开配置。

## 1.02 新功能

| 想做什么 | 从这里开始 |
| :--- | :--- |
| **管理远程服务器（SSH）** | 到「设置 → 远程服务器」添加 SSH 主机，用于**远程 Codex 同步**与**手机端中继 SSH 一键部署**。本机登录凭据与记忆仅留在 Mac 本地。 |
| **查找服务器上的讨论** | 单独连接[远程 Codex](macOS/Resources/Guides/codex-remote/zh-Hans-human.md)，指定远端的 `~/.codex` 或自定义目录。增量同步对话文本，附件只保留远端引用。 |
| **接入企业微信** | 在手机上[扫码授权企业微信机器人](macOS/Resources/SourceGuides/wecom/zh-Hans-human.md)。初始只选待办，也可按权限同步日历、会议安排、文档索引和机器人会话信息。员工聊天正文不在读取范围内。 |
| **用语音继续聊天** | 到「设置 → 语音」选择 Codex 实时语音或本地语音，再从首页开始对话。你可以在播报时打断并追问。本地方案在 Mac 上识别和合成语音，回答仍由所选模型生成。 |
| **管理隐私与测试 Hook** | 打开「连接器 → Hook」。在「隐私过滤」中配对可信的本机程序，对所选来源先过滤再保存。「Hook 测试」可分项观察事件或运行模型输入样例，默认关闭，退出应用后自动重置。 |

## 未开口，已理清

你不需要先复制粘贴半天背景。问一句「移动端改版明天评审，谁还有东西没交」，MemoraX Work 跨飞书、Gmail、Notion、GitHub 与日历直接汇总阻塞项与截止时间，同时主动提醒你今天五点截止的供应商合同。

[![MemoraX Work 跨来源汇总阻塞项并主动弹出临期合同提醒](docs/assets/zh-chat.png)](docs/assets/zh-chat.png)

| 场景 | 可以这样问 |
| :--- | :--- |
| **跨来源追进度** | 「移动端改版明天评审，谁还有东西没交？还没确认的单独标出来。」 |
| **记忆核对** | 「这两条关于采购预算的记录有冲突吗？先告诉我哪里不同再合并。」 |
| **周期简报** | 「每个工作日上午九点，把今天等别人回复的事按优先级发给我。」 |
| **首页后台智能体** | 「后台对照最近几封邮件和项目笔记，梳理本季度待确认的风险点并给我一份简报。」 |

## 全渠道连接器

散落在各处的日常，连进来就够了。所有连接器按来源精细控制同步范围，支持多账号独立配置。

[![MemoraX Work 深色模式「可使用」连接器页面，直观展示 20 多个内置连接器](docs/assets/zh-connectors.png)](docs/assets/zh-connectors.png)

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

很多好主意，从来不写在文档里。MemoraX Work 接入 **Astra 6.3** 原生音视频理解，直接听原声——连午休闲聊里那半拍犹豫和灵光一闪都不会漏掉，并顺着历史记忆自动归档进对应项目。

[![Astra 6.3 直接理解午休原声并自动归档至门店备货项目](docs/assets/zh-audio.png)](docs/assets/zh-audio.png)

- **听原声，不止读逐字稿**：捕捉语气、停顿、情绪与潜台词，准确分辨随口吐槽和真正要落地的点子。
- **跨场景自动归档**：听完一段录音或会议音视频，自动匹配已有项目卡片（例如「预报有雨时多备热汤」自动落入「门店备货」）。
- **多来源音视频覆盖**：支持 Just Press Record 录音、Zoom 与腾讯会议音视频资料。

## Dreaming

你忙着推进工作，MemoraX Work 在后台悄悄「做梦」——把零散消息、邮件、录音与代码提交消化成有脉络的长期记忆。

![MemoraX Work 工作流：多源连接器 → 本机统一索引 → 后台 Dreaming → 记忆、待办与首页后台智能体](docs/assets/zh-architecture.png)

| 阶段 | 发生了什么 |
| :--- | :--- |
| **首次整理** | 按时间线索引已授权范围内的记录，自动标出近期活动，沿着人物、项目与事件建立关联。 |
| **初稿与复核** | 分批生成记忆卡片，随后自动核对依据、去重合并、补正冲突细节。 |
| **日常整理** | 默认每两小时检查新增和修订的记录，可在「整理」中调整间隔。长时间离线后优先整理最近 48 小时。 |
| **日报与周报** | 自动汇总今天推进了什么、完成了什么、还有哪些需要跟进，随时回看历史周报。 |

### 它记住的不是文件夹，是人与事

按 **人物、项目、任务、知识** 浏览所有记忆。记不清项目名字时，从人物星图点开对方顺藤摸瓜；打开任意项目卡片，谁负责、卡在哪、关联哪些任务一眼看清。

<table>
<tr>
<td width="50%"><a href="docs/assets/zh-people.png"><img src="docs/assets/zh-people.png" alt="围绕当前用户展开的深色人物关系星图"></a></td>
<td width="50%"><a href="docs/assets/zh-projects.png"><img src="docs/assets/zh-projects.png" alt="项目管理视图，移动端改版与门店备货关联人物与任务"></a></td>
</tr>
<tr><td><strong>人物关系</strong> · 从某个人找回全部线索</td><td><strong>项目脉络</strong> · 谁负责、卡在哪一目了然</td></tr>
</table>

## 待办与后台智能体

好用的个人 AI 助手不止停留在静态清单。MemoraX Work 会先按轻重缓急排好今日待办，在跨来源资料出现交付证据时自动提议完工；遇到需要并行查证、比对材料或分步分析的复杂问题时，直接在首页对话内启动后台智能体并自动汇总结果。

[![深色模式待办列表，按轻重缓急排列](docs/assets/zh-tasks.png)](docs/assets/zh-tasks.png)

- **AI 规划待办与定时简报**：自动排好今日轻重缓急、追踪基于真实证据的完工建议，并按设定周期生成个人简报。
- **首页内联后台智能体**：在 MemoraX Work 首页对话中直接派发后台智能体并行检索或核验，实时展示进度卡片并支持随时中止。
- **完成后自动回传汇总**：后台智能体执行完成后自动将结构化结果回传首页对话（及完全访问模式下的语音对话），为你整理成清晰结论。
- **受控只读记忆范围**：后台智能体仅读取当轮获授权的只读记忆范围，私密与冷冻卡片始终留在你的 Mac 本地受保护。

## 每日复盘与周报

每晚回看今天推进了什么，周末看见这一周走了多远——跨来源活动分布、完成记录、每日手记与自动周报，全部安静地留在你的 Mac 本地。

<table>
<tr>
<td width="50%"><a href="docs/assets/zh-review.png"><img src="docs/assets/zh-review.png" alt="24 小时跨来源活动热力图、已完成待办与每日手记"></a></td>
<td width="50%"><a href="docs/assets/zh-brief.png"><img src="docs/assets/zh-brief.png" alt="每日简报与历史周报，支持每晚与每周日 22:00 自动生成"></a></td>
</tr>
<tr><td><strong>每日节奏</strong> · 24 小时跨来源活动分布</td><td><strong>日报与周报</strong> · 每晚 22:00 / 每周日自动总结</td></tr>
</table>

### 本地优先与隐私

- **记忆库与索引保存在你的 Mac 本机**，随时查阅、编辑或移除。
- **按来源精细控制范围**，自由决定每个连接器读取哪些账号、文件夹或记录。
- **后台智能体记忆默认隔离**，私密与冷冻卡片不会泄露给后台智能体的记忆检索工具。
- **权限透明可控**，首页访问级别、本机文件与连接器授权彼此独立，随用随开、随时断开。
- **模型与过滤程序** · 任务所需内容可能发送给所选模型。配对的过滤程序能读取所选来源的待处理原文。模型输入 Hook 只处理支持路径的文本，图片、文件直读和实时音频不在覆盖范围内。

## 如何安装 MemoraX Work

请按[从源码构建](#从源码构建)生成 **MemoraX Work.app**。下方上游 1.07 下载包仍沿用发布时的文件名和应用名。

### 1. 下载并放入「应用程序」

**1.08（构建 77）** 适用于 Apple 芯片 Mac 及 macOS 26 或更新版本。把 [Jarvis-1.08-77-macOS-arm64.zip](https://github.com/sheepyedu/Jarvis/releases/download/v1.08/Jarvis-1.08-77-macOS-arm64.zip) 与 [SHA-256 校验文件](https://github.com/sheepyedu/Jarvis/releases/download/v1.08/Jarvis-1.08-77-macOS-arm64.zip.sha256) 保存到同一目录，在该目录运行

```sh
shasum -a 256 -c Jarvis-1.08-77-macOS-arm64.zip.sha256
```

SHA-256 `3439ea166108c54be664f72b6ec19f110df9bce4454a43c18e52ae7b17a98963`

确认校验结果为 `OK` 后，退出旧版，备份 Jarvis 数据，再解压并将 **`Jarvis.app`** 放入 **「应用程序」**。

### 2. 首次打开（未公证应用引导）

由于 Jarvis 暂未进行 Apple 公证，macOS 会在第一次启动时弹出安全拦截提示（例如 **「无法验证开发者」**、**「Apple 无法验证 Jarvis」** 或 **「已损坏，无法打开」**）。只需放行一次，任选以下任一方式即可正常打开：

- **方式一：系统设置放行（图形界面）**
  1. 双击打开 `Jarvis.app`，看到拦截提示后点「完成 / 好」。
  2. 打开 **系统设置 → 隐私与安全性**，下滑至「安全性」区域。
  3. 点击 Jarvis 旁边的 **「仍要打开」**，输入密码或使用触控 ID 确认即可。

- **方式二：一行终端命令（最快，同时解决「已损坏」提示，任意存放位置都适用）**
  在终端输入 `xattr -dr com.apple.quarantine `（**注意末尾留一个空格**），然后直接从访达把 **`Jarvis.app`** 拖进终端窗口自动填入真实路径，再按回车即可（无论放在「应用程序」「下载」还是桌面都有效）：
  ```sh
  xattr -dr com.apple.quarantine <把 Jarvis.app 拖入终端自动填入路径>
  ```
  如果已将应用放入「应用程序」，也可以直接执行：
  ```sh
  xattr -dr com.apple.quarantine /Applications/Jarvis.app
  ```
  执行完成后，直接双击 **`Jarvis.app`** 即可启动。

### 3. 连接 Codex CLI，开始首次体验

1. 确保本机已安装并登录 **Codex CLI**（建议搭配 **Codex 订阅**）。
2. 打开 MemoraX Work，前往 **连接器 → 可使用**，先接入你最常用的一个来源（例如 Codex、飞书、Gmail 或 Notion）。
3. 启动首次 **Dreaming**。完成后，你就可以在「记忆」里浏览卡片，并随时用自然语言补充或修正。

### 体验内置测试库

在「记忆 → 总览」点「体验测试库」，即可在独立的临时库里编辑虚构项目、完成关联待办、归档和恢复记忆。在项目的「来源与依据」打开原文，也可到「资料」检查可读正文或撤下文件，观察关联记忆如何变化。测试库仅在本机运行，不连接账号或发送资料。

「重置测试库」会重新载入内置样例。「清空并退出」会删除这次体验的副本和改动。正式库的记录和文件始终保留在原处。

## 从源码构建

Mac 工作台支持 MemoraX 登录，也可以选择「以游客身份使用」。游客与登录账号共用本机数据。请参阅[联调版与正式签名配置](docs/FINANCE_LOGIN.md)。

需要 Apple 芯片 Mac、macOS 26 及以上、包含 macOS 26 SDK 的 Xcode、Homebrew 和 Git。构建脚本会按依赖锁文件自动打包独立的 Python 3.12 运行环境。

```sh
git clone https://github.com/sheepyedu/Jarvis.git
cd Jarvis
brew install uv zstd
cd connectors
uv sync --locked --python 3.12 --managed-python
cd ../macOS
CONFIGURATION=Release ./build.sh
```

构建产物位于 `macOS/.build/Derived/Build/Products/Release/MemoraX Work.app`。本地开发需要联调 MemoraX 登录时，将最后一行改为 `./build.sh`，产物位于 `Debug/MemoraX Work.app`。首次构建生成连接器运行环境后，也可以在 Xcode 中直接运行 Debug。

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
| `./check build` | 用完整 Xcode 和 zstd 在临时目录构建 Debug 版，验证签名和内嵌 Python 环境，同时检查媒体与语音。 |

默认执行 `python swift`。可组合运行，如 `./check python swift gui`。用 `./check all` 运行 [PR 自动检查](.github/workflows/checks.yml)的全部四组。每项标明通过、失败或未选择，任何选中项失败都会返回非零退出码。当系统选择 Command Line Tools 时，检查会自动使用 /Applications 中的完整 Xcode。其他安装路径可通过 `DEVELOPER_DIR` 指定。

检查使用临时用户目录和合成数据。Swift 和 GUI 测试程序隔离用户偏好设置。助手回归只运行多账号、事务、恢复和调度检查，完整助手套件可单独运行 `bash macOS/Tools/check-assistant.sh`。待办测试在断网沙箱内预填标题，只向测试窗口发送点击，重启后检查待办及关联任务的 ID、数量和状态。它不测试键盘输入、真实服务或正式应用启动。手动聊天窗口测试涉及系统剪贴板，未纳入上述命令。

| 模块 | 源码入口 |
| :--- | :--- |
| 原生应用 | [SwiftUI 窗口](macOS/Jarvis/JarvisApp.swift) · [状态管理](macOS/Jarvis/JarvisStore.swift) |
| Dreaming | [运行调度](macOS/Jarvis/DreamRuntime.swift) · [首次索引](macOS/Jarvis/FirstDreamIndex.swift) · [批次回执](macOS/Jarvis/FirstDreamBatches.swift) |
| 智能体工具 | [MCP](macOS/Jarvis/JarvisMCP.swift) · [记忆工具](macOS/Jarvis/MemoryTools.swift) · [后台智能体](macOS/Jarvis/AgentChain.swift) · [智能体记忆范围](macOS/Jarvis/WorkMemory.swift) |
| 数据来源 | [Python 适配器](connectors/jarvis_connectors/) · [扩展来源](macOS/Resources/JarvisID/connector_sources.py) · [目录服务](macOS/Tools/Exchange/) |
| 远端与 Hook | [远端运行服务](macOS/Resources/JarvisRemote/) · [Hook 注册](macOS/Jarvis/JarvisHooks.swift) · [隐私过滤](connectors/jarvis_connectors/filter_gate.py) |
| 自动化检查 | [连接器测试](connectors/tests/) · [macOS 工具](macOS/Tools/) |

</details>

## 端到端测试

[查看 E2E 沙盒使用说明](e2e-sandbox/README.md)。测试应用使用独立的应用标识、合成数据、虚拟权限和本机模拟服务。场景覆盖 Dreaming、聊天、全双工语音、连接器隐私和发布包检查。正式构建不包含沙盒控制接口。

## 开源许可

MemoraX Work 基于 [MIT 许可证](LICENSE) 开源。随附的第三方软件保留各自许可条款，详见[第三方声明](THIRD_PARTY_NOTICES.md)。

<p align="center"><a href="https://github.com/sheepyedu/Jarvis/releases/tag/v1.08">版本说明</a>　·　<a href="https://github.com/sheepyedu/Jarvis/issues">反馈问题</a>　·　<a href="README.md">English</a></p>
