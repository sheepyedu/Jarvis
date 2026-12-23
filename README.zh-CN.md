<p align="center"><a href="README.md">English</a>　 · 　<strong>简体中文</strong></p>

![Jarvis for Mac](docs/assets/zh-cover.png)

<!-- DEMO_VIDEO_START -->
<table>
  <tr>
    <td align="center" width="900">
      <br />
      <strong>🎬 产品演示视频（即将上线）</strong><br />
      <sub>将录制好的演示视频链接拖入此处，替换本占位区域。</sub>
      <br /><br />
    </td>
  </tr>
</table>
<!-- DEMO_VIDEO_END -->

<p align="center">
  <strong>未开口，已着手。</strong> Jarvis 是一款原生 macOS 主动式智能助手。它连接你散落在微信、邮件、日历、笔记、会议与代码会话里的上下文，在后台通过 <strong>Dreaming</strong> 自动整理人物、项目与承诺，并把具体任务直接交给 <strong>Work</strong> 多智能体工作区协作推进。
</p>

<p align="center">
  <a href="https://github.com/sheepyedu/Jarvis/releases/tag/v1.0"><strong>下载 1.0 ↗</strong></a>　·　
  <a href="#如何安装-jarvis">安装指南</a>　·　
  <a href="#核心体验">核心体验</a>　·　
  <a href="#dreaming">Dreaming</a>　·　
  <a href="#work">Work</a>　·　
  <a href="#连接器">连接器</a>　·　
  <a href="#从源码构建">从源码构建</a>　·　
  <a href="LICENSE">MIT</a>
</p>

> [!IMPORTANT]
> **仅支持 Apple 芯片 Mac（macOS 26 及以上）。** 本项目由 **Codex CLI** 驱动智能体，建议具备 **Codex 订阅**，以获得完整的首页对话、后台 Dreaming 与自动化体验。

## 如何安装 Jarvis

### 1. 下载并放入「应用程序」

