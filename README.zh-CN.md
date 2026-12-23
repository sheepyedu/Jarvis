<p align="center"><a href="README.md">English</a>　 · 　<strong>简体中文</strong></p>

![Jarvis for Mac，记住来龙去脉，接着做下一件事](docs/assets/zh-cover.png)

<p align="center">
  <strong>一个原生 Mac 助手。记住聊过的决定，跟进答应过的事，把具体工作交给智能体。</strong>
</p>
<p align="center">
  <a href="https://github.com/sheepyedu/Jarvis/releases/tag/v1.0"><strong>下载 1.0 ↗</strong></a>　·　
  <a href="#首次使用">首次使用</a>　·　
  <a href="#dreaming">Dreaming</a>　·　
  <a href="#连接器">连接器</a>　·　
  <a href="#隐私与权限">隐私与权限</a>　·　
  <a href="#从源码构建">从源码构建</a>　·　
  <a href="LICENSE">MIT</a>
</p>

> [!IMPORTANT]
> **Apple 芯片 · macOS 26 或更高版本**　构建 65 使用本地临时签名，未使用 Apple Developer ID，未通过 Apple 公证和 Gatekeeper 分发评估。系统可能阻止打开。请保持系统安全保护开启，也可以[从源码构建](#从源码构建)。

## 昨天聊到哪儿了？

摄影展周六开幕。平面图在 Notion 里，摄影师通过邮件改了两幅作品的方向，入场时间还得翻会议记录。问一句「开幕前还需要确认哪些事」，让 Jarvis 把零散的进展放在一起，顺带提醒你把入口左侧的两只画框转过来。

[![Jarvis 根据摄影展的筹备记录，按时间和联系人列出开幕前的检查清单](docs/assets/zh-chat.png)](docs/assets/zh-chat.png)

| 在哪里 | 可以这样问 |
| :--- | :--- |
| **聊天** | 「上次看完场地以后，哪些安排变了？还没确认的单独标出来。」 |
| **记忆** | 「这两张卡写的是同一个摄影展吗？先告诉我哪里不同，再决定要不要合并。」 |
| **待办** | 「每个工作日上午九点，告诉我开幕前还有哪些事在等别人回复。」 |
| **Work** | 「检查展览网站上哪些图片缺少说明。先列出文件名，暂时不用改。」 |

## 首次使用

1. **准备环境。** 安装 Codex CLI 并登录。首页对话和 Dreaming 通过本机 CLI 运行，使用 API Key 时同样需要。模型服务可能产生费用。Work 中的其他智能体按各自要求配置。
2. **下载应用。** 获取 [Mac 版压缩包](https://github.com/sheepyedu/Jarvis/releases/download/v1.0/Jarvis-1.0-65-macOS-arm64.zip) 和 [SHA-256 校验文件](https://github.com/sheepyedu/Jarvis/releases/download/v1.0/Jarvis-1.0-65-macOS-arm64.zip.sha256)。校验后解压，将 Jarvis.app 移到「应用程序」，再按需授权。
3. **先接一个来源。** 打开「连接器 → 可使用」，以 Codex 为例，先看接入指南和读取范围，再连接并核对最近一次同步时间。熟悉范围前可以选择「按需同步」。
4. **开始首次 Dreaming。** 确认本次参与整理的来源。完成后在「记忆」里看一遍卡片，直接通过对话更正人名、日期或项目归属。下次回来，就可以问「这几天有什么变化」。

<details>
<summary><strong>校验构建 65</strong> · 33,658,848 字节</summary>

把两个下载文件放在同一目录，在该目录运行以下命令。

```sh
shasum -a 256 -c Jarvis-1.0-65-macOS-arm64.zip.sha256
```

预期 SHA-256

```text
9fe59f221d3490ff66639482812a3b9f1906bee81f394fc68b8b8b305b052577
```

</details>

## Dreaming

Dreaming 会定期回看你选择的来源。比如，对方在消息里改了交付日期，Jarvis 可以把它和已有项目联系起来，更新待办，让你下次对话时接着这个进度聊。

![从连接器到本地索引、模型辅助整理、记忆与待办的数据流](docs/assets/zh-architecture.png)

| 阶段 | 发生了什么 |
| :--- | :--- |
| **首次整理** | 将授权范围内可用的记录按时间建立索引，标出近期活动。模型可以沿着人物、项目和事件查找关联。 |
| **初稿与复核** | 模型可以分批保存记忆，第二轮再核对依据，检查疑似重复的卡片，合并或补正已有内容。 |
| **日常整理** | 默认每两小时检查一次，可在「整理」里调整间隔。离开一段时间后，错过的时段可合并处理。 |
| **日报与周报** | 回顾发生了什么、完成了哪些事，还有什么需要跟进。也可以从历史周报回到之前的一周。 |

### 记忆可以随时修正

按**人物、项目、任务、知识、生活**浏览。打开卡片查看关联，或者让 Jarvis 找出彼此矛盾的记录。记不清项目名称时，也可以从人物关系图里的某个人找起。

<table>
<tr>
<td width="50%"><a href="docs/assets/zh-memory.png"><img src="docs/assets/zh-memory.png" alt="记忆总览、五个分类与对话输入框"></a></td>
<td width="50%"><a href="docs/assets/zh-people.png"><img src="docs/assets/zh-people.png" alt="围绕当前用户展开的人物关系图"></a></td>
</tr>
<tr><td><strong>记忆总览</strong> · 查看最近的变化</td><td><strong>人物关系</strong> · 从某个人找回线索</td></tr>
</table>

### 答应过的事，什么时候再跟进？

在待办页直接说出要做的事，设置一次性提醒或周期简报。点「自动归档」，核对 Jarvis 判断已经完成的任务。到了晚上，打开复盘，看看不同来源的活动分布，再给这一天留一句手记。

<table>
<tr>
<td width="50%"><a href="docs/assets/zh-tasks.png"><img src="docs/assets/zh-tasks.png" alt="待办列表、截止日期、定时任务与发送按钮"></a></td>
<td width="50%"><a href="docs/assets/zh-review.png"><img src="docs/assets/zh-review.png" alt="分时段活动热力图、完成记录与手记"></a></td>
</tr>
<tr><td><strong>待办</strong> · 安排下一步</td><td><strong>复盘</strong> · 回看这一天</td></tr>
</table>

## Work

在 Jarvis 中派发任务，也可以直接新建一个 Work 会话。任务交出去以后，仍能在原线程里追问，选择工作目录，并为本次会话单独设置记忆范围。

[![Work 检查摄影展网站，列出链接、图片说明和移动端布局的核对结果](docs/assets/zh-work.png)](docs/assets/zh-work.png)

- **聊天、终端与 Desktop** 提供不同的工作方式。部分桌面服务需要切换到对应应用。
- **分屏** 支持同时查看两个或三个聊天与终端。拖动分隔线可以调整大小。
- **多智能体协作** 允许加入同一组的会话互发消息，通过公告板同步进展。智能体内部创建的子任务留在父会话中。
- **记忆范围** 可选择工作、工作与生活、指定连接器或不使用记忆。文件和终端的权限单独设置。

## 连接器

从最常反复查找的那个来源开始，按需增加。

[![连接器的可使用页面，包含邮件、备忘、会议及开发工具等来源](docs/assets/zh-connectors.png)](docs/assets/zh-connectors.png)

| 类别 | 可接入的来源举例 |
| :--- | :--- |
| 邮件与日程 | Gmail、IMAP 邮箱、EML 文件、日历、提醒事项 |
| 笔记与协作 | Apple 备忘录、Notion、飞书、GitHub |
| 消息与会议 | 信息、WhatsApp、Just Press Record、Zoom、腾讯会议 |
| 本地活动 | 浏览器历史、应用使用记录、X 导出文件 |
| 智能体会话 | Codex、Claude、Antigravity、Orca |
| 天气 | 通过快捷指令获取 Apple 天气，或单独配置预报来源 |
| 可下载的第三方连接器 | Google Workspace、Microsoft Teams、Linear、Slack、微信导出记录 |

**多账号。** Notion、飞书、GitHub 和 Gmail 首次连接成功后，可以回到「可使用」继续添加其他账号。每个账号独立设置。

**社区模板。** 用户分享的模板说明如何读取本地快照。模板不能自行安装可执行代码。目录中支持的在线服务使用随应用提供的适配器。接入前请核对发布者和所需权限。

[查看全部中英文接入指南 →](connectors/CONNECTORS.md)　·　[阅读清单模板](macOS/Examples/reading-log.json)

## 隐私与权限

**记忆库和索引保存在你的 Mac 上。** 使用 AI 功能时，相关消息、文件、记忆片段或音频可能发送给你选择的模型服务商。云端连接器同步时也会访问相应的服务。

| 设置 | 影响范围 |
| :--- | :--- |
| 连接器范围 | 决定读取哪些账号、文件夹或记录。不同来源可选的范围各有不同。 |
| Work 记忆 | Work 的记忆工具排除私密和冷冻卡片。主动发送的文件以及终端权限单独控制。 |
| 录音访问 | 授予完整记忆权限后，转写服务可查询私密和冷冻记忆，并在处理录音时新增或修订记忆。 |
| 连接器分享 | 提交社区模板时，名称、读取范围说明和接入指南会发送到服务器审核。提交前请核对文字内容。 |

重要结论请先回看原始记录。提交问题反馈时，请移除账号信息、令牌、本机路径、录音逐字稿和私人消息。

## 从源码构建

需要 Apple 芯片、macOS 26 或更高版本、包含 macOS 26 SDK 的 Xcode、Homebrew 和 Git。构建脚本会按仓库中的依赖锁文件打包独立的 Python 3.12 运行环境。

```sh
git clone https://github.com/sheepyedu/Jarvis.git
cd Jarvis
brew install uv zstd
cd connectors
uv sync --locked --python 3.12 --managed-python
cd ../macOS
CONFIGURATION=Release ./build.sh
```

生成的应用位于 `macOS/.build/Derived/Build/Products/Release/Jarvis.app`。建议先运行一次构建脚本，生成连接器运行环境，再打开 Xcode 工程。

<details>
<summary><strong>运行检查，按模块阅读源码</strong></summary>

安装好上面的依赖后，在仓库根目录运行。

```sh
(cd connectors && .venv/bin/python -m pytest -q)
connectors/.venv/bin/python connectors/tools/package_wechat.py
connectors/.venv/bin/python macOS/Tools/check-connector-guides.py
(cd macOS && bash Tools/check-first-use-tour.sh)
```

打包命令会生成指南检查所需的纯数据模板。最后一项在隔离的用户目录中渲染 macOS 视图，需要图形桌面会话。

| 模块 | 源码入口 |
| :--- | :--- |
| 原生应用 | [SwiftUI 窗口](macOS/Jarvis/JarvisApp.swift) · [状态管理](macOS/Jarvis/JarvisStore.swift) |
| Dreaming | [运行调度](macOS/Jarvis/DreamRuntime.swift) · [首次索引](macOS/Jarvis/FirstDreamIndex.swift) · [批次回执](macOS/Jarvis/FirstDreamBatches.swift) |
| 智能体工具 | [MCP](macOS/Jarvis/JarvisMCP.swift) · [记忆工具](macOS/Jarvis/MemoryTools.swift) · [Work 权限](macOS/Jarvis/WorkMemory.swift) |
| 数据来源 | [Python 适配器](connectors/jarvis_connectors/) · [扩展来源](macOS/Resources/JarvisID/connector_sources.py) · [目录服务](macOS/Tools/Exchange/) |
| 自动化检查 | [连接器测试](connectors/tests/) · [macOS 工具](macOS/Tools/) |

</details>

## 开源许可

Jarvis 使用 [MIT 许可证](LICENSE)。随附的第三方软件保留各自的许可条款，详见[第三方声明](THIRD_PARTY_NOTICES.md)。

<p align="center"><a href="https://github.com/sheepyedu/Jarvis/releases/tag/v1.0">版本说明</a>　·　<a href="https://github.com/sheepyedu/Jarvis/issues">反馈问题</a>　·　<a href="README.md">English</a></p>
