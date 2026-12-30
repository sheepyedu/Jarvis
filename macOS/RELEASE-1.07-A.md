# Jarvis 1.07（Build 76）方案 A · macOS 预发布

[下载 Apple 芯片版](https://github.com/sheepyedu/Jarvis/releases/download/v1.07-a/Jarvis-1.07-76-plan-a-macOS-arm64.zip) · [SHA-256](https://github.com/sheepyedu/Jarvis/releases/download/v1.07-a/Jarvis-1.07-76-plan-a-macOS-arm64.zip.sha256) · [操作手册](https://github.com/sheepyedu/Jarvis/blob/v1.07-a/docs/PROJECT_RESEARCH.md) · [截图与验证记录](https://github.com/sheepyedu/Jarvis/blob/v1.07-a/docs/PLAN_A.md)

本版供 macOS 26 及以上的 Apple 芯片 Mac 试用。稳定版仍为 [1.06](https://github.com/sheepyedu/Jarvis/releases/tag/v1.06)。**方案 A 不接管 1.04–1.06 的独立 Research 项目和共享授权。** 如需继续使用旧库、方舟或外部共享，请保留旧版和备份。不同试用版不要同时写入同一资料目录。

## 从记忆页开始

- 今日综述、关键事件、时间线和七日统计采用统一的分类色、数字字体与卡片间距。项目卡片按行业数量调整列数，人物图弱化背景，窄窗任务看板改为按状态纵向排列。知识页突出证据和关联记忆。
- 打开「记忆 → 资料」，从本机上传或从飞书导入。可以按名称、扩展名、来源和文件类型查找，在列表与网格之间切换。离线预览、加入项目和查原文都不需要模型。
- 打开「资料精读」，新建项目，勾选本机副本并加入。点击「开始精读」，核对文件名、修订号和重整标记。只有点击「确认发送并精读」后才会通过桌面 Codex 登录向云端发送文件名、正文片段和本项目已有笔记。每次确认最多 48 次调用、355,000 个输入字符。
- 可按文件查看已读范围、缺页与重整提示。点击笔记下的引文回查原文。长文可能只读到部分内容，覆盖数字也不保证每条事实都写进笔记。请核对关键数字、单位与版本。

## 撤下与恢复

撤下副本会使所有项目中受它影响的笔记批次失效，同批其他资料可能需要重整。重新打开资料库会继续本机清理。**重整必须另行确认。** 若出现清理告警，本机尚可能留有待清理数据。撤下不会删除原件、飞书远端文件或系统备份，也无法收回此前已发给模型提供方的内容。

日常 V4 整理与 DreamLite 项目分开保存。精读资料不会进入后台 V4 整理、首页回查、移动端、中继或共享 MCP。

## 验收记录

- 合成资料通过真实 `WorkBridge.execute` 与 `gpt-6.3-astra` 写入 1 条笔记。1 次调用，722 个输入字符。重新打开账本后，两条引文与原文逐字一致。正确识别初稿每站收费 580 元已被终版每站退款 370 元取代，适用范围限东岸 12 站。短文直接写入，未测在线跨轮对账。
- 离线回放核对 11 组、1,294 份材料，首轮请求与 1.06 基线一致。两组新种子按批号原文回查均为 129/129。定位回归与单次在线冒烟无法推算通用问答准确率。
- `./check all` 27 组全部通过。附加检查覆盖记忆聊天、6 个 MCP 工具、18 个本地来源、主题导航、人物布局与任务折叠。
- 73 项沙箱单测通过。9 个严格场景连续两轮通过，合计 818 条断言、44 张原生截图，零跳过。发布应用与 ZIP 通过分发校验，解包后复核签名、运行时依赖、精读写入、撤下清理与内部 Dream MCP。

## 安装与校验

备份 `~/Library/Application Support/Jarvis`，退出旧版。将 ZIP 和校验文件下载到同一目录后运行

```sh
shasum -a 256 -c Jarvis-1.07-76-plan-a-macOS-arm64.zip.sha256
```

ZIP 的 SHA-256 为 `b3eaba384cd2d0b8f6641c7d7d1da63baef2c45a1a50f4bc62fb1eaff788dfc9`。校验通过后解压并把 Jarvis.app 放入「应用程序」。本包使用本地 ad hoc 签名，未经 Apple 公证。请核对来源，并按系统提示操作。

## English quick start

Apple Silicon, macOS 26 or later. This is a pre-release with an ad hoc signature and no Apple notarization. Back up Jarvis data before trying it. The standalone Research library and sharing grants from 1.04–1.06 stay separate.

Open **Memory → Materials → Deep reading**. Add files locally, review the revisions and confirm a single cloud run via the current Codex sign-in. Use the citations to inspect original passages. Removing a local copy invalidates affected notes across projects. Any repair requires fresh confirmation.