前往 Releases 下载 [**Jarvis-1.0-65-macOS-arm64.zip**](https://github.com/sheepyedu/Jarvis/releases/download/v1.0/Jarvis-1.0-65-macOS-arm64.zip)，解压后将 **`Jarvis.app`** 拖入 **「应用程序」**（`/Applications`）。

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
2. 打开 Jarvis，前往 **连接器 → 可使用**，先接入你最常用的一个来源（例如 Codex、日历、邮件或微信）。
3. 启动首次 **Dreaming**。完成后，你就可以在「记忆」里浏览卡片，并随时用自然语言补充或修正。

## 核心体验

摄影展周六开幕：平面图在 Notion 里，摄影师在邮件里换了两幅作品的方向，入场时间藏在会议记录中。问一句「开幕前还需要确认哪些事」，Jarvis 会跨来源把进展汇合在一起，连入口左侧两只画框需要旋转也会提前提醒你。

[![Jarvis 跨来源整理摄影展筹备清单](docs/assets/zh-chat.png)](docs/assets/zh-chat.png)

| 在哪里 | 可以这样问 |
| :--- | :--- |
| **聊天** | 「上次看完场地以后，哪些安排变了？还没确认的单独标出来。」 |
| **记忆** | 「这两张卡写的是同一个摄影展吗？先告诉我哪里不同，再决定要不要合并。」 |
| **待办** | 「每个工作日上午九点，告诉我开幕前还有哪些事在等别人回复。」 |
| **Work** | 「检查展览网站上哪些图片缺少说明，先列出文件名，暂时不用改。」 |

## Dreaming

**Dreaming** 是 Jarvis 在后台持续工作的整理引擎。它定期回看你选择的来源：聊天里新约的截止日期会自动关联到对应项目、更新待办，并为你下一次开口准备好多维度上下文。

![Jarvis 工作流：多源连接器 → 本机统一索引 → 后台 Dreaming → 记忆、待办与 Work 多智能体交付](docs/assets/zh-architecture.png)

| 阶段 | 发生了什么 |
| :--- | :--- |
| **首次整理** | 按时间线索引已授权范围内的记录，自动标出近期活动，沿着人物、项目与事件建立关联。 |
| **初稿与复核** | 分批生成记忆卡片，随后自动核对依据、去重合并、补正冲突细节。 |
| **日常整理** | 默认每两小时后台运行一次（可在「整理」中调整间隔），离开一段时间后错过的时段会自动合并补齐。 |
| **日报与周报** | 自动汇总今天推进了什么、完成了什么、还有哪些需要跟进，随时回看历史周报。 |

### 记忆与人物图谱

按 **人物、项目、任务、知识、生活** 浏览所有记忆。每张卡片都可以打开核对关联、直接通过对话修正；记不清项目名称时，也可以从人物关系图里点开对方顺藤摸瓜。

<table>
<tr>
<td width="50%"><a href="docs/assets/zh-memory.png"><img src="docs/assets/zh-memory.png" alt="记忆总览、五个分类与对话输入框"></a></td>
<td width="50%"><a href="docs/assets/zh-people.png"><img src="docs/assets/zh-people.png" alt="围绕当前用户展开的人物关系图"></a></td>
</tr>
<tr><td><strong>记忆总览</strong> · 一眼看清最近的变化</td><td><strong>人物关系</strong> · 从某个人找回全部线索</td></tr>
</table>

### 待办跟进与每日复盘

直接用自然语言创建一次性提醒或周期简报；打开 **自动归档** 查看 Jarvis 自动判断已完成的任务；到了晚上打开 **复盘**，对比各来源的分时段活跃热力图，再给这一天留一句手记。

<table>
<tr>
<td width="50%"><a href="docs/assets/zh-tasks.png"><img src="docs/assets/zh-tasks.png" alt="待办列表、截止日期与定时任务"></a></td>
<td width="50%"><a href="docs/assets/zh-review.png"><img src="docs/assets/zh-review.png" alt="分时段活动热力图、完成记录与每日手记"></a></td>
</tr>
<tr><td><strong>待办</strong> · 安排下一步与周期简报</td><td><strong>复盘</strong> · 回看一整天的节奏</td></tr>
</table>

## Work

在 Jarvis 里直接派发任务，或新建一个 **Work** 会话。选择工作目录、指定本轮记忆范围，让多个智能体在同一套工作区里无缝接力。

[![Work 多智能体工作区](docs/assets/zh-work.png)](docs/assets/zh-work.png)

- **聊天、终端与 Desktop 三种视图**：既能自然对话推进，也能直接盯终端或衔接桌面应用。
- **双栏 / 三栏分屏**：并排查看多个会话与终端，拖动分隔线自由调整比例。
- **协作组与公告板**：加入同一协作组的会话可互发消息、同步进度，子任务自动归属父会话。
- **灵活的记忆范围**：支持按会话切换「工作」「工作与生活」「指定连接器」或「不使用记忆」，文件与终端权限独立控制。

## 连接器

从你每天最常反复查找的那一个来源开始，按需扩展。

[![Jarvis 可用连接器列表](docs/assets/zh-connectors.png)](docs/assets/zh-connectors.png)

| 类别 | 支持来源举例 |
| :--- | :--- |
| 邮件与日程 | Gmail、IMAP 邮箱、EML 文件、日历、提醒事项 |
| 笔记与协作 | Apple 备忘录、Notion、飞书、GitHub |
| 消息与会议 | 信息、WhatsApp、Just Press Record、Zoom、腾讯会议 |
| 本地活动 | 浏览器历史、应用使用记录、X 导出文件 |
| 智能体会话 | Codex、Claude、Antigravity、Orca |
| 天气 | 通过快捷指令接入 Apple 天气，或配置预报源 |
| 可下载扩展连接器 | 微信本地桥接与导出、Google Workspace、Microsoft Teams、Linear、Slack |

- **多账号支持**：Notion、飞书、GitHub、Gmail 等支持添加多个账号，各自独立配置与同步。
- **可扩展生态**：支持导入社区快照模板，轻松接入更多本地数据源。

[查看全部中英文接入指南 →](connectors/CONNECTORS.md)　·　[阅读清单模板示例](macOS/Examples/reading-log.json)

## 本地优先与隐私

- **记忆库与索引保存在你的 Mac 本机**，随时可以查阅、编辑或移除。
- **按来源精细控制范围**，自由决定每个连接器读取哪些账号、文件夹或记录。
- **Work 记忆默认隔离**，私密与冷冻卡片不会出现在 Work 的记忆检索工具中。
- **权限透明可控**，文件、终端与连接器授权彼此独立，随用随开、随时断开。

## 从源码构建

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

构建产物位于 `macOS/.build/Derived/Build/Products/Release/Jarvis.app`。建议先执行一次 `./build.sh` 生成嵌入式连接器运行环境，再用 Xcode 打开工程。

<details>
<summary><strong>运行检查，按模块阅读源码</strong></summary>

安装上述依赖后，在仓库根目录运行：

```sh
(cd connectors && .venv/bin/python -m pytest -q)
connectors/.venv/bin/python connectors/tools/package_wechat.py
connectors/.venv/bin/python macOS/Tools/check-connector-guides.py
(cd macOS && bash Tools/check-first-use-tour.sh)
```

| 模块 | 源码入口 |
| :--- | :--- |
| 原生应用 | [SwiftUI 窗口](macOS/Jarvis/JarvisApp.swift) · [状态管理](macOS/Jarvis/JarvisStore.swift) |
| Dreaming | [运行调度](macOS/Jarvis/DreamRuntime.swift) · [首次索引](macOS/Jarvis/FirstDreamIndex.swift) · [批次回执](macOS/Jarvis/FirstDreamBatches.swift) |
| 智能体工具 | [MCP](macOS/Jarvis/JarvisMCP.swift) · [记忆工具](macOS/Jarvis/MemoryTools.swift) · [Work 权限](macOS/Jarvis/WorkMemory.swift) |
| 数据来源 | [Python 适配器](connectors/jarvis_connectors/) · [扩展来源](macOS/Resources/JarvisID/connector_sources.py) · [目录服务](macOS/Tools/Exchange/) |
| 自动化检查 | [连接器测试](connectors/tests/) · [macOS 工具](macOS/Tools/) |

</details>

## 开源许可

Jarvis 基于 [MIT 许可证](LICENSE) 开源。随附的第三方软件保留各自许可条款，详见[第三方声明](THIRD_PARTY_NOTICES.md)。

<p align="center"><a href="https://github.com/sheepyedu/Jarvis/releases/tag/v1.0">版本说明</a>　·　<a href="https://github.com/sheepyedu/Jarvis/issues">反馈问题</a>　·　<a href="README.md">English</a></p>
